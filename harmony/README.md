# 星域 Starreach

星域是面向 HarmonyOS 手机和平板的原生浏览器工程。设计基线位于 [Starreach V1.0](../design/Starreach_V1.0/README.md)。工程使用 ArkTS、ArkUI、ArkWeb 和华为 Account Kit，手机和宽屏布局以 840vp 为切换点。

## 构建

首次检出时，分别从 `build-profile.template.json5` 和 `entry/build-profile.template.json5` 复制生成本机的 `build-profile.json5` 和 `entry/build-profile.json5`（两者都不入库）。随后用 DevEco Studio 打开本目录，选择 `entry` 模块和 `default` 产品。当前工程使用 HarmonyOS API 26。可在 DevEco Studio 中构建 HAP，或在已配置 DevEco SDK 和 Java 环境的终端执行以下命令。

```sh
hvigorw --mode module -p module=entry@default -p product=default assembleHap --no-daemon
node --test tests/browser.test.mjs
```

HAP 位于 `entry/build/default/outputs/default/`。未配置签名时，构建产物可用于支持未签名 HAP 的模拟器。

## 华为账号

1. 在 HarmonyOS 开发者中心创建或选用 HarmonyOS 应用。包名须与 `AppScope/app.json5` 中的 `bundleName` 一致。当前包名为 `com.starreach.app`，开发者中心 App ID 为 `6917624760071707641`。
2. 将该应用的 OAuth 2.0 Client ID 填入 `entry/src/main/module.json5` 的 `client_id` 元数据。按目标系统版本与华为文档配置调试／发布签名以及适用的证书指纹要求。
3. 在支持华为账号服务的设备安装签名包。启动时勾选登录与本地数据说明，然后使用设备上的华为账号授权。

浏览入口只在本次 Account Kit 授权成功后开放。退出登录或进程重启后需重新授权。当前会话仅用于控制设备端浏览入口，浏览资料属于此应用在设备上的本地存储。

[华为账号登录接入](https://developer.huawei.com/consumer/cn/doc/HarmonyOS-guides/account-unionid-login-api/) · [配置及错误排查](https://developer.huawei.com/consumer/cn/doc/harmonyos-faqs/account-kit-faq-0001/)

## 当前范围

- 已接入手机和平板模拟器可运行的原生登录页、浏览器首页、地址搜索、普通和无痕标签、书签目录、历史、主题和站点错误界面。首页推荐链接指向华为开发者文档。
- 下载、扩展、多设备同步目前显示能力状态。书签移动、快捷网站编辑、站点授权及独立数据项清理、双网页分屏和真机适配仍待实现或验证。完整验收以设计包的 PRD 和验收矩阵为准。
- 已配置 OAuth Client ID，并使用与已注册应用关联的自动调试签名构建 HAP。API 26 手机与平板模拟器以及连接的华为手机均通过真实华为账号授权进入首页。截图见 [验证记录](../docs/verification/README.md)。
