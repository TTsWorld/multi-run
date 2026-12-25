# Multi-run

[English](README.md) | 简体中文

同一个应用，开多个分身，各登各的账号。目前支持 Claude Desktop 和 Codex。

这是一个 macOS 应用。主界面是桌面窗口，菜单栏里另有一个小面板当快捷入口。每个分身有独立的登录、会话、设置和带颜色的 App 副本。

需要 macOS 14 或更新版本，以及对应的官方客户端。

非官方，与 Anthropic、OpenAI 无关，也没有得到它们的认可。

## 现状

还没有正式版，需要自行构建。仓库里没有更新公钥，用它构建的应用不会检查更新。还没有用真实账号测试过登录。

## 适合谁

在一台 Mac 上同时用工作账号和个人账号的人。

每个账号都要遵守所属服务的条款。OpenAI 还限制一台设备上能用几个付费个人账号，[帮助文章](https://help.openai.com/en/articles/20001559-understanding-card-and-device-limits-in-chatgpt)没有写明数量。

## 安装和使用

需要 Xcode，位置是 `/Applications/Xcode.app`。项目用 Xcode 27.3 构建过。

```sh
git clone https://github.com/TTsWorld/multi-run.git
cd multi-run
scripts/test.sh -j 3
scripts/build-app.sh
```

产物在 `build/MultiRun.app`，将它拖到“应用程序”，再打开。它用临时签名，只为本机的处理器构建。打包需要 Xcode 自带的 `actool` 编译图标。

打开应用就是桌面窗口。在侧栏选 Claude 或 Codex，点工具栏的 ＋ 新建分身，再点“打开”，在新窗口里登录。默认的那一项就是官方 App，用你原有的账号。

每一行的 ⋯ 菜单（或右键）只放动作：打开、退出、登录、在终端打开、复制和删除。分身自己的选项都在“分身设置…”里：名称和颜色、分组、随 Multi-run 打开、启动器 App 和程序坞图标、数据目录、终端别名。同一分组里的行可以拖动换位置。

删除分身时会问数据怎么办：移到废纸篓，或者只从列表移除、保留数据。

分组让同一客户端的几个分身共用一套指令、技能等设置，改一处都生效，桌面端的登录仍然各自分开；把鼠标移到分组名旁的 ⓘ 上可以看具体共用哪些。只有点“从其他工具导入…”时才扫描，之前从列表移除的分身也在这里找回。全部设置、检查更新和关于都在窗口里。

菜单栏图标点开是一个只列分身的小面板，点一行就打开或切换过去，右键菜单和窗口里的相同。关掉窗口后应用继续运行，点程序坞图标可以回来。

要从聚焦搜索或程序坞打开分身，给它生成启动器 App：设置里的“每个分身一个启动器 App”给全部生成，只要某一个就在它的分身设置里单独打开。

界面有简体中文和英文，默认跟随系统，也可以在 设置 → 通用 → 语言 里指定，重新打开 Multi-run 后生效，分身不会退出。命令行用同一种语言。

## 对官方应用做了什么

- 不改动已安装的官方 App。除默认的以外，每个分身都从 Multi-run 在本机做的副本打开。
- 副本有自己的名称（例如“Claude 工作”）和访达自定义图标：官方图标加颜色圆和首字。Multi-run 不改副本 `Contents` 目录里的任何内容，`Info.plist` 和代码签名都在里面。
- 做不出副本时，改为直接打开已安装的官方 App，仍然用分身自己的数据目录。
- 已安装的官方 App 比副本新时，下次打开这个分身会换成新的副本。
- Multi-run 运行时，只要有 Claude 分身，就会接手 `claude://` 链接，让登录回到对的窗口，正常退出时归还；崩溃或被强制退出时，要等再次打开 Multi-run 之后才会归还。可以在 设置 → 分身 → 在各自窗口里登录 里关掉。

## 命令行

命令随 App 提供，应用不会修改 shell 配置。若 `/usr/local/bin` 在 PATH 中且可写，用一行建立链接：

```sh
ln -s /Applications/MultiRun.app/Contents/Helpers/multirun /usr/local/bin/multirun
```

还有别的命令行工具也叫 `multirun`，和本项目无关。已经装了的话会重名，请给链接换个名字。

常用命令：

```sh
multirun add codex 工作
multirun open codex/工作
multirun list
multirun list --json
multirun code codex/工作 exec --json '检查当前项目'
multirun update --check
```

`multirun help`（或 `--help`）列出全部命令。颜色可以写中文名或英文名。分身依次按全名、名称、序号、名称前缀、ID 前缀匹配，不区分大小写；同一级有多个结果会列出候选。纯数字不按 ID 前缀匹配；`remove`、`delete` 不认前缀，只认全名、名称、序号和完整 ID。`delete --yes` 不接受序号，要写名称或完整 ID。改动分身的命令会打印实际选中的全名，`duplicate`、`group create --from` 也写明来源。默认的写作 `claude/default`、`codex/default`。`list` 按界面顺序显示序号、名称、颜色、状态、分组和 ID：先 Claude 后 Codex，每个客户端里先是没分组的，然后是默认账号组，再是自建分组（按创建先后）。`move` 使用同一序号，只能在分身自己的分组里移动。分组可用 `codex/团队`、名称、名称前缀或 ID 前缀，`group delete` 不认前缀。`quit` 在客户端退出后最多再等 10 秒让目录空出来，等不到也算成功；`quit --all` 只列出确实退出的分身。

简写：`ls`、`new`、`close`、`signin`、`dup`、`rm`、`mv`、`upgrade`，分别对应 `list`、`add`、`quit`、`login`、`duplicate`、`remove`、`move`、`update`。

`code` 保留当前终端的一般环境，除默认的以外，先清除账号变量，再设置自己的目录；`env` 仅输出账号变量的 `unset`、`export`。命令不会自行启动 Multi-run。应用运行时，登录和更新通过带回复的本机通知交给应用。`update --check` 始终在命令行里只查询，不改更新记录；更新失败返回非零退出码。

## 数据和隐私

- 自建的分身和分组：`~/.multi-run/`，目录由 ID 决定，改名不移动数据。
- 列表、设置、锁、App 副本和更新备份：`~/Library/Application Support/MultiRun/`。
- 启动器：`~/Applications/Multi-run/`；日志：`~/Library/Logs/MultiRun.log`；更新回滚会记在这个日志或 `~/Library/Application Support/MultiRun/update-recovery.log` 里。

删除分身时选“移到废纸篓”会把数据移过去；只从列表移除则保留数据，以后可以再导入回来。导入的分身不能由 Multi-run 删除，只能从列表移除。列表或设置损坏时保留原文件并提示修复，不用空内容覆盖。

复制 Claude 分身会复制数据目录，包括桌面端的登录，两边的桌面端一开始登录着同一个账号。Claude Code 的凭证文件（`.credentials.json`）不复制。

复制 Codex 分身不复制登录，但会复制 `config.toml`，写在里面的供应商或 MCP 密钥会一起带过去。

日志不记录链接参数、凭证或对话内容。自动更新访问 GitHub。

## 权限

转交 Claude 登录链接需要“自动化”权限。未授权时界面会说明在系统设置中如何允许。

## 发布

先在仓库外生成私钥，公钥由脚本写入资源；私钥不得提交：

```sh
scripts/update-key.sh /安全的仓库外路径/update-private.key
UPDATE_PRIVATE_KEY=/安全的仓库外路径/update-private.key scripts/release.sh 1.0.0 --local
```

`--local` 使用临时签名，供本机验证。正式发布去掉该参数，提供 `SIGN_IDENTITY` 和 `NOTARY_PROFILE`，或 `NOTARY_KEY`、`NOTARY_KEY_ID`、`NOTARY_ISSUER`。脚本构建通用 App，签名、公证，生成 zip、Ed25519 签名和 DMG，不上传 Release。没有内置公钥的构建只提供下载页，不自动检查更新。

## 已知限制

Codex 的 home 真实路径最多 60 字节；复制 Codex 不复制登录，复制历史需先退出。Codex 登录请依次完成；不接手 codex://，MultiClaude 运行时也不接手 claude://。部分导入的 Claude 分身没有独立终端目录。浏览器扩展连接最后启动的那一个；删除对应分身后再打开任意一个可恢复。

正式签名与公证需要在真实系统验证。`scripts/e2e.sh` 由用户手动运行，使用临时假客户端和合成数据；它不验证真实账号登录。

## 参与

欢迎提 issue。提 PR 前请先开 issue 讨论。只有一个人维护，不保证回复时间。

开发规则见 [docs/design.md](docs/design.md)。

## 许可证

[Apache License 2.0](LICENSE)。部分代码改编自 [MultiClaude](https://github.com/QuentinCar0n/multiclaude)，见 [NOTICE](NOTICE)。第三方声明随 App 分发，见 [ThirdPartyNotices](ThirdPartyNotices)。
