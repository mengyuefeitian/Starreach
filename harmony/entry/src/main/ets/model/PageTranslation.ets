// 整页翻译：网页里只收集和写回文字，联网在 TranslationRequest.ets。本文件不带 import，便于直接测试。

export interface TextItem {
  id: number;
  text: string;
}

export type TranslationResult = 'done' | 'truncated' | 'partial' | 'failed' | 'empty' | 'toolong' | 'stale';

export interface CollectedPage {
  items: TextItem[];
  truncated: boolean;
}

interface CollectedPayload {
  truncated: boolean;
  texts: Array<Array<Object>>;
}

interface TranslatedText {
  text?: string;
}

interface TranslatedItem {
  translations?: TranslatedText[];
}

const MAX_ITEMS: number = 100;
const MAX_CHARS: number = 5000;
// 单页最多送出的字符数
const MAX_TOTAL: number = 100000;
const PARALLEL: number = 3;
// option 没有 value 时提交的就是它的文字，改了会影响表单
const SKIPPED: string = 'script,style,noscript,textarea,code,pre,[contenteditable]:not([contenteditable="false"]),' +
  '[translate="no"],.notranslate,option:not([value])';

export function collectScript(maxTotal: number): string {
  return `(() => {
  if (!window.__starreachObserver && document.body) {
    const observer = new MutationObserver(() => { window.__starreachDirty = true })
    observer.observe(document.body, { childList: true, characterData: true, subtree: true,
      attributes: true, attributeFilter: ['class', 'style', 'hidden'] })
    window.__starreachObserver = observer
  }
  window.__starreachDirty = false
  const items = window.__starreachTranslation || []
  const ids = window.__starreachIds || new WeakMap()
  window.__starreachTranslation = items
  window.__starreachIds = ids
  const texts = []
  let total = 0
  let truncated = false
  const walker = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT)
  for (let node = walker.nextNode(); node; node = walker.nextNode()) {
    const last = ids.get(node)
    if (last !== undefined && items[last].translated !== null && node.nodeValue === items[last].translated) continue
    const source = node.nodeValue
    const text = source.replace(/\\s+/g, ' ').trim()
    if (!/[A-Za-z]{2}/.test(text) || /[\\u3040-\\u30ff\\u3400-\\u9fff]/.test(text)) continue
    const parent = node.parentElement
    if (!parent || parent.closest(${JSON.stringify(SKIPPED)}) || !parent.getClientRects().length) continue
    if (text.length > ${MAX_CHARS}) {
      truncated = true
      continue
    }
    total += text.length
    if (total > ${maxTotal}) {
      truncated = true
      break
    }
    texts.push([items.length, text])
    ids.set(node, items.length)
    items.push({ node, source, translated: null })
  }
  return JSON.stringify({ truncated, texts })
})()`;
}

export function dirtyScript(): string {
  return `(() => JSON.stringify(window.__starreachDirty === true))()`;
}

export function applyScript(ids: number[], translations: string[]): string {
  return `(() => {
  const items = window.__starreachTranslation || []
  const ids = ${JSON.stringify(ids)}
  const texts = ${JSON.stringify(translations)}
  ids.forEach((id, index) => {
    const item = items[id]
    if (!item || !item.node.isConnected || item.node.nodeValue !== item.source) return
    item.translated = item.source.match(/^\\s*/)[0] + texts[index] + item.source.match(/\\s*$/)[0]
    item.node.nodeValue = item.translated
  })
})()`;
}

export function restoreScript(): string {
  return `(() => {
  if (window.__starreachObserver) window.__starreachObserver.disconnect()
  window.__starreachObserver = null
  window.__starreachDirty = false
  const items = window.__starreachTranslation || []
  items.forEach(item => {
    if (item.translated !== null && item.node.nodeValue === item.translated) item.node.nodeValue = item.source
  })
  window.__starreachTranslation = []
  window.__starreachIds = null
})()`;
}

// runJavaScript 返回的字符串可能再包一层引号
export function parseCollected(raw: string): CollectedPage {
  try {
    let value: Object = JSON.parse(raw) as Object;
    if (typeof value === 'string') {
      value = JSON.parse(value) as Object;
    }
    const payload = value as CollectedPayload;
    const page: CollectedPage = {
      items: payload.texts.map((pair: Array<Object>) => {
        const item: TextItem = { id: Number(pair[0]), text: String(pair[1]) };
        return item;
      }),
      truncated: payload.truncated === true
    };
    return page;
  } catch {
    const empty: CollectedPage = { items: [], truncated: false };
    return empty;
  }
}

export function batches(items: TextItem[], maxItems: number, maxChars: number): TextItem[][] {
  const result: TextItem[][] = [];
  let current: TextItem[] = [];
  let size = 0;
  for (const item of items) {
    if (current.length && (current.length >= maxItems || size + item.text.length > maxChars)) {
      result.push(current);
      current = [];
      size = 0;
    }
    current.push(item);
    size += item.text.length;
  }
  if (current.length) {
    result.push(current);
  }
  return result;
}

