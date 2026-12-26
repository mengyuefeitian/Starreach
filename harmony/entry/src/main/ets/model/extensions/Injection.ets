// 生成注入网页的脚本。系统没有隔离环境，扩展脚本和网页脚本在同一个环境里，所以假定网页有敌意。
//
// 每个扩展一段脚本，用 runJavaScriptOnDocumentStart 注入，scriptRules 为 ['*']：是否运行由脚本按网址判断，
// 因为系统的规则不支持路径和排除，而且一条写错就全部失效。
//
// 垫片（shim.js）的约定：
// - 内容是一个 JS 表达式，末尾不带分号，值为函数 (key, kind, pass) => { chrome, moduleName, useModule, fetch }。
// - 只在至少有一个 ISOLATED 脚本要运行的框架里调用，每个框架一次，同步，早于网页脚本。此时要保存用到的原生函数。
// - key 是本扩展在本网页组件里的握手密钥，原生侧凭它认出扩展，网页自报的扩展 ID 不可信。只用于握手，不要留在 chrome 能到达的地方。
//   网页改写内置函数后调用 document.open()，仍可能拿到它，所以原生侧还要核对地址，见 Bridge.ets。
// - 第二个参数 kind 只有 buildPageShim 使用。
// - pass 只有 buildInjection 使用：document.open() 之后，新的一份凭它向旧的一份要最早的 fetch，useModule('fetch', pass) 返回它。
//   同一个网页组件里每次都要相同。
// - 握手被拒时返回 undefined 或抛错，此框架里不运行 ISOLATED 脚本，MAIN 脚本照常。
// - moduleName 是网页全局里取用函数的名字，规则与 moduleAccessor 相同。useModule(step, value) 只在可以交出 chrome 时返回 true，
//   三个步骤见本文件末尾的 modulePrologue。
//
// 页面脚本得到的 fetch 是网页脚本运行之前的，不会经过扩展或网页改写的 window.fetch；网页自己的 window.fetch 照样可以改写。
//
// 已知限制：
// - XMLHttpRequest、history、JSON、canvas 等的改写在原型或共用的对象上，页面脚本与网页分不开。
// - import() 的模块在顶层自己声明了 fetch（或 chrome、window、self）时是语法错误，不能运行。
// - 扩展在网页打开之后才启用，网页又调用 document.open() 时，得到的可能是已经改写过的 fetch。
// - 某个文件有语法错误时，本扩展的页面脚本全部不运行，不影响其他扩展。网页 CSP 禁止 eval，无法逐个文件隔离。
// - 同一条目的文件共享 var 和普通 function，但不共享 let、const、class、async function 和生成器函数；不同条目之间只共享写到 window 上的内容。
// - 多个文件的条目里，文件开头的 'use strict' 不生效。
// - ISOLATED 脚本读取没有声明的名字得到 undefined，不抛 ReferenceError。import() 的模块里，没写 window. 的名字直接取自网页。
// - 非严格模式的函数直接调用时 this 是网页真正的 window，this.x = 1 会写到网页；window.f = 函数之后直接调用 f()，this 不等于 window。
// - 需要真正 window 的原生接口不接受代理，例如 new MouseEvent('click', { view: window })。
// - document.defaultView、event.view 和主页面里的 event.source 是真正的 window，与 window 比较为 false；window.onxxx = f 只存在扩展这边，不会触发，要用 addEventListener。
// - 直接写 eval(...) 时变量留在扩展里；window.eval(...) 和 new Function 在网页的全局环境执行，声明的变量会留在网页上。
// - MAIN 脚本的顶层 var 和 function 不会成为网页的全局变量。
// - 样式用 adoptedStyleSheets，不受网页 CSP 限制；网页可以移除它，@import 不生效，
//   相对地址按网页地址解析，__MSG_@@extension_id__ 不替换。
import type { ContentScript, SitePattern } from './MatchPattern'

// js、css 是文件内容，顺序与 script.js、script.css 相同
export interface InjectionSource {
  script: ContentScript
  js: string[]
  css: string[]
}

interface Rule {
  matches: SitePattern[]
  excludeMatches: SitePattern[]
  includeGlobs: string[]
  excludeGlobs: string[]
  allFrames: boolean
  runAt: string
  main: boolean
  scripted: boolean
  css: string[]
}

const SECRET = /^[A-Za-z0-9]{16,64}$/
const EXTENSION_ID = /^[a-p]{32}$/

