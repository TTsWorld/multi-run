# 发布准备清单（免费开源）

2026-12-25。首次发布之前要做的事，分三类：只有维护者能做、agent 可以做、仓库已经有。

## 首次发布之前

**只有维护者能做**

- [ ] 决定正式版签名还是不签名（见 `brief.md`；预览版不签名，见 `decisions.md`）
- [ ] 要签名的话，准备 Developer ID Application 证书和公证凭据，私钥不进仓库
- [ ] 正式版之前（预览版不带更新公钥）：运行 `scripts/update-key.sh` 生成更新私钥，存在仓库外并离线备份。丢了，老用户就收不到自动更新
- [x] 用真实账号登录 Claude 和 Codex（2026-12-28 由维护者验证）
- [ ] 验证登录回调进对的窗口，重启后仍然是登录状态，"自动化"权限弹窗正常
- [ ] 定账号图标的做法（预览版沿用现在的图标）
- [ ] 请 3 到 5 个有两个账号的人试装，看他们能不能不问人就装好

**agent 可以做**

- [x] 界面、弹窗、命令行和 `Resources/Info.plist` 的权限说明有简体中文和英文，默认跟随系统
- [x] "关于"页加非官方声明
- [ ] 按决定换账号图标（预览版不换）
- [x] 预览版：用 `scripts/release.sh <版本> --local --no-update-key` 出通用版 zip 和 dmg，没有更新签名；README 写了"仍要打开"的步骤
- [ ] 正式版：用 `scripts/release.sh` 出通用版 dmg、zip 和更新签名
- [ ] 在干净的 Mac 上验证下载和打开：Apple 芯片和 Intel、macOS 14 和最新版
- [ ] 正式版之前：用两个测试 Release 走一遍真实的自动更新
- [ ] 发布流程：先用本机脚本加一份检查清单（版本号、签名、公证、公钥、下载链接）。以后要用 GitHub Actions 再加，那样证书得放进 GitHub 的加密变量，先由维护者同意
- [x] 写更新日志（`CHANGELOG.md`）
- [ ] 可选：贡献指南（先开 issue 再提 PR、怎样跑测试）、安全说明、issue 模板（macOS 版本、应用版本、Claude 或 Codex 版本，提醒删掉账号信息）

**仓库已经有**

- 多开核心：`Sources/MultiRunCore/LaunchPlan.swift`；桌面窗口：`Sources/MultiRunApp/Window/`；命令行：`Sources/multirun/`
- 登录回调转交：`Sources/MultiRunCore/LinkRelay.swift`
- 自动更新，失败会回滚：`Sources/MultiRunCore/Update/`，缺正式公钥
- 打包：`scripts/build-app.sh`；签名、公证、dmg：`scripts/release.sh`，没真正跑过公证
- 自己画的应用图标：`Resources/AppIcon.icon`
- 测试：`Tests/`、`scripts/test.sh`、`scripts/e2e.sh`、`scripts/accept.sh`
