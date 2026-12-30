// 已安装扩展的登记表。所有函数返回新数组，不改传入的对象。
import type { ExtensionInfo } from './Manifest'

export interface InstalledExtension {
  id: string
  info: ExtensionInfo
  enabled: boolean
  incognito: boolean
  // 用户已看过 Manifest.ets 的 riskLines 并同意
  riskAccepted: boolean
}

export type ExtensionSwitch = 'enabled' | 'incognito' | 'riskAccepted'

// 扩展 ID 之后会用作目录名，其他内容一律不放行
const EXTENSION_ID = /^[a-p]{32}$/

// 在网页里运行脚本的扩展，要先同意风险说明
export function needsConsent(item: InstalledExtension): boolean {
  return item.info.hasPageScripts && !item.riskAccepted
}

// 能不能运行只看这里：后台、注入网页、提供包内文件都用它。无痕标签页另外还要看 incognito
export function canRun(item: InstalledExtension): boolean {
  return item.enabled && !needsConsent(item)
}

export function upsert(list: InstalledExtension[], id: string, info: ExtensionInfo): InstalledExtension[] {
  if (!list.some((item: InstalledExtension): boolean => item.id === id)) {
    const added: InstalledExtension = { id: id, info: info, enabled: true, incognito: false, riskAccepted: false }
    return list.concat([added])
  }
  return list.map((item: InstalledExtension): InstalledExtension => {
    if (item.id !== id) {
      return item
    }
    const updated: InstalledExtension = {
      id: id, info: info, enabled: item.enabled, incognito: item.incognito, riskAccepted: item.riskAccepted
    }
    return updated
  })
}

// 自带扩展的条目：第一次登记时关闭、无痕也关闭，要用户同意后才启用；随应用更新时保留开关
export function addBuiltin(list: InstalledExtension[], id: string, info: ExtensionInfo): InstalledExtension[] {
  if (list.some((item: InstalledExtension): boolean => item.id === id)) {
    return upsert(list, id, info)
  }
  const added: InstalledExtension = { id: id, info: info, enabled: false, incognito: false, riskAccepted: false }
  return list.concat([added])
}

// 用户同意告知内容后：同意和启用一次记下
export function withConsent(list: InstalledExtension[], id: string): InstalledExtension[] {
  return withSwitch(withSwitch(list, id, 'riskAccepted', true), id, 'enabled', true)
}

export function withSwitch(list: InstalledExtension[], id: string, key: ExtensionSwitch,
  value: boolean): InstalledExtension[] {
  return list.map((item: InstalledExtension): InstalledExtension => {
    if (item.id !== id) {
      return item
    }
    const changed: InstalledExtension = {
      id: item.id,
      info: item.info,
      enabled: key === 'enabled' ? value : item.enabled,
      incognito: key === 'incognito' ? value : item.incognito,
      riskAccepted: key === 'riskAccepted' ? value : item.riskAccepted
    }
    return changed
  })
}

export function without(list: InstalledExtension[], id: string): InstalledExtension[] {
  return list.filter((item: InstalledExtension): boolean => item.id !== id)
}

function asObject(value: Object | null | undefined): Record<string, Object> | undefined {
  if (typeof value !== 'object' || value === null || Array.isArray(value)) {
    return undefined
  }
  return value as Record<string, Object>
}

function isStringList(value: Object | undefined): boolean {
  return Array.isArray(value) && (value as Object[]).every((item: Object): boolean => typeof item === 'string')
}

function readInfo(value: Object | undefined): ExtensionInfo | undefined {
  const info = asObject(value)
  if (info === undefined || typeof info['name'] !== 'string' || typeof info['description'] !== 'string' ||
    typeof info['version'] !== 'string' || typeof info['icon'] !== 'string' ||
    typeof info['minimumChrome'] !== 'number' || !isStringList(info['permissions']) ||
    !isStringList(info['hosts'])) {
    return undefined
  }
  const name = info['name'] as string
  const version = info['version'] as string
  const icon = info['icon'] as string
  // 图标是包内相对路径，不能指到扩展目录外面
  if (name === '' || version === '' || icon.startsWith('/') || icon.indexOf('..') >= 0) {
    return undefined
  }
  const result: ExtensionInfo = {
    name: name,
    description: info['description'] as string,
    version: version,
    icon: icon,
    permissions: info['permissions'] as string[],
    hosts: info['hosts'] as string[],
    minimumChrome: info['minimumChrome'] as number,
    // 旧条目没有记录，按有处理，要用户先同意
    hasPageScripts: info['hasPageScripts'] !== false
  }
  return result
}

// 从没存过时为空列表；有内容但不是数组时返回 undefined
function storedEntries(raw: string): Object[] | undefined {
  if (raw === '') {
    return []
  }
  try {
    const parsed: Object | null = JSON.parse(raw) as Object | null
    return Array.isArray(parsed) ? parsed as Object[] : undefined
  } catch (error) {
    return undefined
  }
}

// 以后新增的字段在旧条目里没有，读取时要取默认值，不能因此判为无效
function readEntry(value: Object): InstalledExtension | undefined {
  const item = asObject(value)
  if (item === undefined || typeof item['id'] !== 'string' || !EXTENSION_ID.test(item['id'] as string)) {
    return undefined
  }
  const info = readInfo(item['info'])
  if (info === undefined) {
    return undefined
  }
  const installed: InstalledExtension = {
    id: item['id'] as string,
    info: info,
    enabled: item['enabled'] === true,
    incognito: item['incognito'] === true,
    riskAccepted: item['riskAccepted'] === true
  }
  return installed
}

// 存储的内容可能已经损坏，不抛异常。整个列表认不出来时返回 undefined，不能当作空列表；
// ID 或信息不对的条目不返回，由 serializeRegistry 原样保留；开关读不出来按关闭处理
export function parseRegistry(raw: string): InstalledExtension[] | undefined {
  const entries = storedEntries(raw)
  if (entries === undefined) {
    return undefined
  }
  const list: InstalledExtension[] = []
  for (const value of entries) {
    const installed = readEntry(value)
    if (installed !== undefined &&
      !list.some((known: InstalledExtension): boolean => known.id === installed.id)) {
      list.push(installed)
    }
  }
  return list
}

// 要存的文字。previous 里读不懂的条目原样接在后面，除非 list 里有同一扩展，或它就是 removed。
// previous 整个认不出来时返回 undefined，调用方不能覆盖它
export function serializeRegistry(previous: string, list: InstalledExtension[], removed: string = ''):
  string | undefined {
  const entries = storedEntries(previous)
  if (entries === undefined) {
    return undefined
  }
  const unreadable = entries.filter((value: Object): boolean => {
    const item = asObject(value)
    const id: Object | undefined = item === undefined ? undefined : item['id']
    return readEntry(value) === undefined && (typeof id !== 'string' ||
      (id !== removed && !list.some((known: InstalledExtension): boolean => known.id === id)))
  })
  const all: Object[] = []
  return JSON.stringify(all.concat(list, unreadable))
}

// 登记表里有没有这个扩展的条目，信息读不懂的也算。整个认不出来时按有处理：调用方据此决定能不能删数据
export function hasEntry(raw: string, id: string): boolean {
  const entries = storedEntries(raw)
  return entries === undefined || entries.some((value: Object): boolean => asObject(value)?.['id'] === id)
}