// 网页脚本开始运行之后才执行的代码（代理、延后的脚本）只能用这里先保存的函数和语法本身，
// 不能调用 Array、Map、Function 原型上的方法，网页可能已经改写它们。
const CORE = `(key, pass, rules, shim) => {
'use strict';
const W = window, D = W.document, L = W.location, isTop = W === W.top;
const apply = Reflect.apply, getValue = Reflect.get, setValue = Reflect.set, define = Reflect.defineProperty;
const describe = Reflect.getOwnPropertyDescriptor, keysOf = Reflect.ownKeys, protoOf = Reflect.getPrototypeOf, remove = Reflect.deleteProperty;
const unscopables = Symbol.unscopables, Proxy0 = Proxy, listen = W.addEventListener, unlisten = W.removeEventListener;
const hasOwn = Object.prototype.hasOwnProperty, isEnumerable = Object.prototype.propertyIsEnumerable, valueOf0 = Object.prototype.valueOf;
const eval0 = W.eval, later = W.setTimeout, output = console, error = console.error;
const wrapped = new WeakMap(), getWrapped = wrapped.get, setWrapped = wrapped.set;
const report = e => { try { apply(error, output, ['[extension]', e]) } catch {} };

const scheme = L.protocol === 'https:' ? 'https' : L.protocol === 'http:' ? 'http' : '';
const host = scheme && L.hostname.replace(/[.]$/, ''), port = scheme && (L.port || (scheme === 'https' ? '443' : '80'));
const path = scheme && L.pathname + L.search, href = L.href;
const isAddress = host[0] === '[' || /(^|[.])[0-9]+$/.test(host);
const glob = (g, text) => {
  let at = 0, star = -1, resume = 0, next = 0;
  while (next < text.length) {
    if (g[at] === '*') { star = at++; resume = next }
    else if (at < g.length && g[at] === text[next]) { at++; next++ }
    else if (star >= 0) { at = star + 1; next = ++resume }
    else return false;
  }
  while (g[at] === '*') at++;
  return at === g.length;
};
const matches = p => (p.scheme === '*' || p.scheme === scheme) && (p.port === '*' || p.port === port) &&
  (p.subdomains ? !isAddress && (host === p.host || host.endsWith('.' + p.host)) : p.host === '*' || p.host === host) &&
  (glob(p.path, path) || p.path === path + '/*');
const active = rules.map(r => scheme !== '' && (isTop || r.allFrames) && r.matches.some(matches) && !r.excludeMatches.some(matches) &&
  (r.includeGlobs.length === 0 || r.includeGlobs.some(g => glob(g, href))) && !r.excludeGlobs.some(g => glob(g, href)));

// 不用 new 也常被直接调用的内置函数：没被改写时原样返回，保持 x.constructor === Object 成立
const callable = { __proto__: null };
for (const k of ['Object', 'Array', 'String', 'Number', 'Boolean', 'Symbol', 'BigInt', 'Date', 'RegExp', 'Function', 'Error',
  'TypeError', 'RangeError', 'SyntaxError', 'ReferenceError', 'EvalError', 'URIError', 'AggregateError']) callable[k] = W[k];

// G 是扩展看到的 window：读取穿透到网页，写入留在 own。S 只用于 with，让没声明的名字也归扩展
let G, S;
const createScope = (chrome, fetch0) => {
  const own = { __proto__: null, chrome, browser: undefined };
  const wrap = f => {
    let p = apply(getWrapped, wrapped, [f]);
    if (p === undefined) {
      // 原生函数要求 this 是真正的 window；网页的函数也不能从 this 拿到代理。只有这三个查的是对象本身，要看扩展这边
      const target = f === hasOwn || f === isEnumerable || f === valueOf0 ? G : W;
      p = new Proxy0(f, { __proto__: null, apply: (t, self, args) => apply(t, self === G || self === S ? target : self, args) });
      apply(setWrapped, wrapped, [f, p]);
    }
    return p;
  };
  const read = k => {
    const v = W[k];
    if (v === W) return G;
    // eval 包上一层就变成全局执行，变量会漏到网页
    if (typeof v !== 'function' || v === eval0) return v;
    const isClass = typeof k === 'string' && k[0] >= 'A' && k[0] <= 'Z' && 'prototype' in v;
    return isClass && (!(k in callable) || callable[k] === v) ? v : wrap(v);
  };
  G = new Proxy0(own, {
    __proto__: null,
    get: (t, k) => k in t ? getValue(t, k, G) : read(k),
    set: (t, k, v) => { if (k === 'location') { W.location = v; return true } return setValue(t, k, v) },
    has: (t, k) => k in t || k in W,
    deleteProperty: (t, k) => remove(t, k),
    defineProperty: (t, k, d) => define(t, k, d),
    getOwnPropertyDescriptor: (t, k) => {
      if (k in t) return describe(t, k);
      const d = describe(W, k);
      return d && { __proto__: null, value: read(k), writable: true, enumerable: d.enumerable, configurable: true };
    },
    ownKeys: t => {
      const keys = keysOf(t), page = keysOf(W);
      for (let i = 0; i < page.length; i++) if (!(page[i] in t)) keys[keys.length] = page[i];
      return keys;
    },
    getPrototypeOf: () => protoOf(W), setPrototypeOf: () => false, preventExtensions: () => false
  });
  own.window = own.self = own.globalThis = own.frames = G;
  if (typeof fetch0 === 'function') own.fetch = wrap(fetch0);
  // 应用自己也在后面改写它，扩展登记的监听不能算作网页的，见 TabDiscard.ets
  own.addEventListener = wrap(listen);
  if (isTop) own.top = own.parent = G;
  S = new Proxy0({ __proto__: null }, {
    __proto__: null,
    has: () => true,
    get: (t, k) => k === unscopables ? undefined : G[k],
    set: (t, k, v) => setValue(G, k, v),
    deleteProperty: (t, k) => remove(G, k)
  });
};

let ready = false;
if (rules.some((r, i) => active[i] && r.scripted && !r.main)) {
  try {
    const made = shim(key, '', pass), chrome = made && made.chrome;
    if (typeof chrome === 'object' && chrome !== null) {
      createScope(chrome, made.fetch);
      const name = made.moduleName, useModule = made.useModule;
      if (name && useModule) {
        const pack = Object.freeze({ __proto__: null, chrome, globalThis: G, window: G, self: G, fetch: G.fetch });
        const use = (step, value) => {
          const given = useModule(step, value);
          return given === true ? pack : typeof given === 'function' ? given : undefined;
        };
        if (name in W || !define(W, name, { __proto__: null, value: use }))
          throw new Error('module accessor is taken');
      }
      ready = true;
    }
  } catch (e) { report(e) }
}

const files = { __proto__: null };
const run = phase => {
  for (let i = 0; i < rules.length; i++) {
    if (files[i] === undefined || rules[i].runAt !== phase) continue;
    try { apply(apply(files[i], S, []), rules[i].main ? W : G, [report]) } catch (e) { report(e) }
  }
};
const finish = () => { run('document_end'); apply(later, W, [() => run('document_idle'), 0]) };
const api = {
  __proto__: null,
  on: i => active[i] && (rules[i].main || ready),
  add: (i, file) => { files[i] = file },
  start: () => {
    rules.forEach((r, i) => active[i] && r.css.forEach(text => {
      try {
        const sheet = new CSSStyleSheet();
        sheet.replaceSync(text);
        D.adoptedStyleSheets = [...D.adoptedStyleSheets, sheet];
      } catch (e) { report(e) }
    }));
    run('document_start');
    if (!rules.some((r, i) => files[i] !== undefined && r.runAt !== 'document_start')) return;
    if (D.readyState !== 'loading') return finish();
    // window 的捕获阶段最先收到，网页拦不住；网页自己派发的事件不算
    const loaded = event => {
      if (!event.isTrusted) return;
      apply(unlisten, W, ['DOMContentLoaded', loaded, true]);
      finish();
    };
    apply(listen, W, ['DOMContentLoaded', loaded, true]);
  }
};
// 不经过 Reflect.apply：网页改写它就能拿到整段脚本的文字
return content => { api.content = content; api.content() };
}`

