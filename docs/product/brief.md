# multi-run 产品简报（免费开源版）

2026-12-25。multi-run 免费、开源，许可证是 Apache-2.0。这里写它给谁用、解决什么、第一版要做到什么；已定和待定的事记在 `decisions.md`。

## 给谁

在一台 Mac 上同时有工作和个人账号（或多个客户账号）、整天开着 Claude 或 Codex 桌面版的开发者。不面向"买很多订阅轮着用"的人。

## 解决什么

Claude 桌面版在不同邮箱的账号之间切换要先退出登录。Codex 这边，OpenAI 帮助页只写了网页和手机端能切换账号（有一条用户评论说桌面版也能，没核实）。multi-run 给每个账号一份官方 App 的副本和独立的数据目录，几个账号可以同时开着。

需求证据：Claude 桌面版多账号的[需求帖](https://github.com/anthropics/claude-code/issues/18435)有 1,265 个赞、287 条评论；Codex 的[同类帖](https://github.com/openai/codex/issues/4432)有 136 个赞。

## 主打哪句话

README 用维护者自己写的一句开头：**Run several profiles of the same app, each with its own account.**（同一个应用，开多个分身，各登各的账号。）

备选，目前没有使用：Work and personal AI accounts, side by side.（工作和个人的 AI 账号，同时开着。）两句里都不出现别家的商标。

非官方声明放在应用的"关于"页，README 不写：*Unofficial: not affiliated with or endorsed by Anthropic or OpenAI.*（非官方，与 Anthropic、OpenAI 无关，也没有得到它们的认可。）

## 第一版范围

**首次发布之前**

| 必须成立 | 现状 |
| --- | --- |
| 英文界面和英文 README | 都有了，界面有简体中文和英文 |
| 用真实账号登录 | 2026-12-28 由维护者验证，Claude 和 Codex 都能登录 |
| 更新签名的公钥，走通一次真实更新（正式版之前；预览版不带公钥） | **没有公钥**，只在本机走通 |
| 图标 | 应用图标是自己画的；账号图标用的是加了圆点的官方图标，待定，预览版沿用 |
| 决定签名还是不签名 | 预览版（1.0.0）不签名、不公证；正式版待定。构建脚本默认用临时签名、只构建本机架构，加 `--universal` 出通用版 |

**签名和不签名的后果：**

| | 签名并公证 | 不签名，附安装说明 |
| --- | --- | --- |
| 用户首次打开 | 确认一次就能打开 | 会被拦下，要去"系统设置 → 隐私与安全性"点[仍要打开](https://support.apple.com/en-us/102445) |
| Homebrew 官方 cask | 可以，但要先够星数 | **不收** |
| 自己的 tap | 正常 | 能装，但预计首次打开仍会被拦（没测） |
| 升级后 | 权限保留 | "自动化"权限预计要重新授权（没测） |
| 代价 | 每年 $99 和一次审核 | 不花钱，但安装问题会更多 |