export function parseTranslations(body: string, expected: number): string[] | undefined {
  try {
    const list = JSON.parse(body) as TranslatedItem[];
    if (!Array.isArray(list) || list.length !== expected) {
      return undefined;
    }
    const texts: string[] = [];
    for (const item of list) {
      const text = item.translations?.[0]?.text;
      if (typeof text !== 'string') {
        return undefined;
      }
      texts.push(text);
    }
    return texts;
  } catch {
    return undefined;
  }
}

// 页面脚本返回的 dirty 标记可能被再包一层引号，只看是否含 true
export function parseDirty(raw: string): boolean {
  return raw.indexOf('true') >= 0;
}

// 本页已送出的字符数，首次翻译与后续跟进共用，用来限制总量
export interface SentCount {
  chars: number;
}

interface Pass {
  found: number;
  truncated: boolean;
  failed: number;
  succeeded: number;
  stale: boolean;
}

function charCount(texts: string[]): number {
  let size = 0;
  for (const text of texts) {
    size += text.length;
  }
  return size;
}

// 收集一次页面上尚未翻译的文字，分批送出并写回；isCurrent 为假时停止送出
async function translatePass(run: (script: string) => Promise<string>,
  translate: (texts: string[]) => Promise<string[]>, isCurrent: () => boolean, maxTotal: number,
  sent: SentCount): Promise<Pass> {
  const page = parseCollected(await run(collectScript(maxTotal)));
  const pass: Pass = { found: page.items.length, truncated: page.truncated, failed: 0, succeeded: 0, stale: false };
  const groups = batches(page.items, MAX_ITEMS, MAX_CHARS);
  for (let start = 0; start < groups.length; start += PARALLEL) {
    if (!isCurrent()) {
      pass.stale = true;
      return pass;
    }
    const round = groups.slice(start, start + PARALLEL);
    const failedBefore = pass.failed;
    await Promise.all(round.map(async (group: TextItem[]) => {
      // 同一轮里前面的请求可能已经让页面停用，这一组就不再送出
      if (!isCurrent()) {
        return;
      }
      try {
        const source = group.map((item: TextItem) => item.text);
        sent.chars += charCount(source);
        const texts = await translate(source);
        if (isCurrent()) {
          await run(applyScript(group.map((item: TextItem) => item.id), texts));
        }
        pass.succeeded++;
      } catch {
        pass.failed++;
      }
    }));
    // 整轮都失败多半是断网或接口停用，不再继续发送
    if (pass.failed - failedBefore === round.length) {
      break;
    }
  }
  if (!isCurrent()) {
    pass.stale = true;
  }
  return pass;
}

// run 在网页中执行脚本，translate 联网翻译；isCurrent 为假表示页面已经换了
export async function translatePage(run: (script: string) => Promise<string>,
  translate: (texts: string[]) => Promise<string[]>, isCurrent: () => boolean,
  sent: SentCount = { chars: 0 }): Promise<TranslationResult> {
  const pass = await translatePass(run, translate, isCurrent, MAX_TOTAL, sent);
  if (pass.stale) {
    return 'stale';
  }
  if (pass.found === 0) {
    return pass.truncated ? 'toolong' : 'empty';
  }
  if (pass.failed > 0) {
    return pass.succeeded === 0 ? 'failed' : 'partial';
  }
  return pass.truncated ? 'truncated' : 'done';
}

const FOLLOW_TOTAL: number = 500000;
// 连续这么多轮全部失败（多半是断网）就停止跟进
const FOLLOW_FAILED_PASSES: number = 3;

// 页面显示译文期间，网页新增或改动的英文继续翻译；每轮前先等待，仅在页面有变化时收集。
// isActive 为假（切到了别的标签）时暂停：不执行脚本也不发请求，回来后补上没送完的部分
export async function followPage(run: (script: string) => Promise<string>,
  translate: (texts: string[]) => Promise<string[]>, isCurrent: () => boolean, isOn: () => boolean,
  isActive: () => boolean, wait: () => Promise<void>, sent: SentCount): Promise<void> {
  let failedPasses = 0;
  let retry = false;
  while (true) {
    await wait();
    if (!isCurrent() || !isOn() || sent.chars >= FOLLOW_TOTAL) {
      return;
    }
    if (!isActive()) {
      continue;
    }
    if (!retry && !parseDirty(await run(dirtyScript()))) {
      continue;
    }
    retry = false;
    const remaining = FOLLOW_TOTAL - sent.chars;
    const pass = await translatePass(run, translate, () => isCurrent() && isOn() && isActive(),
      Math.min(MAX_TOTAL, remaining), sent);
    if (!isCurrent() || !isOn()) {
      return;
    }
    if (pass.stale) {
      // 只可能是中途切走了标签：没送完的留到回来再收集
      retry = true;
      continue;
    }
    if (pass.failed > 0 && pass.succeeded === 0) {
      failedPasses++;
      if (failedPasses >= FOLLOW_FAILED_PASSES) {
        return;
      }
    } else {
      failedPasses = 0;
    }
    // 失败的或因长度限制没收完的，下一轮即使页面没变也再收集一次
    retry = pass.failed > 0 || (pass.truncated && pass.found > 0);
  }
}