function toRule(source: InjectionSource): Rule {
  const script = source.script
  const rule: Rule = {
    matches: script.matches,
    excludeMatches: script.excludeMatches,
    includeGlobs: script.includeGlobs,
    excludeGlobs: script.excludeGlobs,
    allFrames: script.allFrames,
    runAt: script.runAt,
    main: script.world === 'MAIN',
    scripted: source.js.length > 0,
    css: source.css
  }
  return rule
}

// 每段内容后面都要换行，免得被末尾的 // 注释掉
function body(files: string[]): string {
  if (files.length === 1) {
    return files[0] + '\n'
  }
  return files.map((text: string): string => 'try{' + text + '\n}catch(e){arguments[0](e)}').join('\n')
}

// 扩展文件里多写几个括号就能跳出外层函数，在没声明的网页上运行。所以每个条目放进一个标签带随机数的代码块，
// 末尾有 break：跳出代码块后标签不存在，整段脚本成为语法错误，什么都不运行。
// 文件也可以用 /* 或反引号吞掉后面的内容，所以最后一个文件之后只能有这里的固定文字，不能有 */、引号或反引号，
// 也不能有样式、匹配规则和垫片：它们可能含有闭合注释的文字。
function gated(source: InjectionSource, index: number, mark: string): string {
  if (source.js.length === 0) {
    return ''
  }
  const label = 'L' + mark + '_' + index
  const code = 'return function(){' + body(source.js) + '}'
  const file = source.script.world === 'MAIN' ? code : 'with(this){' + code + '}'
  return label + ':{if(!this.on(' + index + '))break ' + label + ';this.add(' + index + ',function(){' + file + '});break ' +
    label + ';}\n'
}

