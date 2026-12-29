# MultiRun 使用指南

[README](../README.zh-CN.md) | [English](guide.md)

这里是 [README](../README.zh-CN.md) 没有展开的细节。安装和新建第一个分身，请先看 README。

## 分身

一个分身就是一个应用的一个账号。

- **动作。** 每一行的 ⋯ 菜单（或右键）只放动作：打开、退出、在终端打开、复制和删除。
- **设置。** 分身自己的选项都在“分身设置…”里：名称和颜色、分组、随 MultiRun 打开、启动器 App 和程序坞图标；还只读地列出客户端实际使用的家目录和数据目录、配置文件里的服务商，以及是否在运行。
- **顺序。** 同一分组里的行可以拖动换位置。
- **删除。** 删除分身时会问数据怎么办：移到废纸篓，或者只从列表移除、保留数据。保留的数据以后可以再导入回来。导入的分身不能由 MultiRun 删除，只能从列表移除。
- **复制。** 复制什么因应用而异，见[各应用的说明](#各应用的说明)。
- **导入。** 只有点“从其他工具导入…”时才扫描终端别名和 Claude 分身目录，之前从列表移除的分身也在这里找回。

全部设置、检查更新和关于都在窗口里。

## 分组

共用的内容改一处，组里的分身都生效。

| | 分组内共用 | 仍然分开 |
| --- | --- | --- |
| Claude | `CLAUDE.md`、记忆、skills、插件、agents、commands 和设置（含 `.claude.json`），Claude Code 的会话历史，终端里 Claude Code 的登录 | 桌面端的登录和聊天 |
| Codex | `AGENTS.md`、`AGENTS.override.md`、规则、prompts，自己装的技能 | 登录、会话、记忆、`config.toml`、插件 |

- 不放进分组就不共用。唯一的例外是没有独立终端目录的导入 Claude 分身，它用默认的那一份。
- 把鼠标移到分组名旁的 ⓘ 上，可以看共用内容的摘要。

## 菜单栏、启动器和语言

- **菜单栏。** 在菜单栏的面板里点一行，就打开或切换到那个分身，右键菜单和窗口里的相同。关掉窗口后应用继续运行，点程序坞图标可以回来。
- **启动器。** 设置里的“每个分身一个启动器 App”给全部分身生成启动器 App，只要某一个就在它的分身设置里单独打开。
- **语言。** 界面有简体中文和英文，默认跟随系统，也可以在 设置 → 通用 → 语言 里指定，重新打开 MultiRun 后生效，分身不会退出。命令行用同一种语言。

## 对官方应用做了什么

- 不改动已安装的官方 App。分身用的副本由 MultiRun 在本机做。
- 副本有自己的名称（例如“Claude 工作”）和访达自定义图标：官方图标加颜色圆和首字。MultiRun 不改副本 `Contents` 目录里的任何内容，`Info.plist` 和代码签名都在里面。
- 做不出副本时，改为直接打开已安装的官方 App，仍然用分身自己的数据目录。
- 已安装的官方 App 比副本新时，下次打开这个分身会换成新的副本。
- MultiRun 运行时，在分身里更新客户端后，如果副本自动重启，MultiRun 会重新打开这个分身。

## 各应用的说明

### Claude Desktop

- **登录链接。** MultiRun 运行时，只要有 Claude 分身，就会从官方 Claude 接手 `claude://` 链接，让登录回到对的窗口。已有其他处理程序时保持原样。正常退出时归还；崩溃或被强制退出时，要等再次打开 MultiRun 之后才会归还。可以在 设置 → 分身 → 在各自窗口里登录 里关掉。
- **权限。** 转交 Claude 登录链接需要“自动化”权限。未授权时界面会说明在系统设置中如何允许。
- **复制。** 复制 Claude 分身会复制数据目录，包括桌面端的登录，两边的桌面端一开始登录着同一个账号。Claude Code 的凭证文件（`.credentials.json`）不复制。

### Codex

- Codex 现在是 ChatGPT 桌面应用的一部分，所以 Codex 分身打开的副本是 ChatGPT.app 的副本。每个 Codex 分身有独立的数据目录和 `CODEX_HOME`。
- Codex 登录请依次完成，一个分身一个分身地来。
- **复制。** 复制 Codex 分身不复制登录，但会复制 `config.toml`，写在里面的供应商或 MCP 密钥会一起带过去。复制历史需先退出。
- Codex 的 home 真实路径最多 60 字节。
- MultiRun 不接手 `codex://`。
- Codex 默认把 MCP 服务器的登录按服务器名和 URL 存在钥匙串里，两个分身配置了同一个服务器时会共用这份登录。
- OpenAI 限制一台设备上能用几个付费个人账号，[帮助文章](https://help.openai.com/en/articles/20001559-understanding-card-and-device-limits-in-chatgpt)没有写明数量。

## 命令行

应用不会修改 shell 配置。若 `/usr/local/bin` 在 PATH 中且可写，用一行建立链接：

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

`multirun help`（或 `--help`）列出全部命令。在预览版里，`multirun update` 和 `multirun update --check` 只会提示不能检查更新，并返回非零退出码。

### 指定分身

- 分身依次按全名、名称、序号、名称前缀、ID 前缀匹配，不区分大小写。
- 同一级有多个结果会列出候选。
- 纯数字不按 ID 前缀匹配。
- `remove`、`delete` 不认前缀，只认全名、名称、序号和完整 ID。`delete --yes` 不接受序号，要写名称或完整 ID。
- 改动分身的命令会打印实际选中的全名，`duplicate`、`group create --from` 也写明来源。
- 默认的写作 `claude/default`、`codex/default`。

### 列表和分组

- `list` 按界面顺序显示序号、名称、颜色、状态、分组和 ID：先 Claude 后 Codex，每个应用里先是没分组的，然后是默认账号组，再是自建分组（按创建先后）。
- `move` 使用同一序号，只能在分身自己的分组里移动。
- 分组可用 `codex/团队`、名称、名称前缀或 ID 前缀，`group delete` 不认前缀。
- 颜色可以写中文名或英文名。

### 退出

- `quit` 在客户端退出后最多再等 10 秒让目录空出来，等不到也算成功。
- `quit --all` 只列出确实退出的分身。

### 简写

| 简写 | 命令 |
| --- | --- |
| `ls` | `list` |
| `new` | `add` |
| `close` | `quit` |
| `dup` | `duplicate` |
| `rm` | `remove` |
| `mv` | `move` |
| `upgrade` | `update` |

### 环境变量和运行中的应用

- `code` 保留当前终端的一般环境，除默认的以外，先清除账号变量，再设置自己的目录。
- `env` 仅输出账号变量的 `unset`、`export`。
- 命令不会自行启动 MultiRun。应用运行时，更新通过带回复的本机通知交给应用。
- `update --check` 始终在命令行里只查询，不改更新记录；更新失败返回非零退出码。

## 数据和隐私

- 自建的分身和分组：`~/.multi-run/`，目录由 ID 决定，改名不移动数据。
- 列表、设置、锁、App 副本和更新备份：`~/Library/Application Support/MultiRun/`。
- 启动器：`~/Applications/MultiRun/`；日志：`~/Library/Logs/MultiRun.log`；更新回滚会记在这个日志或 `~/Library/Application Support/MultiRun/update-recovery.log` 里。
- 日志不记录链接参数、凭证或对话内容。
- 自动更新访问 GitHub。
- 列表或设置损坏时保留原文件并提示修复，不用空内容覆盖。

## 已知限制

- 浏览器扩展连接最后启动的那一个；删除对应分身后再打开任意一个可恢复。
- 正式签名与公证需要在真实系统验证。
- 验收使用隔离数据，不登录真实账号。真实客户端验收需要本机已安装对应桌面客户端。

只和某个应用有关的限制见[各应用的说明](#各应用的说明)。

## 从源码构建

需要 Xcode，位置是 `/Applications/Xcode.app`。项目用 Xcode 27.3 构建过。

```sh
git clone https://github.com/TTsWorld/multi-run.git
cd multi-run
scripts/test.sh -j 3
scripts/build-app.sh
```

产物在 `build/MultiRun.app`，将它拖到“应用程序”，再打开。它用临时签名，只为本机的处理器构建。打包需要 Xcode 自带的 `actool` 编译图标。

仓库里没有更新公钥，用它构建的应用不会检查更新。

### 验收

| 命令 | 验收内容 |
| --- | --- |
| `scripts/accept.sh` | 全新构建、单元测试、签名更新、回滚和后台焦点核对 |
| `scripts/accept.sh --ui` | 加验假客户端、真实窗口操作和窗口开着时的更新 |
| `scripts/accept.sh --real` | 加验已安装的真实客户端和用户数据隔离，全程不登录 |

发版前同时使用 `--ui --real`。两者会弹窗、启动客户端，运行前先征得正在使用这台 Mac 的人同意。使用 `--only build` 或 `--only window:menus` 单独验收指定步骤，所需构建会自动先做。可重复使用 `--only` 选择多步。日志保存在 `build/accept/`。

## 发布

先在仓库外生成私钥，公钥由脚本写入资源；私钥不得提交：

```sh
scripts/update-key.sh /安全的仓库外路径/update-private.key
UPDATE_PRIVATE_KEY=/安全的仓库外路径/update-private.key scripts/release.sh 1.0.1 --local
```

- `--local` 使用临时签名，供本机验证和预览版使用。
- 预览版不带更新公钥：在没有 `Resources/update-public-key.txt` 时运行 `scripts/release.sh 1.0.1 --local --no-update-key`，生成 zip 和 DMG，没有签名文件。
- 签名的正式发布去掉这两个参数，提供 `SIGN_IDENTITY` 和 `NOTARY_PROFILE`，或 `NOTARY_KEY`、`NOTARY_KEY_ID`、`NOTARY_ISSUER`。脚本构建通用 App，签名、公证，生成 zip、Ed25519 签名和 DMG。
- 脚本不上传 Release。
- 没有内置公钥的构建只提供下载页，不自动检查更新。
