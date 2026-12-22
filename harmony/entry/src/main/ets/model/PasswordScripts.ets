// 注入网页的脚本。所有外部值一律经 JSON.stringify 嵌入。不写任何 import。
const HELPERS: string = `
  var visible = function (input) { return input.getClientRects().length > 0 }
  var inputs = function () { return Array.prototype.slice.call(document.querySelectorAll('input')) }
  var usernameFor = function (all, passwordInput) {
    for (var i = all.indexOf(passwordInput) - 1; i >= 0; i--) {
      var type = all[i].type
      if ((type === 'text' || type === 'email' || type === 'tel') && all[i].form === passwordInput.form && visible(all[i])) {
        return all[i]
      }
    }
    return null
  }
`

// origin 是签发令牌时的页面来源：脚本真正执行时页面若已换走，什么都不做。
export function detectionScript(bridge: string, token: string, origin: string): string {
  return `(function () {
  if (location.origin !== ${JSON.stringify(origin)}) return
  var key = '__starreachPasswords'
  if (window[key]) return
  window[key] = true
  var name = ${JSON.stringify(bridge)}, token = ${JSON.stringify(token)}
  ${HELPERS}
  var passwordInputs = function (form) {
    return inputs().filter(function (input) {
      return input.type === 'password' && (!form || input.form === form)
    })
  }
  var report = function (form) {
    var filled = passwordInputs(form).filter(function (input) { return input.value })
    if (!filled.length || !window[name]) return
    var user = usernameFor(inputs(), filled[0])
    window[name].submit(JSON.stringify({
      token: token, username: user ? user.value : '',
      passwords: filled.map(function (input) { return input.value })
    }))
  }
  var last = false
  var announce = function () {
    var present = passwordInputs(null).some(visible)
    if (present !== last && window[name]) { last = present; window[name].hasPassword(token, present) }
  }
  document.addEventListener('submit', function (event) { report(event.target) }, true)
  document.addEventListener('keydown', function (event) {
    if (event.key === 'Enter' && event.target && event.target.type === 'password') report(event.target.form)
  }, true)
  document.addEventListener('click', function (event) {
    var target = event.target && event.target.closest &&
      event.target.closest('button, input[type=submit], input[type=button], [role=button]')
    if (!target) return
    // 只认像登录的按钮，否则“显示密码”之类会把半截密码当成提交
    var label = (target.textContent || target.value || target.getAttribute('aria-label') || '').trim()
    if (/登录|登入|登陆|注册|提交|下一步|确定|确认|继续|log\\s?-?in|sign\\s?-?(in|up)|submit|continue|next/i.test(label)) {
      report(target.form || null)
    }
  }, true)
  var queued = false
  new MutationObserver(function () {
    if (queued) return
    queued = true
    setTimeout(function () { queued = false; announce() }, 300)
  }).observe(document.documentElement, { childList: true, subtree: true, attributes: true })
  announce()
})()`
}

// 求值结果：'filled' | 'origin_mismatch' | 'no_field'。来源检查与写入在同一段脚本里，中间无法被换页。
export function fillScript(origin: string, username: string, password: string): string {
  return `(function () {
  if (location.origin !== ${JSON.stringify(origin)}) return 'origin_mismatch'
  ${HELPERS}
  var all = inputs()
  var target = all.filter(function (input) { return input.type === 'password' && visible(input) })[0]
  if (!target) return 'no_field'
  var write = function (input, value) {
    Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value').set.call(input, value)
    input.dispatchEvent(new Event('input', { bubbles: true }))
    input.dispatchEvent(new Event('change', { bubbles: true }))
  }
  var user = usernameFor(all, target)
  if (user && ${JSON.stringify(username)}) write(user, ${JSON.stringify(username)})
  write(target, ${JSON.stringify(password)})
  return 'filled'
})()`
}
