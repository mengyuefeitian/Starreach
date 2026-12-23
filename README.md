<div align="center">

<img src="docs/assets/home_brand.png" alt="星域 Starreach" width="120" />

# 星域 Starreach

**为 HarmonyOS 原生打造的轻盈、私密、高质感浏览器**

当前版本：`v1.5.27 (1000142)` · 平台：HarmonyOS (API 26) · 架构：ArkUI / ArkWeb

[产品主页（GitHub Pages）](docs/index.html) · [HarmonyOS 工程说明](harmony/README.md) · [隐私政策](docs/privacy-policy.md) · [用户协议](docs/user-agreement.md)

</div>

## 产品简介

**星域 Starreach** 是一款面向 HarmonyOS 生态的原生浏览器，围绕「沉浸感、隐私边界与顺手效率」构建。无论是日常浏览、多标签切换，还是无痕会话与深色阅读，都尽可能减少干扰，让内容成为主角。

## 核心特性

| 特性 | 说明 |
| --- | --- |
| **原生液态玻璃悬浮导航** | 基于鸿蒙原生 `ImmersiveMaterial`（`ULTRA_THIN`）光感材质与交互光效，底部悬浮三键（首页 / 标签页 / 我的）随背景通透折射，点击反馈自然流畅。 |
| **独立无痕浏览空间** | 专属深色星海无痕首页，网站会话与普通浏览隔离，支持本地标签预览、防追踪提示与清晰的隐私边界说明。 |
| **自适应网页深色模式** | 跟随系统深色外观自动适配网页深色阅读体验，并可在设置中按需开关。 |
| **多端断点适配** | 针对手机与平板提供 `840vp` 响应式布局断点，保持单手操作与大屏浏览的一致性。 |
| **默认浏览器引导** | 清晰展示当前默认浏览器状态，并提供一键跳转至系统「设置 > 应用和元服务 > 浏览器 > 默认浏览器」路径的操作指引。 |
| **华为账号与个人中心** | 集成 Huawei Account Kit 登录能力，统一管理个人偏好、外观设置、广告拦截规则与关于信息。 |
| **启动体验融合** | 采用透明背景品牌图标与浅深双色主题底色（浅色 `#E6EAFA` / 深色 `#111A32`）自然融合，告别生硬黑屏方块。 |

## 技术栈

- **开发语言**：ArkTS
- **UI 框架**：ArkUI + HDS 原生光感材质（`uiMaterial.ImmersiveMaterial`）
- **渲染内核**：ArkWeb
- **账号服务**：Huawei Account Kit
- **测试体系**：Node.js 原生测试框架（`harmony/tests/*.test.mjs`）

## 目录结构

```text
Starreach/
├── harmony/                    # HarmonyOS 主工程（ArkTS / ArkUI / ArkWeb）
│   ├── AppScope/app.json5      # 应用包名与版本信息（com.starreach.app）
│   ├── entry/                  # 主模块（页面、组件、材质与资源）
│   └── tests/                  # 单元与交互契约测试
├── docs/                       # GitHub Pages 产品展示页与协议文档
│   ├── index.html              # 产品介绍官网
│   ├── assets/                 # 品牌图标与视觉资源
│   ├── privacy-policy.md       # 隐私政策
│   └── user-agreement.md       # 用户协议
└── design/                     # 视觉与交互设计资料
```

## 快速开始

### 环境要求

- DevEco Studio（支持 HarmonyOS API 26）
- HarmonyOS 手机 / 平板真机或模拟器
- Node.js（用于运行本地测试脚本）

### 构建与运行

1. 使用 DevEco Studio 打开 `harmony/` 目录。
2. 等待依赖同步完成，配置调试签名（Signing Configs）。
3. 选择目标设备并运行 `entry` 模块即可安装体验。

### 运行单元测试

```bash
node --test harmony/tests/*.test.mjs
```

## 版本记录

### v1.5.27 (1000142)

- 清除按钮在只剩本机密码摘要时也可用；相同密码重复保存后被丢弃仍会重新提示；填充列表标明“待收录”。

### v1.5.24 (1000141)

- 保存位置新增“星枢令”：在星枢令开启共享后，星域可经身份验证填充星枢令中的网站密码，登录时可保存到星枢令，由星枢令确认收录。
- 新增“清除来自星枢令的共享数据”，并可撤销尚未收录的密码；隐私政策和用户协议同步说明。

### v1.5.14 (1000140)

- 在本机加密保存网站密码：登录时提示保存或更新，验证身份后一键填充，可在“设置 → 密码与自动填充”管理。
- 新增保存位置选项：默认“仅本地保存”，也可改用系统密码保险箱（两者之间不自动迁移）。
- 手动添加密码时自动带出当前网页的网址；连续点按保存或改成同名账号不会产生重复记录。

### v1.4.9 (1000130)

- 优化 HTTP 错误遮罩策略：识别 Cloudflare 质询/验证响应（`cf-mitigated: challenge`，或 `403`/`503` HTML 响应含 `server: cloudflare` / `cf-ray`），避免在网站验证与加速跳转期间闪烁原生「网站返回错误 403」提示。

### v1.4.8 (1000129)

- 移除 `WebPane` 中跨回调的 `blockedResources` 去重集合，改为对每次 `onAdsBlocked` 上报批次累加计数（仅在单次上报批次内去重），确保页内点击新触发拦截、页面刷新、重新从标签页加载或重启浏览器重新加载时都会持续累计。

### v1.4.7 (1000128)

- 升级内容拦截统计：将弹窗拦截、恶意网站拦截、自定义拦截列表全部纳入统一统计，放宽 `reportAdsBlocked` 的 URL 匹配避免漏记。
- 无痕模式的拦截次数计入全局累计总数（不落盘无痕网站域名），并在 `starreach-ad_block_stats.json` 中持久化保存，仅卸载重装会清零，数据结构已预留账号云同步字段。

### v1.4.6 (1000127)

- 修复从新标签页首页（地址栏、快捷网站等）打开网页后无法点击返回按钮回到首页的问题：记录 `openedFromHome` 状态，在后退栈到达起点时重置当前标签页并返回首页。

### v1.4.5 (1000126)

- 修复冷启动后主线程 `uvLoopTask` 阻塞 6.6 秒导致「我的」「标签页」短时点不动的问题：将威胁情报库文件扫描与计数移至 `taskpool` 后台线程，并在 `AdRuleLibrary.apply()` 前置签名检查跳过重复读取。

### v1.4.4 (1000125)

- 升级首页底部悬浮菜单为鸿蒙原生液态玻璃光感材质（`ULTRA_THIN` + `interactive` + `lightEffect`），修复点击光感反馈。
- 优化默认浏览器设置页引导与系统设置跳转路径（`设置 > 应用和元服务 > 浏览器 > 默认浏览器`）。
- 优化无痕浏览首页、设置页、个人中心、搜索浮层与关于页视觉一致性。
- 修复启动页图标背景融入问题，浅深双色主题自然衔接。
- 新增产品介绍 `README.md` 与 GitHub Pages 展示站点（`docs/index.html`）。

## 文档与合规

- [隐私政策](docs/privacy-policy.md)
- [用户协议](docs/user-agreement.md)
- [HarmonyOS 模块说明](harmony/README.md)
