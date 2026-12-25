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
  const items = []
  const texts = []
  let total = 0
  let truncated = false
  const walker = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT)
  for (let node = walker.nextNode(); node; node = walker.nextNode()) {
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
    items.push({ node, source, translated: null })
  }
  window.__starreachTranslation = items
  return JSON.stringify({ truncated, texts })
})()`;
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
  (window.__starreachTranslation || []).forEach(item => {
    if (item.translated !== null && item.node.nodeValue === item.translated) item.node.nodeValue = item.source
  })
  window.__starreachTranslation = []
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

// run 在网页中执行脚本，translate 联网翻译；isCurrent 为假表示页面已经换了
export async function translatePage(run: (script: string) => Promise<string>,
  translate: (texts: string[]) => Promise<string[]>, isCurrent: () => boolean): Promise<TranslationResult> {
  const page = parseCollected(await run(collectScript(MAX_TOTAL)));
  const items = page.items;
  if (!items.length) {
    return page.truncated ? 'toolong' : 'empty';
  }
  const groups = batches(items, MAX_ITEMS, MAX_CHARS);
  let failed = 0;
  let succeeded = 0;
  for (let start = 0; start < groups.length; start += PARALLEL) {
    if (!isCurrent()) {
      return 'stale';
    }
    const round = groups.slice(start, start + PARALLEL);
    const failedBefore = failed;
    await Promise.all(round.map(async (group: TextItem[]) => {
      try {
        const texts = await translate(group.map((item: TextItem) => item.text));
        if (isCurrent()) {
          await run(applyScript(group.map((item: TextItem) => item.id), texts));
        }
        succeeded++;
      } catch {
        failed++;
      }
    }));
    // 整轮都失败多半是断网或接口停用，不再继续发送
    if (failed - failedBefore === round.length) {
      break;
    }
  }
  if (!isCurrent()) {
    return 'stale';
  }
  if (failed > 0) {
    return succeeded === 0 ? 'failed' : 'partial';
  }
  return page.truncated ? 'truncated' : 'done';
}
