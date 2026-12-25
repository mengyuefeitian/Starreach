// 推荐列表和商店下载地址。
export interface CatalogEntry {
  id: string
  name: string
  summary: string
  support: string
}

const NOT_RUNNABLE = '暂不可运行'

function entry(id: string, name: string, summary: string): CatalogEntry {
  const item: CatalogEntry = { id: id, name: name, summary: summary, support: NOT_RUNNABLE }
  return item
}

export function catalog(): CatalogEntry[] {
  return [
    entry('amkbmndfnliijdhojkpoglbnaaahippg', '沉浸式翻译', '双语对照网页翻译'),
    entry('ifoakfbpdcdoeenechcleahebpibofpc', 'Dark Reader', '为网站启用暗色模式'),
    entry('cimighlppcgcoapaliogpjjdehbnofhn', 'uBlock Origin Lite', '拦截广告和跟踪器')
  ]
}

export function downloadAddress(id: string): string {
  return 'https://edge.microsoft.com/extensionwebstorebase/v1/crx?response=redirect&x=id%3D' + id +
    '%26installsource%3Dondemand%26uc'
}
