// 自带的微软翻译扩展：文件清单、启用前的告知，以及它报回来的翻译状态。文件在 rawfile/extension/translator/。
export const BUILTIN_TRANSLATOR_FILES: string[] = ['manifest.json', 'content.js', 'background.js', 'icon.png']

export const BUILTIN_TRANSLATOR_NOTICE: string =
  '翻译时，网页上的文字会上传到微软（edge.microsoft.com）。无痕标签页默认不启用。'

export interface TranslationReport {
  // 要提示的文字，空字符串表示不提示
  message: string
  // 网页现在显示的是译文还是原文；undefined 表示没有变化
  translated?: boolean
}

function reportOf(message: string, translated?: boolean): TranslationReport {
  const report: TranslationReport = { message: message, translated: translated }
  return report
}

// 只认这几种状态，其他内容返回 undefined
export function translationReport(state: Object | undefined): TranslationReport | undefined {
  switch (state) {
    case 'translating':
    case 'busy':
      return reportOf('正在翻译…')
    case 'done':
      return reportOf('已翻译为中文', true)
    case 'truncated':
      return reportOf('页面内容过长，部分内容未翻译', true)
    case 'partial':
      return reportOf('部分内容翻译失败', true)
    case 'failed':
      return reportOf('翻译失败，请稍后重试')
    case 'empty':
      return reportOf('没有可翻译的英文内容')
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
