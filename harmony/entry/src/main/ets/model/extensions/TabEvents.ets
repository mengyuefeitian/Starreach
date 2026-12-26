// 扩展看到的标签页和标签页事件。网址和标题只给有权限的扩展，无痕标签页只给打开了无痕开关的扩展。
import type { TabInfo } from './Messaging'

// 界面上的一个标签页，按显示顺序排列
export interface TabState {
  id: number
  active: boolean
  incognito: boolean
  loading: boolean
  // 空表示新标签页
  url: string
  title: string
}

export interface TabAccess {
  incognito: boolean
  // 有 tabs 权限
  everything: boolean
  // host_permissions，能看到这些网站的网址和标题
  hosts: string[]
}

export interface TabEvent {
  name: string
  // 事件参数的 JSON 数组
  data: string
}

interface ActiveInfo {
  tabId: number
  windowId: number
}

interface RemoveInfo {
  windowId: number
  isWindowClosing: boolean
}

interface ChangeInfo {
  status?: string
  url?: string
  title?: string
}

const WINDOW = 1
const MAX_OPENS = 10
const OPENS_PERIOD_MS = 60 * 1000

// 一个扩展一分钟内能打开的标签页
export class OpenLimit {
  private readonly now: () => number
  private readonly times: Map<string, number[]> = new Map()
  private readonly told: Map<string, number> = new Map()

  constructor(now: () => number) {
    this.now = now
  }

  take(id: string): boolean {
    const now = this.now()
    const recent = (this.times.get(id) ?? []).filter((time: number): boolean => Math.abs(now - time) < OPENS_PERIOD_MS)
    const isAllowed = recent.length < MAX_OPENS
    this.times.set(id, isAllowed ? recent.concat([now]) : recent)
    return isAllowed
  }

  // 超出之后要不要告诉用户，一分钟只说一次
  tells(id: string): boolean {
    const now = this.now()
    const last = this.told.get(id)
    if (last !== undefined && Math.abs(now - last) < OPENS_PERIOD_MS) {
      return false
    }
    this.told.set(id, now)
    return true
  }
}

function stringsIn(value: Object | undefined): string[] {
  return Array.isArray(value) ?
    (value as Object[]).filter((item: Object): boolean => typeof item === 'string') as string[] : []
}

// 只看已安装的 manifest。读不懂时什么都看不到
export function tabAccess(manifestText: string, incognito: boolean): TabAccess {
  const access: TabAccess = { incognito: incognito, everything: false, hosts: [] }
  try {
    const manifest = JSON.parse(manifestText.replace(/^\uFEFF/, '')) as Record<string, Object>
    access.everything = stringsIn(manifest['permissions']).indexOf('tabs') >= 0
    access.hosts = stringsIn(manifest['host_permissions'])
  } catch (error) {
    // 保持没有权限
  }
  return access
}

// matches：MatchPattern.matchesPattern
export function visibleTabs(states: TabState[], access: TabAccess,
  matches: (pattern: string, url: string) => boolean): TabInfo[] {
  return states.filter((state: TabState): boolean => !state.incognito || access.incognito)
    .map((state: TabState, index: number): TabInfo => {
      const tab: TabInfo = {
        id: state.id, index: index, windowId: WINDOW, active: state.active, incognito: state.incognito,
        status: state.loading ? 'loading' : 'complete'
      }
      if (access.everything || access.hosts.some((pattern: string): boolean => matches(pattern, state.url))) {
        tab.url = state.url === '' ? 'about:blank' : state.url
        tab.title = state.title
      }
      return tab
    })
}

// 两次 visibleTabs 的结果之间发生了什么
export function tabEvents(before: TabInfo[], after: TabInfo[]): TabEvent[] {
  const events: TabEvent[] = []
  for (const old of before) {
    if (!after.some((tab: TabInfo): boolean => tab.id === old.id)) {
      const info: RemoveInfo = { windowId: WINDOW, isWindowClosing: false }
      events.push({ name: 'tabs.onRemoved', data: '[' + old.id + ',' + JSON.stringify(info) + ']' })
    }
  }
  const current = after.find((tab: TabInfo): boolean => tab.active === true)
  if (current !== undefined && before.find((tab: TabInfo): boolean => tab.active === true)?.id !== current.id) {
    const info: ActiveInfo = { tabId: current.id, windowId: WINDOW }
    events.push({ name: 'tabs.onActivated', data: JSON.stringify([info]) })
  }
  for (const tab of after) {
    const old = before.find((item: TabInfo): boolean => item.id === tab.id)
    if (old === undefined || (old.status === tab.status && old.url === tab.url && old.title === tab.title)) {
      continue
    }
    const change: ChangeInfo = {}
    if (old.status !== tab.status) {
      change.status = tab.status
    }
    if (old.url !== tab.url && tab.url !== undefined) {
      change.url = tab.url
    }
    if (old.title !== tab.title && tab.title !== undefined) {
      change.title = tab.title
    }
    events.push({ name: 'tabs.onUpdated', data: '[' + tab.id + ',' + JSON.stringify(change) + ',' + JSON.stringify(tab) + ']' })
  }
  return events
}
