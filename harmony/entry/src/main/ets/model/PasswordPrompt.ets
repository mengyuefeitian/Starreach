// 网页提交内容的解析与“保存/更新/不提示”决策。不写任何 import。
export interface Submitted {
  username: string
  password: string
}

interface BridgeMessage {
  token: string
  username: string
  passwords: string[]
}

export type PromptKind = 'save' | 'update' | 'none'

// Asset Store 单条敏感数据上限
const MAX_SECRET_BYTES: number = 1024

function utf8Length(text: string): number {
  return encodeURIComponent(text).replace(/%[0-9A-F]{2}/g, 'x').length
}

// 1 个取它；2 个相同取它（注册），不同取第二个（改密）；3 个且后两个相同取新密码。
function chosenPassword(passwords: string[]): string {
  if (passwords.length === 1 || passwords.length === 2) return passwords[passwords.length - 1]
  if (passwords.length === 3 && passwords[1] === passwords[2]) return passwords[1]
  return ''
}

function encodes(submitted: Submitted): boolean {
  try {
    // 孤立代理项无法编码保存，utf8Length 会抛错
    return utf8Length(JSON.stringify(submitted)) <= MAX_SECRET_BYTES &&
      utf8Length(submitted.username) + utf8Length(submitted.password) <= MAX_SECRET_BYTES
  } catch (error) {
    return false
  }
}

// 能否作为一条记录保存：账号和密码都非空且不超过单条上限
export function fitsSecret(submitted: Submitted): boolean {
  return submitted.username.length > 0 && submitted.password.length > 0 && encodes(submitted)
}

export function parseBridgeMessage(raw: string, expectedToken: string): Submitted | null {
  try {
    const message = JSON.parse(raw) as BridgeMessage
    if (!message || expectedToken.length === 0 || message.token !== expectedToken) return null
    if (typeof message.username !== 'string' || !Array.isArray(message.passwords) ||
      !message.passwords.every((item: string) => typeof item === 'string')) return null
    const password: string = chosenPassword(message.passwords)
    const result: Submitted = { username: message.username.trim(), password: password }
    return password.length > 0 && encodes(result) ? result : null
  } catch (error) {
    return null
  }
}

export function decidePrompt(mode: string, isPrivate: boolean, origin: string, submitted: Submitted,
  known: Submitted[], never: string[]): PromptKind {
  if (mode !== 'local' || isPrivate || origin.length === 0 || never.indexOf(origin) >= 0) return 'none'
  // 两步登录的密码页没有账号：密码已经存过就不再问
  if (submitted.username.length === 0 && known.some((item: Submitted) => item.password === submitted.password)) return 'none'
  const same = known.find((item: Submitted) => item.username === submitted.username)
  if (!same) return 'save'
  return same.password === submitted.password ? 'none' : 'update'
}
