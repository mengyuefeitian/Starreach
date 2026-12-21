# 产品交互流程与状态机
> 本文为正式端目标规范，原型覆盖其中主要可见操作；未接入真实引擎的状态为演示。

## 一、启动、恢复与窗口适配
```mermaid
flowchart TD
 A[启动] --> B{首次启动?}
 B -->|是| C[展示协议/隐私说明]
 C --> D{同意必要条款?}
 D -->|是| E[读取本地设置]
 D -->|拒绝| F[退出或仅允许合法最小功能]
 B -->|否| E
 E --> G{恢复普通标签?}
 G -->|是| H[恢复标签元数据, 活动标签加载]
 G -->|否| I[新标签首页]
 H --> J[测量可用窗口]
 I --> J
 J --> K{宽度 >= 840vp?}
 K -->|是| L[顶部标签/地址栏 + 侧栏]
 K -->|否| M[紧凑手机布局]
 L <-->|窗口改变 保留TabID| M
```
恢复仅普通会话；不得复活无痕。关闭弹层优先于系统返回；分屏宽度不足则回单页。

## 二、搜索与导航
```mermaid
flowchart TD
 A[点击地址栏或首页搜索] --> B[编辑并显示本地建议]
 B --> C{前往}
 C --> D{输入有效?}
 D -->|否| E[提示并停留]
 D -->|是| F{网址还是关键词}
 F -->|网址| G[规范化 HTTP(S)]
 F -->|关键词| H[按搜索引擎编码]
 G --> I[引擎加载]
 H --> I
 I --> J{结果}
 J -->|Commit/Finish| K[更新地址及标题]
 K --> L{普通模式?}
 L -->|是| M[写历史]
 L -->|否| N[不落盘]
 J -->|失败| O[错误页 重试或返回]
 J -->|停止| P[保留可用内容]
 O --> I
```
地址栏焦点时显示完整 URL，网站安全标记取引擎真实状态。非法 scheme、认证信息 URI 拒绝；TLS 失败不提供不安全继续路径。网络失败重新加载同项，不新增重复历史。

```mermaid
stateDiagram-v2
 [*] --> NewTab
 NewTab --> Loading: Navigate
 Ready --> Loading: Navigate/Reload
 Error --> Loading: Retry
 Loading --> Ready: Commit + Finish
 Loading --> Error: Network/TLS/Renderer
 Loading --> Ready: Stop with content
 Loading --> NewTab: Stop without content
 Ready --> Suspended: Memory pressure
 Suspended --> Loading: Activate
 Ready --> Closed: Close
 Error --> Closed: Close
 NewTab --> Closed: Close
 Closed --> [*]
```

## 三、标签与无痕
```mermaid
flowchart TD
 A[标签管理] --> B{普通或无痕}
 B -->|普通| C[读取普通标签集合]
 B -->|无痕| D[读取内存私有集合]
 C --> E[搜索/新建/切换/关闭]
 D --> E
 E --> F{关闭最后一个标签}
 F -->|普通| G[创建普通新标签]
 F -->|无痕| H[销毁Context及临时数据]
 F -->|否| I[选择相邻标签]
 H --> J[回普通浏览]
 G --> K[刷新标签计数]
 I --> K
 J --> K
```
普通/无痕两个集合，不共享 cookie、缓存、会话预览；无痕不读取普通历史作为建议；主动保存书签须明确操作，下载文件可保留需提示。正式端最近关闭和分组仅普通。

## 四、书签目录与搜索排序
```mermaid
flowchart TD
 A[书签根目录] --> B[进入文件夹]
 B --> C[查询当前目录]
 A --> C
 C --> D[输入搜索/选择排序]
 D --> E[列表刷新]
 E --> F{操作}
 F -->|打开网页| G[导航]
 F -->|新建| H[校验名称和父目录]
 F -->|移动| I[选择目标且校验循环]
 F -->|删除| J[展示删除数量/二次确认]
 H --> K[事务保存]
 I --> K
 J --> K
 K --> C
 B -->|返回| A
```
正式端树深无限（防深度攻击设合理上限）；原型当前目录查找、空目录创建、已有书签移动；文件夹移动不允许，避免循环。清除搜索返回当前目录。未匹配为空态，不误删除实际内容。

## 五、下载任务状态机
```mermaid
stateDiagram-v2
 [*] --> Queued
 Queued --> Downloading: Start
 Downloading --> Paused: Pause supported
 Paused --> Downloading: Resume
 Downloading --> Completed: Bytes verified
 Downloading --> Failed: Network/space
 Failed --> Downloading: Retry
 Downloading --> Canceled: Cancel
 Paused --> Canceled: Cancel
 Completed --> Opened: User open
 Opened --> Completed: Return
 Completed --> Removed: Delete record
 Failed --> Removed: Delete record
 Canceled --> Removed: Delete record
```
下载暂停不可用时明确；失败重试不覆盖已有文件。删除文件必须另行确认，记录删除不等于文件删除。未知大小进度不显示虚构百分比。

## 六、权限及清理
```mermaid
flowchart TD
 A[网站请求权限] --> B{活动标签且安全来源?}
 B -->|否| C[拒绝并反馈]
 B -->|是| D{已有授权策略?}
 D -->|有| E[按来源策略执行]
 D -->|无| F[显示真实来源和权限请求]
 F -->|拒绝| C
 F -->|仅本次| G[请求系统授权]
 G -->|通过| H[仅会话内授权]
 G -->|拒绝| C
```
清理数据：设置→隐私→选择范围/时间→确认→逐类清理→成功或部分失败→返回界面更新计数。Cookie、缓存、站点权限、历史、下载记录分别清理。取消不改变数据。
## 七、异常矩阵
|异常|UI状态|恢复|禁止|
|---|---|---|---|
|无网络/DNS失败|无法打开网页 + 重试|恢复网络后重新加载|假显示网页成功|
|TLS验证失败|连接不安全 + 返回|证书修复后重试|静默跳过证书|
|渲染进程退出|网页暂不可用|重新创建实例恢复|丢失普通标签|
|文件空间不足|下载失败、空间提示|释放空间/重试|覆盖现有文件|
|权限拒绝|权限已拒绝|用户手动在设置调整|反复弹窗|
|空搜索/无数据|图标+说明+恢复动作|清空筛选/新建|随机生成数据|
|引擎不支持|明确功能不可用|隐藏入口或提示|伪造成功|
|同步失败|保留本地数据|用户重试/解除设备|覆盖离线未同步记录|
|动态字体/横竖屏|布局适配|保持状态|创建新浏览会话|
## 八、操作路径 UI IDs
HOME→SEARCH→WEB→TABS；HOME→MENU→BOOKMARKS→FOLDER；HOME→MENU→DOWNLOADS→任务操作；MENU→PRIVACY→CLEAR/PERMISSION；MENU→SETTINGS→THEME；WEB→MENU→READER / SITEINFO / ERROR；TABS→INCOGNITO；PAD→SPLIT。退出弹层使用取消/关闭/Escape；确认危险操作后更新状态。
