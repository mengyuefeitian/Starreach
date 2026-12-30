// 推荐列表：微软商店的扩展列表和详情的解析、缓存与回退。输入来自商店，不可信：类型不对、ID 不合格、
// 文字超长、图标地址不合格时只丢掉那一部分，不抛异常。这里不引入运行时模块，方便用 node 测试。

export interface StoreItem {
  id: string
  name: string
  developer: string
  version: string
  summary: string
  description: string
  iconUri: string
}

export interface StorePage {
  items: StoreItem[]
  // 下一页页码；没有更多时为 0
  nextPage: number
}

export interface CatalogSource {
  // 返回响应正文；请求失败时返回 undefined
  fetchPage: (page: number) => Promise<string | undefined>
  readCache: () => string
  writeCache: (text: string) => void
}

// 名称后缀：商店扩展多数不是微软开发的，这里标明来源
export const STORE_MARK: string = '（微软扩展）';
const MAX_ITEMS: number = 60;
const MAX_PAGES: number = 4;
const MAX_BODY_CHARS: number = 512 * 1024;
const MAX_NAME: number = 80;
const MAX_DEVELOPER: number = 80;
const MAX_VERSION: number = 32;
const MAX_SUMMARY: number = 200;
const MAX_DESCRIPTION: number = 2000;
const MAX_ICON: number = 2048;
const STORE_ID: RegExp = /^[a-p]{32}$/;
// 不展示的 VPN / 代理扩展：已知 ID，以及名称或简介里出现的关键词（VPN 不分大小写）
// 两个 VPN 扩展；Dark Reader：浏览器自带网页深色适配
const BLOCKED_IDS: string[] = ['bkcoaehlnhbggcbmohegigjfgfdiihmp', 'fjnehcbecaggobjholekjijaaekbnlgj',
  'ifoakfbpdcdoeenechcleahebpibofpc'];
const BLOCKED_WORDS: RegExp = /vpn|代理|翻墙|科学上网/i;
const STORE_ICON: RegExp = /^https:\/\/store-images\.s-microsoft\.com\/[A-Za-z0-9._~%/-]{1,1900}$/;

// 离线又没有缓存时显示的内置列表（商店首页第一页，只有 ID 与名称）
export function fallbackItems(): StoreItem[] {
  return [
    item('ejefaeioamebhekmfaclajddbpnnobje', 'Keepa - Amazon Price Tracker'),
    item('iikmkjmpaadaobahmlepeloendndfphd', '篡改猴'),
    item('mjhlabbcmjflkpjknnicihkfnmbdfced', 'Global Speed: 视频速度控制'),
    item('amkbmndfnliijdhojkpoglbnaaahippg', '沉浸式翻译 - AI 双语网页翻译 | PDF翻译 | 视频翻译 | 漫画翻译'),
    item('mbmgnelfcpoecdepckhlhegpcehmpmji', 'SponsorBlock for YouTube - 跳过赞助商广告'),
    item('dbepbhhcmhodojepbagfppgpieeplpik', 'FetchV - M3U8/HLS视频下载器'),
    item('eeagobfjdenkkddmbclomhiblgggliao', '暴力猴'),
    item('liilgpjgabokdklappibcjfablkpcekh', '脚本猫'),
    item('hebpjnnclppdnfghdnmhgdljmjpfhggk', 'Unhook - Remove YouTube Recommended & Shorts'),
    item('oholpbloipjbbhlhohaebmieiiieioal', 'I don\'t care about cookies'),
    item('neaplmfkghagebokkhpjpoebhdledlfi', 'Cookie-Editor')
  ];
}

function item(id: string, name: string): StoreItem {
  const entry: StoreItem = { id: id, name: name, developer: '', version: '', summary: '', description: '', iconUri: '' };
  return entry;
}

// 解析一页商店列表。返回的名称还没有加后缀。
export function parsePage(body: string): StorePage {
  const empty: StorePage = { items: [], nextPage: 0 };
  if (typeof body !== 'string' || body.length > MAX_BODY_CHARS) {
    return empty;
  }
  const root = asRecord(parseJson(body));
  if (root === undefined || !Array.isArray(root['extensionList'])) {
    return empty;
  }
  const items: StoreItem[] = [];
  for (const raw of root['extensionList'] as Object[]) {
    if (items.length >= MAX_ITEMS) {
      break;
    }
    const found = listItem(raw);
    if (found !== undefined && !hasId(items, found.id)) {
      items.push(found);
    }
  }
  const next = root['nextPageNo'];
  const more = root['hasMorePages'] === true && typeof next === 'number' && next > 0 && Math.floor(next) === next;
  return { items: items, nextPage: more ? next as number : 0 };
}

// 推荐列表显示用：名称带后缀
export function parseList(body: string): StoreItem[] {
  return labelled(parsePage(body).items);
}

// 详情必须是请求的那个 ID，否则返回 undefined
export function parseDetail(body: string, id: string): StoreItem | undefined {
  if (typeof body !== 'string' || body.length > MAX_BODY_CHARS) {
    return undefined;
  }
  const found = detailItem(asRecord(parseJson(body)), id);
  return found === undefined ? undefined : withMark(found);
}

export function labelled(items: StoreItem[]): StoreItem[] {
  const out: StoreItem[] = [];
  for (const found of items) {
    out.push(withMark(found));
  }
  return out;
}

// 缓存的是已经检查过的条目；读出来时仍按同样的规则再检查一遍
export function cachedText(items: StoreItem[]): string {
  return JSON.stringify(items);
}

