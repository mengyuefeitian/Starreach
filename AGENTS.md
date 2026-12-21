# Starreach 项目 Agent 规则

## 版本号与自动提交规范

项目采用三段式语义版本号 `MAJOR.MINOR.PATCH`，并同步维护 HarmonyOS `versionCode`：

- **`versionCode` 计算规则（按新增 commit 数累加，严禁降级）**：
  - **每新增 1 次 commit，`versionCode` 加 `1`**（即累加的是「本轮新增的 commit 数 `K`」，而不是历史 commit 总数）。
  - 公式：`新 versionCode = 当前 versionCode + K`
    - 本轮只做 1 次 commit（汇总提交）：`versionCode = 当前 versionCode + 1`（例如 `1000123 + 1 = 1000124`）。
    - 本轮拆分为 `K` 个任务各自 commit：累计加 `K`（或每提交一次各加 `1`）。
- **`versionName` 递增规则**：每次完成代码改动后，按当前对话的实际改动类型自动递增：
  1. **仅修复 Bug**：第三位 `PATCH` 按当前对话修复的 Bug 数量 `N` 递增，即 `PATCH = PATCH + N`（第一、二位不变）。
  2. **仅新增需求**：每增加一项需求，第二位 `MINOR` 加 `1`，并将第三位 `PATCH` 重置为 `1`。
  3. **既有需求又有 Bug 修复**：先将第二位 `MINOR` 加 `1`，再将第三位 `PATCH` 设为 `1 + N`（`N` 为当前对话中修复的 Bug 数量）。
- **自动提交 Commit**：无论是修复 Bug 还是增加需求，只要代码修改完成并通过验证，必须**自动执行 `git commit`**（无需等待用户再次要求）。
- 仅修改文档、规则说明或纯咨询问答时，不递增版本号，也不执行提交。

## 版本号同步位置

每次更新版本号时，必须同步修改以下文件：

- `harmony/AppScope/app.json5`（`versionCode` 与 `versionName`）
- `harmony/entry/src/main/ets/components/Browser.ets`（设置、我的、更多菜单、关于星域中的版本显示）
- `README.md`
- `docs/index.html`

## 工程校验

- 修改 ArkTS / 模型逻辑后，运行单元测试：`/opt/homebrew/bin/node --test harmony/tests/*.test.mjs`
- ArkTS 代码需遵守严格语法规范（例如避免 `FontWeight.SemiBold`、避免 `Function.bind`、避免无类型对象字面量）。
