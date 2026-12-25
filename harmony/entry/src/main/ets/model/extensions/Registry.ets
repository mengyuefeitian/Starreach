// 已安装扩展的登记表。所有函数返回新数组，不改传入的对象。
import type { ExtensionInfo } from './Manifest'

export interface InstalledExtension {
  id: string
  info: ExtensionInfo
  enabled: boolean
  incognito: boolean
}

// 扩展 ID 之后会用作目录名，其他内容一律不放行
const EXTENSION_ID = /^[a-p]{32}$/

export function upsert(list: InstalledExtension[], id: string, info: ExtensionInfo): InstalledExtension[] {
  if (!list.some((item: InstalledExtension): boolean => item.id === id)) {
    const added: InstalledExtension = { id: id, info: info, enabled: true, incognito: false }
    return list.concat([added])
  }
  return list.map((item: InstalledExtension): InstalledExtension => {
    if (item.id !== id) {
      return item
    }
    const updated: InstalledExtension = { id: id, info: info, enabled: item.enabled, incognito: item.incognito }
    return updated
  })
}

export function withSwitch(list: InstalledExtension[], id: string, key: 'enabled' | 'incognito',
  value: boolean): InstalledExtension[] {
  return list.map((item: InstalledExtension): InstalledExtension => {
    if (item.id !== id) {
      return item
    }
    const changed: InstalledExtension = {
      id: item.id,
      info: item.info,
      enabled: key === 'enabled' ? value : item.enabled,
      incognito: key === 'incognito' ? value : item.incognito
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
    minimumChrome: info['minimumChrome'] as number
  }
  return result
}

// 存储的内容可能已经损坏：不抛异常，丢掉 ID 或信息不对的条目；开关读不出来按关闭处理
export function parseRegistry(raw: string): InstalledExtension[] {
  let parsed: Object | null = null
  try {
    parsed = JSON.parse(raw) as Object | null
  } catch (error) {
    return []
  }
  const list: InstalledExtension[] = []
  if (!Array.isArray(parsed)) {
    return list
  }
  for (const value of parsed as Object[]) {
    const item = asObject(value)
    if (item === undefined || typeof item['id'] !== 'string') {
      continue
    }
    const id = item['id'] as string
    const info = readInfo(item['info'])
    if (info === undefined || !EXTENSION_ID.test(id) ||
      list.some((known: InstalledExtension): boolean => known.id === id)) {
      continue
    }
    const installed: InstalledExtension = {
      id: id,
      info: info,
      enabled: item['enabled'] === true,
      incognito: item['incognito'] === true
    }
    list.push(installed)
  }
  return list
}
