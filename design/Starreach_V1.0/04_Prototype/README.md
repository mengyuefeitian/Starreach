# 星域可交互设计原型
离线文件包，无网络依赖、无安装步骤。解压后用现代浏览器打开 index.html（建议通过本地 HTTP 静态服务器打开，以支持可靠 localStorage / Clipboard）。
```bash
cd 04_Prototype
python3 -m http.server 8080
# 浏览器打开 http://localhost:8080
```
窗口宽度 <840px 手机布局，≥840px 平板布局。设置→外观主题切换浅/深/跟随系统；原型本身不是浏览器内核实现，任何输入只更新本地示例网页，不向目标 URL 请求网络，不真实下载、请求权限、调用账号或广告拦截。搜索、排序、目录切换、表单、弹层、标签、模拟下载状态、主题存在真实本地交互。数据仅存当前浏览器 localStorage（无痕示例在内存）。关闭或重置浏览器本地存储可清除样例。无痕并非经过真实引擎的安全验收。
使用菜单中的“异常状态演示”查看网络/TLS；键盘 Ctrl/Cmd+L 聚焦搜索，Ctrl/Cmd+T 新建标签，Escape 关闭弹层。通过 ?screen=home&theme=light 等参数进入设计状态（screen：web、search、tabs、menu、bookmarks、folder、history、downloads、privacy、settings、reader、incognito、network、tls、permission、siteinfo、addsite、clear、empty、loading、split、extensions、sync）。
原型中的新闻、下载计数、网页正文仅为演示；官方 favicon、实际同步、扩展、翻译、系统相机等依赖真实实现。
