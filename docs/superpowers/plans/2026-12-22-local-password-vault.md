# 星域本地密码库（第一阶段）Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 星域自己加密保存、填充、提示保存和更新网站密码，并可改用系统密码保险箱。

**Architecture:** 规则和注入脚本放在无导入的纯模块（node 可测）；`PasswordVault` 封装 Asset Store；`WebPane` 注入检测脚本并接收消息；`Browser.ets` 只做设置、提示条和页面入口。

**Tech Stack:** ArkTS、ArkWeb、`@kit.AssetStoreKit`、`@kit.UserAuthenticationKit`、node:test。

**Spec:** 《身份验证器辅助》方案文档（不在本仓库） 第 2、3、4 节

## Global Constraints

- 分支 `dev`；每个提交 `versionCode` +1（当前 1000130），首个提交 `versionName` 设为 `1.5.1`，同步 `app.json5`、`Browser.ets`、`README.md`、`docs/index.html`。
- 设置项：`仅本地保存`（默认）/ `系统密码保险箱` / `星枢令 App`（本阶段隐藏）。存储键 `password_save_mode`，值 `local` | `system`。
- `enableAutoFill` 仅在 `system` 且非无痕时为 `true`。
- 无痕标签页、非 HTTPS、JavaScript 关闭：不检测、不提示、不填充。
- `PasswordPolicy.ets`、`PasswordPrompt.ets`、`PasswordScripts.ets` 不写任何 `import`（测试用 `stripTypeScriptTypes` + data URL 加载）。
- 密码不进日志、历史、剪贴板、Preferences。
- 全部任务完成后才发版：默认关闭系统保险箱必须和本地保存同版发布。
- 测试：`/opt/homebrew/bin/node --test harmony/tests/*.test.mjs`

## Review Focus

- 内嵌第三方 iframe 直接调用桥对象提交假账号 → 无令牌，丢弃。
- 点登录后页面已跳到别的域名才弹提示 → 条目仍记在提交时的来源下。
- 分步登录只抓到密码 → 提示条账号为空且可填写，不存空账号。
- 账号密码含引号、反斜杠、`</script>`、emoji → 填充后逐字一致，不执行任何代码。
- 设备没设锁屏密码 → 可以保存，查看和填充被拒并说明原因。

---

### Task 1: 验证平台能力（需要真机或模拟器）

**Files:**
- Create: `docs/verification/password-vault-spike.md`（记录结论；验证代码不提交）

- [ ] Asset Store：`add`（带 `REQUIRE_ATTR_ENCRYPTED`）、批量查询取回 `DATA_LABEL_NORMAL_1/2`、`RETURN_LIMIT=40` 分页、单条取密文、`update`、`remove`
- [ ] `enableAutoFill(false)` 后网页登录不再出现系统保险箱的保存和填充提示
- [ ] `javaScriptProxy` 在跨域 iframe 里是否可见（记录结果；令牌校验无论结果都保留）
- [ ] 任一项不成立就停下，回到方案调整
- [ ] Commit `docs: password vault platform checks`

### Task 2: 来源与匹配规则

**Files:**
- Create: `harmony/entry/src/main/ets/model/PasswordPolicy.ets`
- Test: `harmony/tests/password-policy.test.mjs`

**Interfaces:**
- Produces:
  - `type PasswordSaveMode = 'local' | 'system'`；`parseSaveMode(raw: string): PasswordSaveMode`
  - `originOf(url: string): string`（`https://host[:port]`，小写，省略 443；其他返回 `''`）
  - `interface CredentialMeta { id: string; origin: string; username: string; updatedAt: number }`
  - `interface Matches { exact: CredentialMeta[]; related: CredentialMeta[] }`
  - `matchCredentials(list: CredentialMeta[], pageOrigin: string): Matches`：`related` 为同主域名的其他主机，二级后缀表照抄 ArcaneKey `DomainUtil.ets` 的 `MULTI_PART_SUFFIXES`

- [ ] **Step 1: 写失败测试**

```js
assert.equal(originOf('HTTPS://Example.com:443/a?b'), 'https://example.com')
assert.equal(originOf('https://example.com:8443/'), 'https://example.com:8443')
for (const u of ['http://example.com', 'about:blank', 'data:text/html,x', '']) assert.equal(originOf(u), '')
assert.equal(originOf('https://example.com@evil.test/'), 'https://evil.test')
assert.equal(parseSaveMode('arcane'), 'local')
const m = matchCredentials([meta('https://a.example.com'), meta('https://www.example.com'), meta('https://example.com.evil.test')], 'https://www.example.com')
assert.deepEqual(m.exact.map(c => c.origin), ['https://www.example.com'])
assert.deepEqual(m.related.map(c => c.origin), ['https://a.example.com'])
assert.equal(matchCredentials([meta('https://a.github.io')], 'https://b.github.io').related.length, 0)
assert.equal(matchCredentials([meta('https://example.com:8443')], 'https://example.com').exact.length, 0)
```

