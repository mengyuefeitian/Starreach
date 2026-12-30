// 自带的微软翻译扩展：文件清单、启用前的告知，以及它报回来的翻译状态。文件在 rawfile/extension/translator/。
export const BUILTIN_TRANSLATOR_FILES: string[] = [
  'manifest.json', 'content.js', 'background.js', 'options.html', 'options.js', 'icon.png'
]

export const BUILTIN_TRANSLATOR_NOTICE: string =
  '翻译时，网页上的文字会上传到微软（edge.microsoft.com）。在扩展设置中开启自动翻译后，所选语言的网页打开时会自动上传。无痕标签页默认不启用。'

export interface TranslationReport {
  // 要提示的文字，空字符串表示不提示
  message: string
  // 网页现在显示的是译文还是原文；undefined 表示没有变化
  translated?: boolean
  // 自动翻译报来的，没有点过菜单
  automatic: boolean
}

// 与扩展 options.js 里的语言一致
const LANGUAGE_NAMES: string[][] = [['zh-Hans', '简体中文'], ['zh-Hant', '繁体中文'], ['en', '英语'], ['ko', '韩语'],
  ['ja', '日语'], ['ru', '俄语'], ['fr', '法语'], ['de', '德语']]

function reportOf(message: string, translated?: boolean): TranslationReport {
  const report: TranslationReport = { message: message, translated: translated, automatic: false }
  return report
}

function stateReport(state: string, language: string): TranslationReport | undefined {
  switch (state) {
    case 'translating':
    case 'busy':
      return reportOf('正在翻译…')
    case 'done': {
      const name = LANGUAGE_NAMES.find((pair: string[]): boolean => pair[0] === language)
      return reportOf(name === undefined ? '翻译完成' : '已翻译为' + name[1], true)
    }
    case 'truncated':
      return reportOf('页面内容过长，部分内容未翻译', true)
    case 'partial':
      return reportOf('部分内容翻译失败', true)
    case 'failed':
      return reportOf('翻译失败，请稍后重试')
    case 'empty':
      return reportOf('没有需要翻译的内容')
    case 'toolong':
      return reportOf('页面内容过长，无法翻译')
    case 'restored':
      return reportOf('', false)
    case 'unready':
      return reportOf('请刷新网页后再翻译', false)
    case 'loading':
      return reportOf('网页正在加载，请稍后再试')
    case 'error':
      return reportOf('无法翻译此网页')
    default:
      return undefined
  }
}

// 只认这几种状态，其他内容返回 undefined。格式：[auto:]状态[:目标语言]
export function translationReport(state: Object | undefined): TranslationReport | undefined {
  if (typeof state !== 'string') {
    return undefined
  }
  const parts: string[] = state.split(':')
  const automatic: boolean = parts[0] === 'auto'
  const words: string[] = automatic ? parts.slice(1) : parts
  const report: TranslationReport | undefined = stateReport(words[0], words[1] ?? '')
  if (report === undefined || !automatic) {
    return report
  }
  // 自动翻译只在译出内容时提示
  const message: string = report.translated === true ? report.message.replace('已翻译为', '已自动翻译为') : ''
  const quiet: TranslationReport = { message: message, translated: report.translated, automatic: true }
  return quiet
}
