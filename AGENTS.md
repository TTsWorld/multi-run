# MultiRun

MultiRun 是用于管理 Claude 和 Codex 独立分身的 macOS 应用。

- 改功能时同时更新对应的验收项（单元测试、`Tests/FakeClient/e2e.py` 或 `Tests/Acceptance/`）。
- 说“做完”之前运行 `scripts/accept.sh`，发版前运行 `scripts/accept.sh --ui --real`。
- `--ui` 和 `--real` 会弹窗、启动真实客户端，运行之前要征得正在使用这台电脑的人同意。
- 测试不登录任何账号，密钥不进仓库。
- 如实报告没有通过和没有运行的验收项，界面用词以 WordingTests 为准。
