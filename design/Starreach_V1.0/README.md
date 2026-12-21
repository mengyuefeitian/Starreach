# 星域 Starreach · V1.0 设计交付包
基于用户确认的三张原始概念图，面向 HarmonyOS 手机与平板、Chromium目标架构。

## 先看这里
1. **03_HiFi/index.html**：离线浏览88张高保真设计稿，按设备/主题筛选，点开原图。
2. **04_Prototype/index.html**：可交互手机/平板原型（推荐本地静态服务器；详见 README）。
3. **01_PRD/PRD.md**：完整功能需求与业务逻辑；**Interface_Mapping.md**：抽象接口、候选实现和技术验证门禁。
4. **02_DesignSystem/VISUAL_SYSTEM.md / tokens.json**：视觉系统、独立图标、标志与壁纸素材。
5. **05_Flows/INTERACTION.md**：Mermaid交互流程、状态机、异常处理。
6. **AGENTS.md / CLAUDE.md**：将两文件放进真实项目根目录，要求 AI 严格执行设计和验收；06_AI_Constraints保持同版。
7. **07_Validation/**：验收矩阵、质检、状态级测试脚本和可再生的高保真渲染脚本。

## 目录
|目录|内容|
|---|---|
|00_Baseline|三张原始确认概念PNG、统一决策（无重绘冒充）|
|01_PRD|PRD、业务边界、接口映射|
|02_DesignSystem|Markdown+JSON视觉规范、SVG图标、Logo和无字壁纸|
|03_HiFi|手机24状态×2、平板20状态×2，PNG共88张，4套总览和清单；无痕始终深色|
|04_Prototype|HTML/CSS/JS、离线素材、使用说明|
|05_Flows|Mermaid+Markdown状态机和操作路径|
|06_AI_Constraints|AGENTS.md、CLAUDE.md|
|07_Validation|验收条件、现有结果、待验证事项|
## 产品设计基线
浅色默认、深色、跟随系统。双屏参考主视觉：环形星球+蓝紫星空雪山；手机首页五项导航、网页六项操作；平板桌面式横向标签/地址栏和左侧栏。手机360×800vp（原图1080×2400px），平板1280×800vp（原图2560×1600px）；840vp宽屏断点。原始图轻微冲突及选择见 DESIGN_DECISIONS.md。
## 使用边界
这是设计包，不是 HarmonyOS 已编译应用。HTML 原型模拟网页本地状态，实际Chromium/ArkWeb集成、同步、扩展、下载、拦截与系统权限待开发。由于工作环境浏览器访问本地原型受限，仅完成状态级测试与独立PNG检查，尚未运行真实浏览器UI或真机验收；图稿不是浏览器截图。正式开发严禁把模拟功能和统计数字作为已完成能力。
