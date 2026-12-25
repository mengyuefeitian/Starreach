// 后台页面的内容。扩展地址上不能注册真正的 service worker，所以用一个不显示的网页执行它的脚本。
// 页面在扩展的 CSP 下运行，不能有内联脚本，全部用文件；manifest 是扩展写的，地址由调用方用 extensionUrl 编码。
export interface BackgroundScript {
  // 包内路径，还没有检查是否存在
  path: string
  isModule: boolean
}

// 网页组件专用的文件，包内即使有同名文件也用不到。下划线开头的名字由浏览器保留
export const SHIM_FILE = '_starreach/shim.js'
export const WORKER_FILE = '_starreach/worker.js'
export const BACKGROUND_FILE = '_starreach_background.html'

const MAX_IMPORTS = 100
const IMPORT_CALL = /(^|[^\w$])importScripts\s*\(([^()]*)\)/g
const LITERALS = /^\s*(?:(?:'[^'\\\n]*'|"[^"\\\n]*"|`[^`\\$]*`)\s*(?:,\s*|$))+$/

function asObject(value: Object | null | undefined): Record<string, Object> | undefined {
  return typeof value === 'object' && value !== null && !Array.isArray(value) ? value as Record<string, Object> : undefined
}

// 没有后台或读不懂时返回 undefined
export function backgroundScript(manifestJson: string): BackgroundScript | undefined {
  try {
    const text = manifestJson.charCodeAt(0) === 0xFEFF ? manifestJson.substring(1) : manifestJson
    const background = asObject(asObject(JSON.parse(text) as Object | null)?.['background'])
    const worker: Object | undefined = background?.['service_worker']
    if (typeof worker !== 'string' || worker === '') {
      return undefined
    }
    const script: BackgroundScript = {
      path: (worker as string).replace(/^(\.?\/)+/, ''), isModule: background?.['type'] === 'module'
    }
    return script
  } catch (error) {
    return undefined
  }
}

// 与 path 同一目录：service worker 里的相对地址是相对它自己的脚本
export function besideScript(path: string, name: string): string {
  return path.substring(0, path.lastIndexOf('/') + 1) + name
}

function resolved(name: string, from: string): string {
  // 带协议的和 // 开头的不是包内文件
  if (name === '' || name.startsWith('//') || /^[a-z][a-z0-9+.-]*:/i.test(name)) {
    return ''
  }
  const parts: string[] = []
  for (const part of (name.startsWith('/') ? name.substring(1) : besideScript(from, name)).split('/')) {
    if (part === '..') {
      if (parts.length === 0) {
        return ''
      }
      parts.pop()
    } else if (part !== '.') {
      parts.push(part)
    }
  }
  return parts.join('/')
}

// importScripts 要同步执行别的文件，CSP 不允许 eval 和内联脚本，网页里做不到。所以找出直接写着文件名的调用，
// 在后台脚本之前先加载。限制：调用之前的代码会晚于被引入的文件执行；用变量拼出的名字找不到，调用时报错。
export function importedScripts(source: string, path: string): string[] {
  const found: string[] = []
  for (const call of Array.from(source.matchAll(IMPORT_CALL))) {
    const at = call.index ?? 0
    const line = source.substring(source.lastIndexOf('\n', at) + 1, at)
    if (/^\s*(\/\/|\*|\/\*)/.test(line + call[1]) || !LITERALS.test(call[2])) {
      continue
    }
    for (const literal of Array.from(call[2].matchAll(/'[^']*'|"[^"]*"|`[^`]*`/g))) {
      const file = resolved(literal[0].slice(1, -1), path)
      if (file !== '' && found.indexOf(file) < 0 && found.length < MAX_IMPORTS) {
        found.push(file)
      }
    }
  }
  return found
}

// before 按顺序在后台脚本之前执行。都放在 body 里：沉浸式翻译启动时要往 document.body 加 iframe
export function backgroundPage(before: string[], script: string, isModule: boolean): string {
  return '<!DOCTYPE html><html><head><meta charset="utf-8"></head><body>\n' +
    before.map((address: string): string => '<script src="' + address + '"></script>\n').join('') +
    '<script' + (isModule ? ' type="module"' : '') + ' src="' + script + '"></script>\n</body></html>\n'
}
