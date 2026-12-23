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
  // 自动填充只会写这两个框（与 fillScript 一致），按钮也只跟着它们
  var fillable = function (element) {
    var password = passwordInputs(null).filter(visible)[0]
    return !!password && !!element && (element === password || element === usernameFor(inputs(), password))
  }
  var anchor = null, shown = false, queued = false
  var hide = function () {
    anchor = null
    if (shown && window[name]) { shown = false; window[name].field(token, 0, 0, 0, 0) }
  }
  // 坐标以可视区域宽度为单位：原生侧乘网页控件宽度即可，缩放和平移都已计入
  var place = function () {
    if (!anchor || !window[name]) return
    if (!fillable(anchor)) { hide(); return }
    var rect = anchor.getBoundingClientRect(), view = window.visualViewport
    var width = view ? view.width : window.innerWidth
    shown = true
    window[name].field(token, (rect.left - (view ? view.offsetLeft : 0)) / width,
      (rect.top - (view ? view.offsetTop : 0)) / width, rect.width / width, rect.height / width)
  }
  var show = function (element) {
    if (!fillable(element)) return
    anchor = element
    place()
    // 键盘弹出会挪动网页，稍后再报一次
    setTimeout(place, 350)
  }
  var replace = function () {
    if (!anchor || queued) return
    queued = true
    setTimeout(function () { queued = false; place() }, 50)
  }
  document.addEventListener('focusin', function (event) { show(event.target) }, true)
  document.addEventListener('focusout', function () {
    setTimeout(function () { if (document.activeElement !== anchor) hide() }, 200)
  }, true)
  document.addEventListener('scroll', replace, true)
  window.addEventListener('resize', replace)
  window.addEventListener('starreach:filled', hide)
  if (window.visualViewport) {
    window.visualViewport.addEventListener('resize', replace)
    window.visualViewport.addEventListener('scroll', replace)
  }
  document.addEventListener('submit', function (event) { report(event.target) }, true)
  document.addEventListener('keydown', function (event) {
    if (event.key === 'Enter' && event.target && event.target.type === 'password') report(event.target.form)
  }, true)
  document.addEventListener('click', function (event) {
    show(event.target)
    var target = event.target && event.target.closest &&
      event.target.closest('button, input[type=submit], input[type=button], [role=button]')
    if (!target) return
    // 只认像登录的按钮，否则“显示密码”之类会把半截密码当成提交
    var label = (target.textContent || target.value || target.getAttribute('aria-label') || '').trim()
    if (/登录|登入|登陆|注册|提交|下一步|确定|确认|继续|log\\s?-?in|sign\\s?-?(in|up)|submit|continue|next/i.test(label)) {
      report(target.form || null)
    }
  }, true)
  new MutationObserver(replace).observe(document.documentElement, { childList: true, subtree: true, attributes: true })
  show(document.activeElement)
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
  // 填完让输入框失焦：收起键盘和自动填充按钮
  if (document.activeElement && document.activeElement.blur) document.activeElement.blur()
  // 网页此时没有原生焦点，blur() 不派发 focusout，要另外通知
  window.dispatchEvent(new Event('starreach:filled'))
  return 'filled'
})()`
}