- [ ] **Step 2: 跑测试确认失败** → **Step 3: 实现** → **Step 4: 跑测试通过**
- [ ] **Step 5: Commit** `feat: password origin matching rules`

### Task 3: 提交解析与提示决策

**Files:**
- Create: `harmony/entry/src/main/ets/model/PasswordPrompt.ets`
- Test: `harmony/tests/password-prompt.test.mjs`

**Interfaces:**
- Produces:
  - `interface Submitted { username: string; password: string }`
  - `parseBridgeMessage(raw: string, expectedToken: string): Submitted | null`。消息格式 `{"token","username","passwords":[...]}`
  - `type PromptKind = 'save' | 'update' | 'none'`
  - `decidePrompt(mode: string, isPrivate: boolean, origin: string, sub: Submitted, known: Submitted[], never: string[]): PromptKind`（`known` 是该来源已存的账号密码）

取密码规则：1 个密码框取它；2 个相同取它（注册），不同取第二个（改密）；3 个且后两个相同取第二个（旧、新、确认）；其他返回 `null`。账号与密码的 UTF-8 JSON 超过 1024 字节返回 `null`。

- [ ] **Step 1: 写失败测试**

```js
const msg = (p, u = 'a') => JSON.stringify({ token: 't', username: u, passwords: p })
assert.equal(parseBridgeMessage(msg(['x']), 't').password, 'x')
assert.equal(parseBridgeMessage(msg(['old', 'new', 'new']), 't').password, 'new')
assert.equal(parseBridgeMessage(msg(['old', 'new']), 't').password, 'new')
for (const bad of [msg(['a', 'b', 'c']), msg(['']), msg(['x'.repeat(2000)]), '{', 'null']) assert.equal(parseBridgeMessage(bad, 't'), null)
assert.equal(parseBridgeMessage(msg(['x']), 'other'), null)
const o = 'https://e.com', s = { username: 'a', password: '2' }
assert.equal(decidePrompt('local', false, o, s, [], []), 'save')
assert.equal(decidePrompt('local', false, o, s, [{ username: 'a', password: '1' }], []), 'update')
assert.equal(decidePrompt('local', false, o, s, [s], []), 'none')
for (const args of [['system', false, o, []], ['local', true, o, []], ['local', false, '', []], ['local', false, o, [o]]])
  assert.equal(decidePrompt(args[0], args[1], args[2], s, [], args[3]), 'none')
```

- [ ] **Step 2–4: 失败 → 实现 → 通过**
- [ ] **Step 5: Commit** `feat: password submit parsing and prompt rules`

### Task 4: 注入脚本

**Files:**
- Create: `harmony/entry/src/main/ets/model/PasswordScripts.ets`
- Test: `harmony/tests/password-scripts.test.mjs`（`node:vm` + 最小假 DOM）

**Interfaces:**
- Produces:
  - `detectionScript(bridge: string, token: string): string`：监听 `submit`、密码框回车、提交按钮点击；`MutationObserver` 覆盖动态表单；调用 `window[bridge].submit(json)` 和 `.hasPassword()`；重复注入只生效一次
  - `fillScript(origin: string, username: string, password: string): string`：求值结果 `'filled' | 'origin_mismatch' | 'no_field'`

- [ ] **Step 1: 写失败测试**：来源不符时返回 `origin_mismatch` 且输入框不变；用户名和密码为 `"'\</script>🔑` 时原样写入并依次触发 `input`、`change`；没有密码框返回 `no_field`；提交事件产生的消息能被 `parseBridgeMessage` 解析
- [ ] **Step 2–4: 失败 → 实现（值一律用 `JSON.stringify` 嵌入；用原生 value setter 写入）→ 通过**
- [ ] **Step 5: Commit** `feat: password detection and fill scripts`

### Task 5: 加密存储

**Files:**
- Create: `harmony/entry/src/main/ets/model/PasswordVault.ets`

**Interfaces:**
- Consumes: `CredentialMeta`、`Submitted`
- Produces（均为 `Promise`，失败抛错，读取失败不得返回空列表）：
  - `listCredentials(): Promise<CredentialMeta[]>`
  - `readSecret(id: string): Promise<Submitted>`
  - `saveCredential(origin: string, sub: Submitted): Promise<void>`（同来源同账号则更新）
  - `removeCredential(id: string): Promise<void>`