// key 和 mark 由原生侧为每个扩展、每个网页组件随机生成，pass 为每个网页组件生成一次，16 到 64 个字母和数字；
// 格式不对或有相同的时返回空，不注入。
// key 只作为参数出现一次；mark 用在代码块的标签里，网页可能读到。
// 扩展代码要非严格模式，而核心是严格模式，所以分开写；外层函数里没有任何变量，扩展代码不会碰到。
export function buildInjection(scripts: InjectionSource[], shim: string, key: string, mark: string,
  pass: string): string {
  if (scripts.length === 0 || !SECRET.test(key) || !SECRET.test(mark) || !SECRET.test(pass) || key === mark ||
    pass === key || pass === mark) {
    return ''
  }
  const files = scripts.map((source: InjectionSource, index: number): string => gated(source, index, mark)).join('')
  const rules = JSON.stringify(scripts.map((source: InjectionSource): Rule => toRule(source)))
  return '(' + CORE + ')(' + JSON.stringify(key) + ',' + JSON.stringify(pass) + ',' + rules + ',(' + shim + '\n))(function(){\n' + files + 'this.start();});'
}

// 扩展自己的页面和后台用的脚本，要在扩展的任何脚本之前运行一次。内容自带密钥，两种装法任选：
// - 用 runJavaScriptOnDocumentStart 注入。扩展页面的 CSP 不允许内联脚本，但不限制这种注入。
// - 作为页面的第一个 <script src> 普通脚本。只能应答给 resourceAccess 为 extension 的请求，不能让网页读到。
// 只有应用用 ExpectedPage 打开的扩展页面能握手成功，其他地方运行它没有作用。系统自带的 window.chrome 可以赋值替换。
// network 是 network.js 的内容，把页面的 fetch 和 XMLHttpRequest 换成代发的，只在这里使用，网页的注入脚本里没有。
// kind 为 offscreen 时只有 runtime。background、offscreen 会发 page.ready，其余页面传空。密钥格式不对时返回空。
export function buildPageShim(shim: string, network: string, key: string, kind: '' | 'background' | 'offscreen'): string {
  return SECRET.test(key) ?
    '{const made=(' + shim + '\n)("' + key + '","' + kind + '");if(made){window.chrome=made.chrome;(' + network + '\n)(made.network)}}' : ''
}

// run：同一个 window 里第几次运行。网页调用 document.open() 后系统会再注入一次，旧的取用函数和模块都还在，所以要换名字和地址。
// 名字的规则与 shim.js 的 moduleName 相同
function moduleAccessor(id: string, run: number): string {
  return 'starreach_' + id + (run === 1 ? '' : '_' + run)
}

// 网页里 import() 的模块分三段，浏览器按顺序执行，中间不会插入网页的代码：
// - moduleOpening：一次性地址，凭这个地址让取用函数放行一次（open）。
// - 正文：modulePrologue 加文件内容，开头取走 chrome（take）。
// - moduleWrapper：扩展 import() 得到的就是它，也是一次性地址。加载前两段，转出正文的导出，最后收回放行（close）。
// 正文的地址和内容每次都相同：V8 的编译缓存按地址和内容认脚本，不同时每个网页都留下一整份脚本和编译结果，普通的回收清不掉。
// 所以凭据只能放在前面很短的一段里。id 不对时返回空，此时不要发出内容。
export function moduleWrapper(id: string, run: number, opening: string, body: string): string {
  return EXTENSION_ID.test(id) ?
    'import "' + opening + '";import * as m from "' + body + '";export * from "' + body + '";export default m.default;' +
      moduleAccessor(id, run) + '("close");' : ''
}

export function moduleOpening(id: string, run: number): string {
  return EXTENSION_ID.test(id) ? moduleAccessor(id, run) + '("open",import.meta.url);' : ''
}

// 接在被其他模块导入的模块文件后面，说明它有多大，见 shim.js 的 countScript。它不能得到 chrome。
// 单独一行：文件可能以注释结尾。名字前面不写 globalThis.，文件可能自己声明了它
export function moduleCount(id: string, bytes: number): string {
  const name = moduleAccessor(id, 1)
  return EXTENSION_ID.test(id) && Number.isSafeInteger(bytes) && bytes >= 0 ?
    '\n;typeof ' + name + "==='function'&&" + name + "('count'," + bytes + ');' : ''
}

// bytes 是文件大小
export function modulePrologue(id: string, run: number, bytes: number): string {
  return EXTENSION_ID.test(id) && Number.isSafeInteger(bytes) && bytes >= 0 ?
    'const {chrome,globalThis,window,self,fetch}=' + moduleAccessor(id, run) + '("take",' + bytes + ');' : ''
}