export function parseCache(text: string): StoreItem[] {
  const out: StoreItem[] = [];
  if (typeof text !== 'string' || text.length > MAX_BODY_CHARS) {
    return out;
  }
  const raw = parseJson(text);
  if (!Array.isArray(raw)) {
    return out;
  }
  for (const value of raw as Object[]) {
    if (out.length >= MAX_ITEMS) {
      break;
    }
    const found = cacheItem(value);
    if (found !== undefined && !hasId(out, found.id)) {
      out.push(found);
    }
  }
  return out;
}

// 先取商店列表的每一页（最多 MAX_PAGES 页、MAX_ITEMS 项）。成功就保存缓存；
// 失败用缓存；没有缓存用内置列表。
export async function catalogFrom(source: CatalogSource): Promise<StoreItem[]> {
  const items: StoreItem[] = [];
  let page = 1;
  while (page > 0 && page <= MAX_PAGES && items.length < MAX_ITEMS) {
    const body = await source.fetchPage(page);
    if (body === undefined) {
      break;
    }
    const parsed = parsePage(body);
    for (const found of parsed.items) {
      if (items.length < MAX_ITEMS && !hasId(items, found.id)) {
        items.push(found);
      }
    }
    // 下一页必须比当前页靠后，否则不再请求（商店响应不可信，可能指回前面的页）
    page = parsed.nextPage > page ? parsed.nextPage : 0;
  }
  if (items.length > 0) {
    source.writeCache(cachedText(items));
    return labelled(items);
  }
  const cached = parseCache(source.readCache());
  if (cached.length > 0) {
    return labelled(cached);
  }
  return labelled(fallbackItems());
}

function listItem(raw: Object | null | undefined): StoreItem | undefined {
  const record = asRecord(raw);
  if (record === undefined) {
    return undefined;
  }
  return makeItem(record['crxId'], record['name'], record['developerName'], '', record['shortDescription'], '',
    record['logoUrl']);
}

function detailItem(record: Record<string, Object> | undefined, id: string): StoreItem | undefined {
  if (record === undefined || record['crxId'] !== id) {
    return undefined;
  }
  return makeItem(id, record['name'], record['developer'], record['version'], record['shortDescription'],
    record['description'], record['logoUrl']);
}

function cacheItem(raw: Object | null | undefined): StoreItem | undefined {
  const record = asRecord(raw);
  if (record === undefined) {
    return undefined;
  }
  return makeItem(record['id'], record['name'], record['developer'], record['version'], record['summary'],
    record['description'], record['iconUri']);
}

function makeItem(id: Object | null | undefined, name: Object | null | undefined, developer: Object | null | undefined,
  version: Object | null | undefined, summary: Object | null | undefined, description: Object | null | undefined,
  icon: Object | null | undefined): StoreItem | undefined {
  if (typeof id !== 'string' || !STORE_ID.test(id)) {
    return undefined;
  }
  const title = plainText(name, MAX_NAME);
  if (title === '' || isBlocked(id, title, plainText(summary, MAX_SUMMARY))) {
    return undefined;
  }
  const found: StoreItem = {
    id: id,
    name: title,
    developer: plainText(developer, MAX_DEVELOPER),
    version: plainText(version, MAX_VERSION),
    summary: plainText(summary, MAX_SUMMARY),
    description: plainText(description, MAX_DESCRIPTION),
    iconUri: iconOf(icon)
  };
  return found;
}

// VPN 与代理扩展不进入推荐列表（直接安装粘贴的商店链接不受影响，那条路径不经过这里）
function isBlocked(id: string, name: string, summary: string): boolean {
  return BLOCKED_IDS.includes(id) || BLOCKED_WORDS.test(name) || BLOCKED_WORDS.test(summary);
}

// 列表里名称单独一行、放不下时会截断，标记要分开显示才不会跟着被截掉
export function storeMark(name: string): string {
  return name.endsWith(STORE_MARK) ? STORE_MARK : '';
}

export function unmarked(name: string): string {
  return name.substring(0, name.length - storeMark(name).length);
}

function withMark(found: StoreItem): StoreItem {
  const marked: StoreItem = {
    id: found.id,
    name: found.name + STORE_MARK,
    developer: found.developer,
    version: found.version,
    summary: found.summary,
    description: found.description,
    iconUri: found.iconUri
  };
  return marked;
}

// 只接受商店图片主机的 https 地址；协议相对地址按 https 处理
function iconOf(value: Object | null | undefined): string {
  if (typeof value !== 'string') {
    return '';
  }
  const address = value.startsWith('//') ? 'https:' + value : value;
  return address.length <= MAX_ICON && STORE_ICON.test(address) ? address : '';
}

// 控制字符、文字方向字符会改变界面上的文字，去掉或换成空格；再截到上限
function plainText(value: Object | null | undefined, limit: number): string {
  if (typeof value !== 'string') {
    return '';
  }
  const cleaned = value.replace(/[\u00AD\u061C\u200B-\u200F\u202A-\u202E\u2060-\u2064\u2066-\u206F\uFEFF]/g, '')
    .replace(/[\u0000-\u001F\u007F-\u009F\u2028\u2029\s]+/g, ' ').trim();
  return cleaned.length > limit ? cleaned.substring(0, limit).trim() : cleaned;
}

function hasId(items: StoreItem[], id: string): boolean {
  return items.some((found: StoreItem): boolean => found.id === id);
}

function parseJson(text: string): Object | null | undefined {
  try {
    return JSON.parse(text) as Object | null;
  } catch {
    return undefined;
  }
}

function asRecord(value: Object | null | undefined): Record<string, Object> | undefined {
  if (typeof value !== 'object' || value === null || Array.isArray(value)) {
    return undefined;
  }
  return value as Record<string, Object>;
}
