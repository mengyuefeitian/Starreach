# CLAUDE.md

请遵循根目录 [AGENTS.md](./AGENTS.md) 中的全部项目规则，尤其是 **版本号与自动提交规范**：

- **`versionCode` 计算规则（累加制，严禁降级）**：`新 versionCode = 当前 versionCode + (提交后 git rev-list --count HEAD)`。提交前设为 `当前 versionCode + 当前 commit 数 + 1`（例如 `1000110 + 6 = 1000116`，下次 `+ 7 = 1000123`）。
- **`versionName` 递增规则**：
  - **仅修复 Bug（N 个）**：`PATCH = PATCH + N`。
  - **仅新增需求**：`MINOR = MINOR + 1`，`PATCH = 1`。
  - **当前对话既有需求又有 Bug 修复（N 个 Bug）**：先 `MINOR = MINOR + 1`，再将 `PATCH = 1 + N`。
- **自动提交**：无论是修改 Bug 还是增加需求，只要代码修改完成并通过验证，自动执行 `git commit`。
- 同步更新 `harmony/AppScope/app.json5`、`harmony/entry/src/main/ets/components/Browser.ets`、`README.md`、`docs/index.html`。
- 改动后运行 `/opt/homebrew/bin/node --test harmony/tests/*.test.mjs` 进行验证。
