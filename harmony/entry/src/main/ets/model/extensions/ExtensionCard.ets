// 扩展详情页和列表共用的卡片数据。只引入类型，不依赖运行时模块。
import type { CatalogEntry } from './StoreSource'
import type { InstalledExtension } from './Registry'
import type { StoreItem } from './StoreCatalog'

export type ExtensionSupport = '已验证' | '未验证' | '暂不可运行'

export interface ExtensionCard {
  id: string
  name: string
  // 清单里没有开发者信息，目前总是空字符串，界面隐藏这一行
  developer: string
  // 未知时为空字符串，界面隐藏这一行
  version: string
  summary: string
  description: string
  iconUri: string
  support: ExtensionSupport
  builtin: boolean
}

// 实际测试过能用的扩展；其他扩展标为未验证
const VERIFIED_IDS: string[] = ['amkbmndfnliijdhojkpoglbnaaahippg', 'bingbingbingbingbingbingbingbing']
const BUILTIN_AUTHOR = '星域提供，使用微软翻译服务'
const NOT_RUNNABLE = '暂不可运行'

// knownUnrunnable 只在应用已经知道它不能运行时为真
export function supportOf(id: string, knownUnrunnable: boolean): ExtensionSupport {
  if (VERIFIED_IDS.indexOf(id) >= 0) {
    return '已验证'
  }
  return knownUnrunnable ? NOT_RUNNABLE : '未验证'
}

// 沉浸式翻译推荐不填密钥使用：详情页和安装确认都会显示这句提示。其他扩展返回空字符串
const TRANSLATOR_ID = 'amkbmndfnliijdhojkpoglbnaaahippg'
const NO_KEY_ADVICE = '建议不填密钥、不登录付费账号使用：恶意网页有可能读到扩展里保存的 API 密钥和账号登录信息。'

export function noKeyAdvice(id: string): string {
  return id === TRANSLATOR_ID ? NO_KEY_ADVICE : ''
}

// catalog 是推荐列表里对应的条目，没有时传 undefined
export function cardFromInstalled(item: InstalledExtension, iconUri: string,
  catalog?: CatalogEntry, builtin: boolean = false): ExtensionCard {
  const card: ExtensionCard = {
    id: item.id,
    name: item.info.name,
    developer: builtin ? BUILTIN_AUTHOR : '',
    version: item.info.version,
    summary: item.info.description,
    description: item.info.description,
    iconUri: iconUri,
    support: supportOf(item.id, catalog?.support === NOT_RUNNABLE),
    builtin: builtin
  }
  return card
}

export function cardFromCatalog(entry: CatalogEntry, builtin: boolean = false): ExtensionCard {
  const card: ExtensionCard = {
    id: entry.id,
    name: entry.name,
    developer: '',
    version: '',
    summary: entry.summary,
    description: entry.summary,
    iconUri: '',
    support: supportOf(entry.id, entry.support === NOT_RUNNABLE),
    builtin: builtin
  }
  return card
}

// 微软商店推荐列表的条目；支持状态只看应用已经知道的情况
export function cardFromStore(item: StoreItem, knownUnrunnable: boolean): ExtensionCard {
  const card: ExtensionCard = {
    id: item.id,
    name: item.name,
    developer: item.developer,
    version: item.version,
    summary: item.summary,
    description: item.description,
    iconUri: item.iconUri,
    support: supportOf(item.id, knownUnrunnable),
    builtin: false
  }
  return card
}
