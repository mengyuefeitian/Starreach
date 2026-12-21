# 端侧接口映射与技术门禁
此表是业务接口契约（应用自定义抽象，并非鸿蒙 SDK 函数声明）。目标内核 Chromium；如果使用 ArkWeb 需验证公开 API/版本，不能将单个 Web 控件等同于完整 Chromium 浏览器，更不能承诺 Chrome 插件生态；如果移植自有 Chromium，先评审构建、ABI、GPU、沙箱、许可证及发布限制。不得混淆两个方案。

|业务调用（伪签名）|返回/事件|候选实现/验证|
|---|---|---|
|Engine.createContext(profile,private), destroyContext|ContextRef/error|独立数据目录或引擎无痕机制；关闭后检查残留；POC硬门禁|
|TabService.create(context,uri), close(tab), activate(tab)|TabModel / tabChanged|应用统一 store + 引擎实例/窗口池|
|Engine.navigate(tab,url), back(), forward(), reload(), stop()|onNavigationStart, Commit, Finish, Error, Progress|ArkWeb Web + WebviewController 候选；核对 SDK 版本和生命周期|
|Engine.getSecurityInfo(tab)|origin, scheme, certStatus, mixedContent|读取引擎可验证信号；未知显示未知，不承诺安全|
|Engine.onPermission(origin, kind, requestId), respond()|permissionRequested, denied/allowed|Web 事件 + 鸿蒙权限管理；必须确认来源和系统授权|
|SearchService.suggest(query,context), resolve(query,engine)|suggestion[], URL or error|本地历史/书签；远程建议独立开关；仅HTTP(S)|
|BookmarkRepo CRUD, list(parentId,query,sort)|Bookmark[], version/error|本地结构化数据库/事务；层级环检查；批量导入去重|
|HistoryRepo.recordCommitted, list, delete(range)|History[]|本地数据库；无痕不调用|
|DownloadService.start(event), pause, resume, cancel, deleteRecord, open|progress/status/error, fileUri|候选 ArkWeb Web.onDownloadStart / WebviewController.setDownloadDelegate；下载委托或系统下载，需验证版本/API；写入授权路径|
|PermissionRepo.listByOrigin, revoke|policyChanged|应用来源规则结合系统权限；不越权|
|PrivacyService.clear(scope,range,profile)|result by category|引擎 cookie/cache/storage API + 应用 Repo；区分文件和记录；原子或部分失败明确报告|
|ReaderService.extract(tab), find(query), stopFind|article or unsupported / matches|引擎可访问性/内容提取；不得向远程发送正文默认；失败恢复|
|SystemBridge.share(url), pickFile(), scan(), voice()|result/cancel/error|HarmonyOS系统分享、媒体/文件选择、相机/语音；按目标 SDK 验证|
|SettingsRepo.get/update / subscribeAppearance|Settings|系统主题监听 + 本地偏好；深浅/字体可更新|
|SyncService.signIn, chooseScopes, sync, revokeDevice|state/error/conflict|华为账号/独立云端候选；P2，未验证不显示连接|
|ExtensionService.capabilities(), requestInstall|supported/unsupported|P2，先完成扩展 API 与权限模型、安全审计|
|WindowCoordinator.resize(width,height), openSideBySide(tabA,tabB)|layout state|同一浏览上下文，双引擎实例需性能和隔离验证|

状态错误统一：INVALID_URL, OFFLINE, DNS, TLS_INVALID, HTTP_ERROR, RENDERER_EXIT, PERMISSION_DENIED, NO_SPACE, UNSUPPORTED, CANCELED, INTERNAL。UI 分别提示用户可恢复动作；不把 CANCELED 当故障。

## 已核对的公开文档（核对日期 2026-12-17）
- [HarmonyOS ArkWeb Web 事件](https://developer.huawei.com/consumer/en/doc/harmonyos-references/arkts-basic-components-web-events/)：包含 Web 下载开始事件。实际可用 SDK 版本和权限必须在 DevEco Studio POC 核对。
- [HarmonyOS WebviewController](https://developer.huawei.com/consumer/en/doc/harmonyos-references/arkts-apis-webview-webviewcontroller/)：包含下载委托设置；此处未验证所有其他候选接口。
- 接口契约为产品架构抽象，不可复制为 ArkTS 编译代码。先实例验证再确定实现。
