// chrome.alarms 的定时器。整个应用只用一个系统计时器，按最近的一个设置。
// 应用挂起期间计时器不走，回到前台时调用 check，过期的各补发一次。
import type { AlarmInfo, AlarmsWork } from './NativeHandlers'

export interface AlarmClockWork {
  now: () => number
  // 返回取消函数
  later: (run: () => void, ms: number) => () => void
  save: (text: string) => void
  // 后台能不能接收事件。不能时到期的先留着，能接收之后要调用 check
  isReady: (id: string) => boolean
  // 触发 alarms.onAlarm
  fire: (id: string, alarm: AlarmInfo) => void
}

interface Entry {
  id: string
  alarm: AlarmInfo
}

interface Saved {
  id: string
  name: string
  scheduledTime: number
  periodInMinutes?: number
}

const MINUTE = 60000
// 系统计时器超过 2^31 毫秒会立即触发，到点后重新计算
const MAX_WAIT = 24 * 60 * MINUTE
// 与 Chrome 相同
const MAX_ALARMS = 500
const EXTENSION_ID = /^[a-p]{32}$/

function isTime(value: Object | null | undefined): boolean {
  return typeof value === 'number' && Number.isFinite(value as number)
}

// 内容可能已经损坏，认不出的条目去掉
function readSaved(text: string): Entry[] {
  let values: Object | null = null
  try {
    values = JSON.parse(text) as Object | null
  } catch (error) {
    return []
  }
  const entries: Entry[] = []
  for (const value of Array.isArray(values) ? values as (Object | null)[] : []) {
    if (typeof value !== 'object' || value === null) {
      continue
    }
    const saved = value as Record<string, Object>
    const period: Object | undefined = saved['periodInMinutes']
    if (typeof saved['id'] === 'string' && EXTENSION_ID.test(saved['id'] as string) &&
      typeof saved['name'] === 'string' && isTime(saved['scheduledTime']) &&
      (period === undefined || (isTime(period) && (period as number) > 0))) {
      entries.push(entryOf(saved['id'] as string, saved['name'] as string, saved['scheduledTime'] as number,
        period as number | undefined))
    }
  }
  return entries
}

function entryOf(id: string, name: string, time: number, period: number | undefined): Entry {
  const alarm: AlarmInfo = { name: name, scheduledTime: time }
  if (period !== undefined) {
    alarm.periodInMinutes = period
  }
  const entry: Entry = { id: id, alarm: alarm }
  return entry
}

export class AlarmClock implements AlarmsWork {
  private readonly work: AlarmClockWork
  private entries: Entry[]
  private cancel: () => void = (): void => {}

  // saved 是上次 save 的内容。第一次 check 或 set 之前不计时，那时扩展还没有启动
  constructor(work: AlarmClockWork, saved: string) {
    this.work = work
    this.entries = readSaved(saved)
  }

  set: (id: string, alarm: AlarmInfo) => void = (id: string, alarm: AlarmInfo): void => {
    const others = this.entries.filter((item: Entry): boolean => item.id !== id || item.alarm.name !== alarm.name)
    if (others.filter((item: Entry): boolean => item.id === id).length >= MAX_ALARMS) {
      throw new Error('Too many alarms')
    }
    this.replace(others.concat([entryOf(id, alarm.name, alarm.scheduledTime, alarm.periodInMinutes)]))
  }

  list: (id: string) => AlarmInfo[] = (id: string): AlarmInfo[] =>
    this.entries.filter((item: Entry): boolean => item.id === id).map((item: Entry): AlarmInfo => item.alarm)

  clear: (id: string, name: string) => boolean = (id: string, name: string): boolean => {
    const rest = this.entries.filter((item: Entry): boolean => item.id !== id || item.alarm.name !== name)
    const found = rest.length < this.entries.length
    if (found) {
      this.replace(rest)
    }
    return found
  }

  // 扩展更新或删除之后调用。停用时保留，再启用后继续
  forget(id: string): void {
    const rest = this.entries.filter((item: Entry): boolean => item.id !== id)
    if (rest.length < this.entries.length) {
      this.replace(rest)
    }
  }

  check(): void {
    const now = this.work.now()
    const isDue = (item: Entry): boolean => item.alarm.scheduledTime <= now && this.work.isReady(item.id)
    const due = this.entries.filter(isDue)
      .sort((left: Entry, right: Entry): number => left.alarm.scheduledTime - right.alarm.scheduledTime)
    if (due.length === 0) {
      this.schedule()
      return
    }
    const next: Entry[] = []
    for (const item of this.entries) {
      const period = item.alarm.periodInMinutes
      if (due.indexOf(item) < 0) {
        next.push(item)
      } else if (period !== undefined) {
        // 错过的几次合成一次，之后仍按原来的节奏
        const missed = Math.floor((now - item.alarm.scheduledTime) / (period * MINUTE)) + 1
        next.push(entryOf(item.id, item.alarm.name, item.alarm.scheduledTime + missed * period * MINUTE, period))
      }
    }
    this.replace(next)
    due.forEach((item: Entry): void => this.work.fire(item.id, item.alarm))
  }

  // 界面没有了，不再计时，内容保留
  pause(): void {
    this.cancel()
  }

  private replace(entries: Entry[]): void {
    this.entries = entries
    const saved = entries.map((item: Entry): Saved => {
      const one: Saved = {
        id: item.id, name: item.alarm.name, scheduledTime: item.alarm.scheduledTime,
        periodInMinutes: item.alarm.periodInMinutes
      }
      return one
    })
    this.work.save(JSON.stringify(saved))
    this.schedule()
  }

  private schedule(): void {
    this.cancel()
    const ready = this.entries.filter((item: Entry): boolean => this.work.isReady(item.id))
    if (ready.length === 0) {
      return
    }
    const first = ready.reduce((time: number, item: Entry): number =>
      Math.min(time, item.alarm.scheduledTime), Number.MAX_VALUE)
    this.cancel = this.work.later((): void => this.check(), Math.min(Math.max(first - this.work.now(), 0), MAX_WAIT))
  }
}