别名为随机 ID；来源放 `DATA_LABEL_NORMAL_1`、账号放 `DATA_LABEL_NORMAL_2`；`REQUIRE_ATTR_ENCRYPTED=true`；不设 `AUTH_TYPE`、`IS_PERSISTENT`。

- [ ] **Step 1: 按 Task 1 结论实现** → **Step 2: 构建通过** → **Step 3: 真机增删改查、超过 40 条分页**
- [ ] **Step 4: Commit** `feat: encrypted password vault`

### Task 6: 设置项与系统保险箱开关

**Files:**
- Modify: `harmony/entry/src/main/ets/components/Browser.ets`（`settings()`、`save()`）
- Modify: `harmony/entry/src/main/ets/components/WebPane.ets:317`
- Test: `harmony/tests/password-settings.test.mjs`（按现有源码断言测试的写法）

**Interfaces:**
- Produces: `WebPane` 属性 `passwordMode: PasswordSaveMode`

- [ ] **Step 1: 失败测试**：`WebPane.ets` 含 `.enableAutoFill(this.passwordMode === 'system' && !this.tab.privateMode)`
- [ ] **Step 2: 设置页新增“密码与自动填充”分组和单选弹窗；切换时说明“已保存的密码不会迁移”**
- [ ] **Step 3: 升级用户首次启动提示一次（键 `password_mode_notice`）：说明默认改为本地保存，按钮“改用系统密码保险箱”/“知道了”**
- [ ] **Step 4: 测试通过，构建通过** → **Commit** `feat: password save location setting`

### Task 7: 捕获与保存提示

**Files:**
- Modify: `harmony/entry/src/main/ets/components/WebPane.ets`
- Create: `harmony/entry/src/main/ets/components/PasswordSaveBar.ets`
- Modify: `harmony/entry/src/main/ets/components/Browser.ets`

**Interfaces:**
- Consumes: Task 2–5
- Produces: `WebPane` 回调 `onPasswordSubmit(tabId, origin: string, sub: Submitted)`、`onPasswordField(tabId, present: boolean)`

来源锁定：`onPageEnd` 时生成随机令牌，记录“令牌 → `originOf(committedAddress)`”，消息只按令牌取来源。暂存 2 分钟超时；关标签页即清。按钮：保存或更新 / 暂不 / 此网站不再询问（名单键 `password_never`，只存来源）。账号输入框可编辑。

- [ ] **Step 1: 接桥和注入** → **Step 2: 提示条** → **Step 3: 构建，现有测试通过**
- [ ] **Step 4: 真机：保存、更新、改密、分步登录、单页应用、iframe、跳转后提示**
- [ ] **Step 5: Commit** `feat: prompt to save and update passwords`

### Task 8: 填充与管理页

**Files:**
- Create: `harmony/entry/src/main/ets/components/PasswordManager.ets`
- Create: `harmony/entry/src/main/ets/model/PasswordAuth.ets`
- Modify: `harmony/entry/src/main/ets/components/Browser.ets`、`WebPane.ets`
- Modify: `harmony/entry/src/main/module.json5`（加 `ohos.permission.ACCESS_BIOMETRIC` 及理由文案）

**Interfaces:**
- Produces: `verifyOwner(): Promise<boolean>`（人脸、指纹或锁屏密码，不可用时返回 `false`）

- [ ] **Step 1: “填充密码”入口**（仅检测到密码框时显示）：`verifyOwner` → 列出 `exact`，`related` 单独分组并二次确认 → `readSecret` → `runJavaScript(fillScript(...))`；期间 `navigationVersion` 变化则丢弃
- [ ] **Step 2: 管理页**：按网站分组；默认掩码；查看和编辑先 `verifyOwner`；删除需确认；说明卸载应用会清除
- [ ] **Step 3: 菜单里的“保存当前账号密码”手动入口**
- [ ] **Step 4: 构建，测试通过，真机走一遍**
- [ ] **Step 5: Commit** `feat: fill and manage saved passwords`

### Task 9: 隐私政策与用户协议

**Files:**
- Modify: `harmony/entry/src/main/resources/rawfile/privacy-policy.md`、`user-agreement.md`
- Modify: `docs/privacy-policy.md`、`docs/privacy-policy.html`、`docs/user-agreement.md`、`docs/user-agreement.html`
- Test: `harmony/tests/password-settings.test.mjs`

- [ ] **Step 1: 失败测试**：隐私政策不含“本应用没有单独的网站密码库”（`WEB_NATIVE_MESSAGING` 声明和对应条款保留不动）
- [ ] **Step 2: 改写第 1.3 节和权限表**：本机加密保存、不上传、身份验证权限用途、卸载即清除、可改用系统密码保险箱
- [ ] **Step 3: 测试和构建通过** → **Commit** `docs: privacy terms for local passwords`
