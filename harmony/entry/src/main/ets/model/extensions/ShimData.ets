// 握手时交给垫片的数据，供 getManifest、getURL、i18n 这些同步接口使用。
// 接入时每个扩展算一次并保存，安装、更新或系统语言改变后重算：每个框架握手都会用到，不能每次读文件。
interface StartData {
  // __MSG_…__ 已换成当前语言的文字
  manifest: Object
  // 小写的名字 → 文字。命名占位符已展开，只剩 $1 到 $9 和 $$
  messages: Record<string, string>
  // Chrome 的写法，例如 zh-CN
  language: string
  languages: string[]
  // 网页里 import() 时要用一次性地址的包内路径
  modules: string[]
}

type Json = Record<string, Object>

const FALLBACK_LANGUAGE = 'en-US'
// export { … }、export const …、import x from '…' 等只能出现在模块里的写法
const EXPORTS = /(?:^|[;}\n])\s*export\s*(?:\{[^{}]*\}|\*\s*(?:from\b|as\b)|default\b|(?:async\s+)?function\b|class\b|const\b|let\b|var\b)/
const IMPORTS = /(?:^|[;\n])\s*import\s*(?:["']|\{[^{}]*\}\s*from\b|\*\s*as\b|[\w$]+\s*(?:,|from\b))/

function asObject(value: Object | null | undefined): Json | undefined {
  return typeof value === 'object' && value !== null && !Array.isArray(value) ? value as Json : undefined
}

function parseObject(text: string): Json | undefined {
  try {
    return asObject(JSON.parse(text.charCodeAt(0) === 0xFEFF ? text.substring(1) : text) as Object | null)
  } catch (error) {
    return undefined
  }
}

// 系统给出的是 zh-Hans-CN、en-Latn-US 这样的写法，Chrome 用 zh-CN、en-US
export function chromeLanguage(tag: string): string {
  const parts = tag.replace(/_/g, '-').split('-')
  const base = parts[0].toLowerCase()
  if (!/^[a-z]{2,3}$/.test(base)) {
    return ''
  }
  const script = parts.find((part: string, at: number): boolean => at > 0 && /^[a-z]{4}$/i.test(part))?.toLowerCase()
  const region = parts.find((part: string, at: number): boolean => at > 0 && /^([a-z]{2}|\d{3})$/i.test(part))?.toUpperCase()
  if (base === 'zh') {
    const isTraditional = script === 'hant' ||
      (script === undefined && (region === 'TW' || region === 'HK' || region === 'MO'))
    return !isTraditional ? 'zh-CN' : region === 'HK' || region === 'MO' ? 'zh-HK' : 'zh-TW'
  }
  return region === undefined ? base : base + '-' + region
}

// 要读取的 _locales 目录，前面的优先
export function localeFolders(languages: string[], defaultLocale: string): string[] {
  const language = languages.length > 0 ? chromeLanguage(languages[0]) : ''
  const folders = [language.replace('-', '_'), language.split('-')[0], defaultLocale]
  return folders.filter((name: string, at: number): boolean => name !== '' && folders.indexOf(name) === at)
}

// 能否当作模块。普通脚本不能用一次性地址，它开头的声明会让脚本出错；有疑问时按普通脚本处理
export function isModuleScript(source: string): boolean {
  return EXPORTS.test(source) || IMPORTS.test(source)
}

// $name$ 换成占位符的内容，内容里可以有 $1；没有定义的原样保留
function expanded(entry: Json): string | undefined {
  const message: Object | undefined = entry['message']
  if (typeof message !== 'string') {
    return undefined
  }
  const contents: Map<string, string> = new Map()
  const placeholders = asObject(entry['placeholders'])
  if (placeholders !== undefined) {
    for (const name of Object.keys(placeholders)) {
      const content: Object | undefined = asObject(placeholders[name])?.['content']
      if (typeof content === 'string') {
        contents.set(name.toLowerCase(), content as string)
      }
    }
  }
  return (message as string).replace(/\$([A-Za-z0-9_@]+)\$/g, (whole: string, name: string): string =>
    contents.get(name.toLowerCase()) ?? whole)
}

function predefined(id: string, language: string): Map<string, string> {
  const isRightToLeft = /^(ar|fa|he|iw|ur)(-|$)/.test(language)
  return new Map([
    ['@@extension_id', id], ['@@ui_locale', language.replace('-', '_')],
    ['@@bidi_dir', isRightToLeft ? 'rtl' : 'ltr'], ['@@bidi_reversed_dir', isRightToLeft ? 'ltr' : 'rtl'],
    ['@@bidi_start_edge', isRightToLeft ? 'right' : 'left'], ['@@bidi_end_edge', isRightToLeft ? 'left' : 'right']
  ])
}

function withMessages(manifest: Json, messages: Map<string, string>): Object {
  const text = JSON.stringify(manifest).replace(/__MSG_([A-Za-z0-9_@]+)__/g, (whole: string, name: string): string => {
    const message = messages.get(name.toLowerCase())
    // 去掉两端的引号，仍是合法的 JSON 文本
    return message === undefined ? whole : JSON.stringify(message).slice(1, -1)
  })
  return JSON.parse(text) as Object
}

// locales：localeFolders 各目录里 messages.json 的内容，顺序相同，没有的跳过。languages：系统语言列表。
// modules：可公开的脚本里 isModuleScript 为 true 的包内路径，安装时检查一次。manifest 读不出来时抛错，握手随之失败
export function startData(id: string, manifestText: string, locales: string[], languages: string[],
  modules: string[]): string {
  const manifest = parseObject(manifestText)
  if (manifest === undefined) {
    throw new Error('Unreadable manifest')
  }
  const known = languages.map((tag: string): string => chromeLanguage(tag))
    .filter((tag: string, at: number, all: string[]): boolean => tag !== '' && all.indexOf(tag) === at)
  const accepted = known.length > 0 ? known : [FALLBACK_LANGUAGE]
  const messages = predefined(id, accepted[0])
  for (const text of locales) {
    const entries = parseObject(text) ?? {}
    for (const name of Object.keys(entries)) {
      const entry = asObject(entries[name])
      const message = entry === undefined ? undefined : expanded(entry)
      if (message !== undefined && !messages.has(name.toLowerCase())) {
        messages.set(name.toLowerCase(), message)
      }
    }
  }
  const table: Record<string, string> = {}
  messages.forEach((text: string, name: string): void => { table[name] = text })
  const data: StartData = {
    manifest: withMessages(manifest, messages), messages: table, language: accepted[0], languages: accepted, modules: modules
  }
  return JSON.stringify(data)
}
