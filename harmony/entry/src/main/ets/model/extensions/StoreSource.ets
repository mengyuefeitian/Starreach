// 推荐列表、商店链接识别和下载地址。
export interface CatalogEntry {
  id: string
  name: string
  summary: string
  support: string
}

const NOT_RUNNABLE = '暂不可运行'

function entry(id: string, name: string, summary: string, support: string = NOT_RUNNABLE): CatalogEntry {
  const item: CatalogEntry = { id: id, name: name, summary: summary, support: support }
  return item
}

export function catalog(): CatalogEntry[] {
  return [
    entry('amkbmndfnliijdhojkpoglbnaaahippg', '沉浸式翻译', '双语对照网页翻译', '可以翻译网页，暂不能修改设置'),
    entry('ifoakfbpdcdoeenechcleahebpibofpc', 'Dark Reader', '为网站启用暗色模式'),
    entry('cimighlppcgcoapaliogpjjdehbnofhn', 'uBlock Origin Lite', '拦截广告和跟踪器')
  ]
}

// 商店会把 Android UA 引到“下载 Edge”页面，要用内核默认 UA 打开
export const STORE_HOST: string = 'microsoftedge.microsoft.com'

export function downloadAddress(id: string): string {
  return 'https://edge.microsoft.com/extensionwebstorebase/v1/crx?response=redirect&x=id%3D' + id +
    '%26installsource%3Dondemand%26uc'
}

// 只认 Edge 商店的扩展详情页：主机后面紧跟路径，ID 是最后一段。语言段在 addons 前后都可能出现。
const DETAIL_PAGE: RegExp = new RegExp('^https://microsoftedge\\.microsoft\\.com(?::443)?' +
  '(?:/[a-z]{2}(?:-[A-Za-z]{2,4})?)?/addons/detail(?:/[a-z]{2}(?:-[A-Za-z]{2,4})?)?' +
  '(?:/[^/?#\\\\\\s]+)?/([a-p]{32})/?(?:[?#]\\S*)?$')

// 不是详情页时返回空字符串
export function storeIdFromAddress(address: string): string {
  const found = DETAIL_PAGE.exec(address.trim())
  return found === null ? '' : found[1]
}
