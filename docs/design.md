# Multi-run 设计

一个 macOS 应用：同一个应用开多个分身，各用各的登录、会话和设置。目前支持 Claude Desktop 和 Codex App。主界面是桌面窗口，菜单栏里另有一个小面板当快捷入口。

思路沿用 [MultiClaude](https://github.com/QuentinCar0n/multiclaude)：启动本机已安装的官方 App，用独立目录分开账号，每个配置用自己的 App 副本和图标，用进程参数识别实例。界面多了一个桌面窗口，见第 15 节。

**范围：只做多开。** 防休眠、合盖不休眠、低电量模式、滚动反转、用量统计、对话查看、额度、全局快捷键、在分身之间复制 MCP 都不做，它们和同时使用多个账号关系不大，有的还要多要权限；复制 MCP 这类迁移，用户直接让 Claude 或 Codex 自己做更灵活。以后加功能也按这条判断。

小节编号固定，方便互相引用；没有第 3 节。

## 1. 硬性约束

1. 不修改、不移动官方的 Claude.app 和 ChatGPT.app。副本是另存一份，副本里签过名的内容也不改。
2. 不读写用户已有的 Claude、Codex 数据。下面几种情况例外，都要用户先点了才做：
   - 从其他工具导入：只读扫描第 9 节列出的位置。
   - 复制默认配置、用默认账号的设置建分组：只读默认账号的目录。
   - 把配置加入"默认账号"分组：客户端自己会读写默认账号的那些设置，见第 11 节。
   - 登录：只读 Claude 的 `main.log` 里新增的行，判断登录是否完成。
3. 客户端只在用户要求时才退出：点"退出"、点"全部退出"，或打开了"退出 Multi-run 时一起退出"。唯一会自动关掉的是本应用自己的副本没带配置目录就启动的情况，见第 8 节。
4. MultiClaude 正在运行时，`claude://` 归它管，本应用不接手。`codex://` 始终不接手。
5. 只删除本应用自己创建、并且能证明归属的目录。配置目录移到废纸篓，不直接删除。
6. 会改动系统的操作都通过协议注入：程序坞、登录项、链接处理程序。设了 `MULTIRUN_HOME` 时一律换成只记录调用的假实现，测试不会碰到真实系统。

## 2. 和 MultiClaude 的对应关系

MultiClaude 1.13.1 里和多开有关的功能都要有，Codex 一侧能对应的也要有。

| MultiClaude | Multi-run |
| --- | --- |
| 菜单栏面板，点一下打开，再点一下切换过去 | 有，按 Claude、Codex 分两段；另有桌面窗口和程序坞图标 |
| 官方 App 加 `--user-data-dir` | 有，Codex 另加三个环境变量 |
| 每个配置一份 App 克隆，带自己的图标 | 有，两个客户端都有，始终开启 |
| 读进程参数判断哪个配置在运行 | 有 |
| 更新程序把副本重启到默认账号时自动纠正 | 有 |
| 客户端更新后重新打开受影响的配置 | 有，见第 8 节 |
| 更新后关掉多出来的默认窗口 | 不关，那是用户自己的窗口 |
| 接管 `claude://`，在各自窗口里登录 | 有，MultiClaude 运行时让给它 |
| 登录到某个账号 | 有，Codex 改为检查登录端口并提示依次登录 |
| 全部打开、全部退出 | 有，两个客户端分开操作 |
| 随应用启动打开、随应用退出关闭 | 有 |
| 重命名、颜色、排序、在访达中显示 | 有，默认配置也可以改名、改色、排序；除排序外都在分身设置里 |
| 从列表移除、删除到废纸篓 | 有，移除后可以从"导入"里找回 |
| 复制为新配置 | 有，Codex 不复制登录 |
| 目录跟着名字走，自动认领 `Claude-*` 目录 | 改为自有根目录，ID 决定身份，导入由用户点选 |
| 从 `~/.zshrc` 的别名导入 | 有 |
| 拷贝终端别名 | 有 |
| 在终端打开该账号的 Claude Code | 有，Codex 同样支持 |
| 账号分组，共用 Claude Code 的设置和历史 | 有，Codex 只共用指令、规则和技能，原因见第 11 节 |
| 检查 Claude Code 会话是否用了正确的目录 | 有 |
| 账号之间复制 MCP 服务器 | 不做，见开头的范围 |
| 每个账号一个启动器 App，添加到程序坞，重命名 App | 有，还可以只给一个配置单独生成 |
| 每个账号的 token 用量、热力图、按模型统计 | 不做，见开头的范围 |
| 每个账号的额度 | 不做 |
| 保留 Claude Code 对话，查看、搜索、导出 | 不做 |
| 防休眠：时长、合盖、电源、电量、过热、恢复 | 不做 |
| 反转鼠标、触控板滚动方向 | 不做 |
| 登录时启动、菜单栏显示选项 | 有 |
| 全局快捷键 | 不做 |
| 只用防休眠，不管理账号 | 不做，去掉防休眠后没有意义 |
| 自更新，自动、先询问、关闭三种方式 | 有 |
| 命令行和 `multiclaude://` 链接 | 有，链接只有打开配置和显示窗口两种，原因见第 13 节 |
| 关于窗口 | 有，是桌面窗口里的一页 |

## 4. 目录

```
~/Library/Application Support/MultiRun/     0700
  profiles.json                             配置和分组列表，0600
  profiles.lock                             读改写时用 flock 加锁，应用和命令行共用
  settings.json、settings.lock              设置，0600
  manager.lock                              应用单实例锁
  locks/<配置 ID>.lock                      同一配置的启动、删除、复制、改分组互斥
  Runtimes.noindex/<配置 ID>/
    Claude 工作.app                         官方 App 的克隆，带自己的图标
    stamp.json                              图标的格式版本、颜色和首字
  Updates/、update.lock                     更新时保留的上一个版本
~/.multi-run/                               0700
  <客户端>-<ID 前 8 位>/                     0700，一个配置一个目录，例如 codex-3f2a1c9d
    owner.json                              归属证明：应用标识、配置 ID、客户端
    data/                                   传给 --user-data-dir
    home/                                   CLAUDE_CONFIG_DIR 或 CODEX_HOME
    own/                                    加入分组时移开的自有设置，只有 Codex 有
    removed.json                            从列表移除时留下的名称、颜色，供找回
  <客户端>-g-<分组 ID 前 8 位>/              0700，分组的共享目录
    owner.json、home/
~/Applications/Multi-run/                   启动器 App，全部或某几个配置打开后才有
~/Library/Logs/MultiRun.log                 日志，0600
```

- 配置放在 `~/.multi-run` 是为了满足 socket 长度限制。Codex 配置的 `home/` 按真实路径计算不得超过 60 字节，加上 `/app-server-control/app-server-control.sock` 的 43 字节正好到 103 的上限。超过就拒绝创建并说明原因。
- 目录名不含显示名，改名不影响目录。
- 创建目录时要求目标不存在，已经存在就换一个 ID。已有的目录一律不接管。
- `profiles.json` 或 `settings.json` 读不出来时，保留原文件，停止写它，在界面里说明。绝不能用空内容覆盖。设置读不出来时沿用上一次的有效值；启动时就读不出来，则不做同步启动器、接手链接、纠正裸副本这类会改动东西的事。配置列表读不出来时还要停止一切清理，不能把副本当成没人要的删掉。
- 复制配置时先写到 `~/.multi-run/.partial-<UUID>`，完成后改名就位。启动时清理留下的 `.partial-<UUID>`，前提是没有进程在使用它。

## 5. 模块

Swift Package，tools 6.0，语言模式 5，最低 macOS 14，没有第三方依赖。不启用 App Sandbox，否则系统会忽略传给客户端的参数和环境变量。

| 目标 | 类型 | 职责 |
| --- | --- | --- |
| `MultiRunCore` | 库 | 全部逻辑，不含界面 |
| `MultiRunApp` | 可执行 | 桌面窗口、菜单栏面板和应用生命周期，打包时改名为 `MultiRun` |
| `multirun` | 可执行 | 命令行 |
| `MultiRunCoreTests` | 测试 | XCTest |

目标名不能只差大小写，否则在不区分大小写的磁盘上，两个可执行文件会互相覆盖。

```swift
public enum ClientKind: String, Codable, CaseIterable, Sendable { case claude, codex }

public struct Profile: Codable, Identifiable, Hashable, Sendable {
    public enum Origin: String, Codable, Sendable { case system, managed, imported }
    public let id: UUID
    public let client: ClientKind
    public let origin: Origin
    public var name: String
    public var color: Int               // 调色板下标
    public let folder: String?          // 只有 managed 有：~/.multi-run 下的目录名
    public let importedData: String?    // 只有 imported 有：--user-data-dir 的绝对路径
    public let importedHome: String?    // 只有 imported 可能有，nil 表示不传，由客户端用默认位置
    public var opensAtLaunch: Bool      // 随 Multi-run 打开，默认 false
    public var launcher: Bool?          // 要不要启动器，nil 跟随设置里的总开关
    public var launcherName: String?    // 启动器 App 的名字，nil 用"客户端名 配置名"
    public var group: GroupReference?   // nil 表示不分组
}
public enum GroupReference { case defaultAccount, group(UUID) }   // 存成 "default" 或 UUID 字符串
public struct ProfileGroup: Codable, Identifiable, Hashable, Sendable { id: UUID, client: ClientKind, name: String }
```

- `profiles.json` 是 `{version, profiles, groups}`。数组顺序就是界面顺序。新增字段缺失时用默认值。
- `system` 是界面里的"默认"配置，每个客户端一个，ID 固定，也存进列表，这样它可以改名、改色、排序。列表里没有时，由代码补在该客户端的最前面。它不能删除、移除、加入分组。
- `managed` 是本应用创建的。列表里只存目录名，`data/` 和 `home/` 由固定结构推出来，不存完整路径，避免列表写错时指到别的配置。
- `imported` 是导入的，只记录路径。

核心组件：

- **ClientSpec / ClientLocator**：每个客户端的 bundle id、App 文件名、命令行名称、目录变量名、默认数据目录和默认设置目录。查找顺序是 `/Applications`、`~/Applications`、系统登记的位置。最后一种情况要排除 `~/Library/Application Support` 下的副本，MultiClaude 和本应用的克隆都在那里。
- **ProfileStore**：配置和分组的读改写、取得实际目录、启动前的归属校验。
- **ProfileDuplicator / CloneTree**：第 6 节的复制。
- **SharedLinks**：第 11 节 Codex 分组的符号链接。
- **OpenFiles**：用 `libproc` 列出当前用户哪些进程打开了某个目录下的文件，或把它当作当前目录。删除、移除、复制、改分组前用它确认没有程序在使用。Multi-run 自己的主程序和命令行不算：它们只读这些文件，要改动都得先拿到配置的锁。
- **RuntimeStore**：第 7 节的 App 副本。
- **ProfileIcon**：在官方图标右下角叠一个配置颜色的圆，圆里是白色首字。底图依次取官方 App 资源目录里的图标、`.icns`，都没有才向系统要。每个尺寸单独画一张位图，只给一张大图会让 macOS 27 的 IconServices 崩溃，MultiClaude 踩过。
- **LaunchPlan**：纯函数，由配置得到参数和环境变量。
- **ProcessInspector**：用 `sysctl(KERN_PROCARGS2)` 读进程参数。用 `KERN_PROC_PID` 读内核记录的启动时间，它和 pid 一起构成进程身份，全程不使用 `launchDate`。参数没有完整解析出来就返回 nil，不返回一部分。环境变量只允许按名字取 `CLAUDE_CONFIG_DIR` 这一项，供第 11 节的检查使用，其余不返回、不记录。
- **InstanceMatcher**：纯函数，把进程列表对应到配置。
- **InstanceController**：`@MainActor`、`ObservableObject`，负责启动、切换、退出和状态刷新。
- **UpdateWatch**：纯函数，判断客户端更新后该重新打开哪些配置。
- **LaunchEnvironment**：第 8 节的环境清洗。
- **ImportScanner**：第 9 节的扫描。
- **LinkRelay / SignInAssistant**：第 10 节。
- **TerminalSession / ShellAlias**：在终端运行 `claude` 或 `codex` 的脚本，以及别名文本。
- **LauncherStore / DockTiles**：第 12 节。
- **SettingsStore**：`settings.json` 的读改写，`@MainActor`、`ObservableObject`。命令行只读。
- **Updater**：第 14 节。
- **Log**：写 `MultiRun.log`，超过 1 MB 时把旧的改名为 `.1`。链接只记协议、主机和第一段路径，不记参数和环境变量。

## 6. 配置

**新建、重命名、颜色。** 名称在同一客户端内不能重复，不区分大小写。新配置取该客户端里第一个没用过的颜色。

**顺序。** 界面、面板和命令行用同一个顺序：先按客户端，再按分组归到一起。没有分组的在最前面，然后是"默认账号"，再是自建的分组，按创建的先后。同一组里按列表里存的顺序。换位置只在同一组里进行：成员只互换它们自己占的位置，别的组不受影响。

**改设置。** 名称、颜色、随 Multi-run 打开、启动器这几项一次写入，要么全成功，要么都不变。只写改过的项，弹窗开着时命令行改了别的项，不会被旧值盖掉。

**从列表移除。** 导入的配置只去掉列表里的记录。自建的配置保留整个目录，先退出所在分组，再写 `removed.json`，然后去掉记录。两种都要求没在运行，自建的还要求没有程序在使用它的目录。移除后，App 副本和启动器一起清理。

**找回。** 导入扫描会列出 `~/.multi-run` 下归属证明有效、却不在列表里的目录，名称和颜色取自 `removed.json`，没有就用目录名。导入后仍是 `managed`，ID 不变。配置列表丢了也可以这样找回来。

**删除。** 只允许 `managed`。先拿到该配置的锁，再依次检查：未在运行；`data/SingletonLock` 指向的进程不存在；没有程序在使用它的目录；归属校验通过；目录是 `~/.multi-run` 的直接子目录。全部通过后移到废纸篓，再更新列表。列表保存失败时把目录移回原处。目录本来就不见了，则只从列表移除。

**创建副本。** 任何配置都可以作为来源，结果总是 `managed`，沿用来源的分组。

- 要复制数据库的时候，来源必须没在运行，那些目录也没有被使用：Claude 看 `data/`，Codex 只在勾选"同时复制会话历史"时看 `home/`。正在运行时，对话框的按钮是"退出并复制"，复制完再打开来源；用户不同意就不复制。只复制 Codex 设置不需要退出。Claude 的 `home/` 只有追加写入的会话和配置文件，终端里开着 Claude Code 也可以复制。
- 整个过程持有来源配置的锁。逐个文件用 `clonefile` 克隆，不支持时改为普通复制，跳过 socket、FIFO 和 `Singleton*`。
- 最外层的项是符号链接时，复制它指向的内容，不复制链接，否则副本会改到原来的文件，很多人的 `config.toml`、`CLAUDE.md` 就链接到自己的配置仓库。目录里面的链接，指向旧目录内部的改成指向新目录，其余原样保留。
- Claude 复制 `data/`，不在分组里时还复制 `home/`。来源是默认配置时，`data` 取自 `~/Library/Application Support/Claude`，`home` 取自 `~/.claude`，并把 `~/.claude.json` 复制成 `home/.claude.json`，因为设了 `CLAUDE_CONFIG_DIR` 后 Claude Code 在那里找它。结果带着登录状态，提示用户两份暂时登录着同一个账号。
- Codex 只复制设置：`config.toml`、`AGENTS.md`、`AGENTS.override.md`、`skills`、`rules`、`prompts`、`agents`、`plugins`（不含 `plugins/data`），以及分组成员的 `own/`；分组的链接不复制，由第 11 节重建。`config.toml` 里提到的、位于旧 `home` 下的文件，存在就一起复制，凭证和数据库除外（只扫描文件里的字符串，不解析整个 TOML），否则缺了 `model_instructions_file` 这类文件，Codex 会加载失败。
- Codex 不复制登录。两份共用同一个刷新令牌时，一份刷新会让另一份失效，可能把用户原来的账号弄掉线。提示用户在新配置里登录。记忆和各种 `*.sqlite` 也不复制，里面有旧目录的绝对路径。
- Codex 的对话框里有一项默认不勾选的"同时复制会话历史"，说明旧会话没有账号标记，新配置登录别的账号也会看到。勾选后再复制 `sessions`、`archived_sessions`、`session_index.jsonl`、`history.jsonl`、`attachments`、`generated_images`、`rollout-images`。会话文件的内容不改。
- 复制后，把这几个文本文件里指向旧 `home` 的绝对路径改成新的：Codex 的 `config.toml`；Claude 的 `.claude.json`、`settings.json`、`settings.local.json`、`plugins/known_marketplaces.json`、`plugins/installed_plugins.json`。只替换"旧路径加 `/`"这种完整前缀，在分组里共用的文件不改。
- 任何一步失败，删掉 `.partial-<UUID>`，来源和列表都不变。

**终端别名。** 在分身设置里可以拷贝两种：打开桌面端的 `alias open-claude-工作='open -n -a … --env … --args --user-data-dir=…'`，和运行命令行的 `alias claude-工作='CLAUDE_CONFIG_DIR=… claude'`。Codex 对应三个和两个环境变量。第二种用 `env -u` 去掉第 15 节列出的账号变量。路径里的引号、`$`、空格都要正确转义。没有独立终端目录的导入配置不提供第二种。

## 7. 每个配置一份 App 副本

`managed` 和 `imported` 配置从自己的副本启动，"默认"配置从官方 App 启动。

- **建立。** 用 `clonefile()` 整包克隆官方 App。先建成同目录下的隐藏临时名，设好图标，再改名就位，中途失败不会留下半成品。名字是"客户端名 配置名"，去掉文件名不允许的字符。
- **图标。** 用 `NSWorkspace.setIcon` 设访达自定义图标，它存在 `Contents` 之外，官方签名不受影响。
- **更新。** 每次启动配置前检查，只在该配置没有运行时动手。副本比官方 App 旧就重新克隆。副本更新程序已经把它升到更新的版本，就保留。名字、颜色变了或图标丢了，就改名、重设图标；macOS 不让改时，重新克隆一份。
- **替换。** 旧副本先改名挪开，新副本就位后再删旧的。任何一步失败都把旧副本放回去，用旧副本启动。
- **退路。** 磁盘不支持克隆，或克隆失败时，直接从官方 App 启动，功能不受影响，只是没有自己的图标。
- **残留。** 每次准备副本时，顺带删掉该配置目录下没在运行的隐藏临时副本。
- **清理。** 配置被删除或移除后，副本没在运行就删掉，启动器和它在程序坞里的图标一起去掉。先在列表锁内把目录改名挪开，出锁后再删，不让别的进程等。某一个删不掉不影响其他的，也不能让已经成功的删除报成失败。启动时清理没有对应配置的副本，前提是配置列表读取成功，并且只处理名字是 UUID 的子目录，以及上次没删完留下的 `.removed-<ID>-<UUID>`。

## 8. 启动、识别和退出

| 配置 | 参数 | 环境变量 |
| --- | --- | --- |
| Claude，非默认 | `--user-data-dir=<data>` | `CLAUDE_CONFIG_DIR=<home>`，分组时是分组的 `home`，"默认账号"分组不传 |
| Codex，非默认 | `--user-data-dir=<data>` | `CODEX_HOME=<home>`、`CODEX_SQLITE_HOME=<home>`、`CODEX_ELECTRON_USER_DATA_PATH=<data>` |
| 默认 | 无 | 无 |

**环境清洗。** 应用和命令行在进程一开始就 `unsetenv` 掉白名单以外的变量。白名单是 `HOME USER LOGNAME PATH SHELL TMPDIR LANG LC_* SSH_AUTH_SOCK COMMAND_MODE __CF_USER_TEXT_ENCODING`。否则从终端启动时，`CLAUDE_CONFIG_DIR`、`CODEX_HOME`、`ANTHROPIC_API_KEY`、`OPENAI_API_KEY` 会漏进客户端，造成串号或误用 API 计费。`MULTIRUN_*` 要在清洗前读完。

**归属校验。** 启动和删除 `managed` 配置前，确认根目录、配置目录、`data/`、`home/` 都是真实目录，不是符号链接；`owner.json` 是普通文件，内容与配置一致。任何一项不符就拒绝，并说明是哪个路径。

**启动。** 使用 `NSWorkspace.OpenConfiguration`，`createsNewApplicationInstance` 一律为 `true`。先确认该配置没在运行，再请求新实例。不能省，否则同一客户端有别的账号开着时，macOS 只会把那个窗口带到前面。
- 该配置已在运行：切换到它，不再启动。
- 该配置正在启动：忽略重复点击，直到识别到进程，或满 20 秒。
- 启动期间持有该配置的锁。拿不到锁，说明另一个进程正在启动或删除它，直接提示稍后再试。
- 系统返回进程后核对它的参数。读得到而且不符，就报告启动失败，不把它算成该配置。
- 状态先变成"启动中"并让界面刷新，再去准备副本。
- 刚启动就退出，或系统返回错误：在界面里说明，状态回到未运行。是否已经退出要问内核，不能因为 `runningApplications` 里暂时没有它就当成退出。

**识别。** 遍历 bundle id 相符且未结束的应用，读取 `--user-data-dir`。
- 同时接受 `--user-data-dir=路径` 和分成两个参数的写法。
- 两个路径都存在时，比较卷和文件编号，这样符号链接和大小写都不会认错。有一个不存在时，比较规范化后的路径。
- 没有这个参数，又不是从本应用的副本启动的，就是默认配置。不要求它来自 `/Applications`，MultiClaude 会用自己的副本运行默认账号。
- 目录不属于任何已知配置的实例，直接忽略，不要算到默认配置头上。
- 参数暂时读不到时，沿用同一个进程上一次的归属。同一个进程指 pid 和启动时间都相同，只看 pid 会认错被系统复用的编号。读不到不等于没有参数。

**没带目录就启动的副本。** 客户端更新后会自己重启，用户也可能把运行中的副本固定在程序坞里再点开。这两种情况副本都不带 `--user-data-dir`，显示的是默认账号，图标却是某个配置的。识别到从本应用 `Runtimes.noindex` 启动、参数可读、确实没有该参数、又不在启动过程中的进程时，让它退出，再按正确配置打开。和手动退出一样，要等进程启动满 5 秒，重新核实它仍然没有该参数，再发退出请求。每个配置 20 秒内最多一次。只有应用做这件事，命令行绝不做，否则命令行操作 B 时会关掉 A，自己又马上结束，A 不会再打开。

**刷新。** 监听 `NSWorkspace` 的启动、退出、激活通知，另有 2 秒定时器兜底，运行在 `.common` 模式。

**切换。** `unhide()`，`NSApp.yieldActivation(to:)`，再 `activate(from:options:)`。

**退出。** 只响应用户的明确操作，默认配置也可以退出。退出前重新读一次参数，确认这个进程仍属于该配置，读不到就拒绝并提示稍后再试。只调用 `terminate()`，不强制结束。进程启动不满 5 秒时，先等到 5 秒，重新核实身份后再发，期间显示"退出中"。15 秒后还在运行，就提示"可能在等你确认"。

**等目录空出来。** 主进程退出后，客户端的辅助进程和它启动的后台任务（例如 Codex 下载插件的 `git`）可能还开着配置目录里的文件。接着要删除、移除、复制或改分组时，最多再等 10 秒；仍被占用就停下，提示是哪个程序，并说明可能是后台任务没结束，稍等再试。为了这次操作而退出的客户端，不管停在哪一步，都要重新打开。`multirun quit` 也等，方便接着执行 `delete`，但等不到不算失败，因为客户端确实退出了。

**全部打开、全部退出。** 每个客户端一段，各有自己的两个操作。全部打开按界面顺序一个接一个启动，前一个识别到或失败后再开下一个；失败的汇总成一条提示。全部退出同时发出，包括默认配置。

**随 Multi-run 打开。** 在分身设置里打开，默认配置也可以。应用启动 1 秒后，按界面顺序打开没在运行的。自更新后的重启不触发。

**退出 Multi-run 时一起退出各账号。** 设置项，默认关。只对非默认配置生效，自更新的重启不触发。发出退出请求后不等客户端真正结束，整个退出过程最多 8 秒。

**客户端更新后重新打开。** 设置项，默认开。针对从官方 App 运行的配置，也就是克隆失败时的退路，或用户用别名打开的；从自己副本运行的由上面的裸副本规则处理。官方 App 更新时会关掉所有从它启动的实例，只重新打开一个默认账号。每次刷新读一次官方 App 的版本号，发现变化就记下时间。同时满足下面几条才重新打开：配置不是默认配置；它不是用户通过本应用退出的；停止时间和版本变化相差不到 3 分钟；停止已满 4 秒；该客户端在版本变化之后自己重新启动过。完成后提示"Claude 更新了，已重新打开：工作、个人"。不关掉多出来的默认窗口。

## 9. 从其他工具导入

用户点"从其他工具导入…"才扫描，列出候选，逐个点"导入"。已经在列表里的目录不再列出。扫描只读，导入只在 `profiles.json` 里记录路径，原来的工具可以照常使用。

| 来源 | `importedData` | `importedHome` |
| --- | --- | --- |
| MultiClaude 的偏好设置 `me.somalabs.multiclaude`，键 `profiles`，JSON 数组 | `dir`，为空的跳过 | 有 `group` 时是 `~/.claude-<slug>`，`Personal` 组是 `~/.claude`；没有 `group` 时为 nil，与 MultiClaude 启动桌面端的行为一致 |
| `~/Library/Application Support/Claude-*`，排除 `Claude-3p` 和符号链接 | 该目录 | nil |
| `~/.zshrc` 里的别名，形如 `open … -a Claude … --args --user-data-dir=<目录>`，Codex 的 App 名是 `ChatGPT` 或 `Codex` | 参数里的目录，展开 `~`、`$HOME` | `--env` 里的 `CLAUDE_CONFIG_DIR` 或 `CODEX_HOME`，没有就是 nil，Codex 没有就跳过 |
| `~/.multi-run` 下归属证明有效、不在列表里的目录 | 按第 6 节找回，仍是 `managed` | 同左 |
| Codex 多开助手的 `~/Library/Application Support/codex-profile-manager/profiles.json`，只取 `status` 为 `active` 的 | `paths.userDataDir` | `paths.codexHome` |

- 数据目录不存在的候选不列出，Codex 还要求 `codexHome` 存在，并且它的真实路径没有被列表里的配置使用，也不是 `~/.codex`，否则两个窗口会用同一份登录。某个来源读不出来时跳过它，不影响其他来源。
- 名字和已有配置重复，或是保留名称时，自动加编号，例如"工作 2"。
- 解析别名只做词法拆分，不执行任何命令。
- `importedHome` 为 nil 又不在分组里的导入配置不提供"在终端打开"。MultiClaude 给这类账号的终端另外选了目录，用默认目录打开会串到别的账号。

## 10. 登录

Claude 的 Google 和 SSO 登录会从浏览器经 `claude://` 链接返回，macOS 只把它交给登记的处理程序，多开时可能送到别的账号窗口。沿用 MultiClaude 的办法：由本应用登记为 `claude://` 的处理程序。Claude 发现处理程序不是自己，就改用窗口内的登录页，登录不再经过外部链接；仍然收到的链接转交给用户最后使用的那个 Claude 窗口。

**接手的条件，全部满足才接手：**
- MultiClaude（`me.somalabs.multiclaude`）没有在运行；
- 列表里至少有一个非默认的 Claude 配置；
- 当前处理程序的 bundle id 是 Claude 的。是其他任何应用就不动。

**检查时机：** 应用启动 2 秒后；任何 Claude 实例启动 6 秒后，因为 Claude 启动时会把自己登记回去；MultiClaude 启动时立即检查并让给它，退出 2 秒后再检查；新增第一个 Claude 配置之后。MultiClaude 的启动和退出要用 KVO 观察 `NSWorkspace.runningApplications`，系统不会为它发通知。不做轮询，被别的应用改走了也不抢回来。

**归还：** 应用退出时、最后一个非默认的 Claude 配置被移除时，如果处理程序是本应用，就设回官方 Claude.app。应用启动时发现处理程序是自己，但不满足接手条件，也归还。

**串行执行。** 设置处理程序是异步的。同一时间只允许一次设置在进行，期间只更新"想要接手还是归还"，完成后再按最新的意愿决定要不要补一次。应用退出时用 `terminateLater` 等归还完成，最多等 3 秒。

**转交：** 只处理 `claude:` 链接。目标依次是：最前面的 Claude 实例；最后用过的 Claude 实例；唯一在运行的 Claude 实例；没有任何 Claude 在运行时，用官方 Claude.app 打开。有多个实例又无法确定是哪个时不转交，提示用户先点一下要登录的窗口再重新登录。这里的实例包括不在列表里的 Claude 窗口。发送前确认还是同一个进程。发送用 `kAEGetURL` Apple Event，失败时提示去系统设置的"自动化"里允许。发送成功后切换到那个 Claude 窗口：打开链接时系统会先激活本应用，不切回去，本应用的窗口会挡在前面。

链接里可能有登录凭证，不得写进日志、提示或文件。

**设置项"在各自窗口里登录"。** 默认开。关掉后不再接手 `claude://`，已接手的立即归还。

**"登录…"。** 菜单里的操作，打开或切换到该配置，再帮用户把登录带回这个窗口。同一时间只处理一个登录，10 分钟后自动结束，提示行里可以点"完成"提前结束。
- Claude：这段时间收到的 `claude://` 链接优先转交给这个进程，前提是它仍是同一个进程。从开始时的位置读 `~/Library/Logs/Claude/main.log` 新增的行，出现 `[Auth] ASWebAuth completed`、`claudeURLHandler: login`，或在 `[Auth] Using system browser`、`[Auth] Starting ASWebAuth` 之后出现 `account active and logged in`，就算完成。不关闭其他账号。MultiClaude 在运行时由它转交，提示用户让要登录的窗口保持在最前面。
- Codex：登录会回到 `127.0.0.1:1455`。先尝试绑定这个端口，马上释放；已被占用就说明另一个账号正在登录，提示先完成那一个，本次不打开。没被占用就打开该配置，提示"请在这个窗口里登录，一次只登录一个 Codex 账号"。

## 11. 分组

分组让同一个客户端的几个账号共用设置。"默认账号"是内置的分组，表示和平时用的那个账号共用。它不是给账号分类用的，单看名字容易误会，所以界面上要说明它的意义，见第 15 节"分组说明"。

| | Claude | Codex |
| --- | --- | --- |
| 共用 | 整个 `CLAUDE_CONFIG_DIR`：记忆、`CLAUDE.md`、skills、plugins、设置、会话历史，以及终端里 Claude Code 的登录 | `AGENTS.md`、`AGENTS.override.md`、`rules`、`prompts`，以及 `skills` 里用户自己的技能 |
| 不共用 | 桌面端的登录和聊天 | 登录、会话、记忆、`config.toml`、插件和其他状态 |
| 做法 | 启动时把 `CLAUDE_CONFIG_DIR` 指向分组的 `home` | 配置自己的 `home/` 里放符号链接，指向分组 `home` 里的同名项 |
| "默认账号" | 不传 `CLAUDE_CONFIG_DIR`，Claude Code 用 `~/.claude` | 链接指向 `~/.codex` 里的同名项，那里没有的项不建链接，也不往那里写 |

Codex 不能像 Claude 那样共用整个目录，因为登录就存在 `CODEX_HOME` 里，会话又按账号隔离。`config.toml` 也不共用：里面可以写数据库位置、登录限制和供应商令牌，又和按账号安装的插件绑在一起，两个 Codex 同时改同一份还会互相覆盖。

- **谁能加入。** 自建的配置都可以。导入的 Claude 配置可以，只影响启动参数。导入的 Codex 配置不行，那要改动它原来的目录。默认配置不行。
- **什么时候能改。** 配置没在运行，也没有程序在使用它的目录。正在运行时，对话框的按钮是"退出并更改"，改完再打开。改动期间持有该配置的锁。
- **新建分组。** 同一客户端内名称不能重复，不能叫"默认账号"。初始内容三选一：默认账号的设置、这个配置现在的设置、空白。Claude 复制 `CLAUDE.md`、`skills`、`plugins`、`agents`、`commands`、`settings.json`，Codex 复制上表共用的那几项，规则同第 6 节的复制。历史、记忆和登录都不复制。对话框要写明设置里的密钥会一起复制。只读几个设置文件，来源正在运行也可以。建好后把当前配置加入这个分组。
- **退出分组。** 用回自己原来的那份，历史都在原处，不迁移。
- **空分组。** 不自动删，在窗口的列表里照样占一段，旁边有删除按钮。确认后，目录移到废纸篓。

**Codex 链接的核对。** 加入、退出、更换分组时，以及每次启动前，都按列表核对一遍，中途失败也能在下次纠正。对 `AGENTS.md`、`AGENTS.override.md`、`rules`、`prompts` 每一项，"本应用建的链接"指链接文本正好写着任一分组或 `~/.codex` 的同名项。只看文本，不跟随到最终文件，因为用户的链接可能和它们指向同一个文件。用户自己建的其他链接当作真实文件处理：

| 应该是 | 现在是 | 处理 |
| --- | --- | --- |
| 链接 | 正确的链接 | 不动 |
| 链接 | 本应用建的、指向别处的链接 | 换成正确的 |
| 链接 | 没有 | 建链接 |
| 链接 | 真实文件或目录 | 移到 `own/<项>` 再建链接。`own/` 里已有这一项，说明客户端把链接换成了普通文件，改存为 `own/replaced-<时间>-<项>`，并提示这次改动没有进入分组 |
| 自己的 | 本应用建的链接 | 去掉，放回 `own/<项>` |
| 自己的 | 没有，而 `own/<项>` 还在 | 放回来 |
| 自己的 | 真实文件或目录 | 不动 |

`skills` 不整个链接，因为里面的 `.system` 由每个 Codex 自己重建，版本不同会互相覆盖。分组 `skills/` 下每个不以 `.` 开头的目录，在配置的 `skills/` 里建一个同名链接。加入分组时，配置原有的技能移到 `own/skills/`。之后在配置里新装的技能，核对时移进分组再建链接；分组里已有同名的就留在原处并提示；"默认账号"分组只链接，不移入。分组里已经没有的技能，去掉对应的链接。

**Claude Code 目录检查。** Claude 桌面端不一定把 `CLAUDE_CONFIG_DIR` 传给它启动的 `claude`。有非默认的 Claude 配置在运行时，最多每分钟检查一次：找出可执行文件位于该配置 `data/claude-code/` 下、以 `/claude.app/Contents/MacOS/claude` 结尾的进程，取它的 `CLAUDE_CONFIG_DIR`，和应有的目录比较。不一致就提示："工作"的 Claude Code 会话没有使用自己的目录，请在该窗口的 设置 → Claude Code → 环境变量 里加上 `CLAUDE_CONFIG_DIR=<目录>`，再新开一个会话。改正后提示自动消失。

## 12. 启动器 App 和程序坞

运行中的副本放在 `.noindex` 目录，聚焦搜索和启动台都找不到。在 `~/Applications/Multi-run/` 为配置生成一个小 App，可以搜索、固定到程序坞。

- **哪些配置有。** 设置里的"每个分身一个启动器 App"是总开关，默认关。每个配置还能在自己的设置里单独开关，存成可空的 `launcher`，没有就跟随总开关。拨动总开关会清掉所有单独的选择，拨完就是全有或全没有。先写总开关，写成功了再清单独的选择：顺序反过来，已经单独打开的启动器会先被删一次，程序坞里的图标就回不来了；写不进去时什么都不变。只想把一个配置放到程序坞时，只生成它自己的启动器，不动总开关。

- 名称取 `launcherName`，没有就用"客户端名 配置名"。在分身设置里改，留空恢复默认。不允许和官方 App 同名。
- 内容是一个脚本加图标，`LSUIElement`，bundle id 是 `dev.multirun.launcher.<配置 ID>`，`Info.plist` 里有 `MRProfileID` 和 `MRStamp`。脚本先请求 `multirun://open?profile=<ID>`，失败才直接打开该配置的副本，没有副本就打开官方 App。副本在脚本运行时查找，因为改名后路径会变。参数和环境变量与第 8 节一致。路径和名称都要正确转义。
- 每次配置列表变化后同步，让目录里正好是该有的那些，每个都是最新的。先写到隐藏的临时名，再换上去。两个配置互换名字时先都挪开。重名的后一个加编号。目录里不是本应用生成的东西一律不动，名字被占用就提示。写完重新登记到系统，让图标更新。
- 不再需要（总开关或单独的开关关掉，配置删除或移除）时，删掉对应的 App 和它在程序坞里的图标。只是暂时找不到客户端（例如正在更新）时保留已有的启动器。命令行同步后、退出前要把取下的图标放回去。

**程序坞。** 只改 `com.apple.dock` 的 `persistent-apps` 里属于本应用启动器的条目。读不出列表时绝不写。启动器改名或移动时更新条目，图标变化时先取下，3 秒后重新读一遍列表再放回原位，期间用户自己的改动要保留；退出前没放回的立即放回。改完重启程序坞。

## 13. 启动、登录时启动和链接

**什么时候显示桌面窗口：**

| 怎么启动的 | 窗口 |
| --- | --- |
| 用户打开应用 | 显示，并激活应用 |
| 应用已在运行，用户又打开它，或点程序坞图标 | 显示并激活，最小化或隐藏的要还原 |
| `multirun://show`、控制命令 `show`、第二个实例 | 显示并激活 |
| 登录时自动启动 | 不显示 |
| 应用没在运行，被 `multirun://open` 或 `claude://` 链接启动 | 不显示 |
| 自更新后的重启 | 更新前开着才显示，排在当前应用后面，不抢焦点 |
| 换语言后的重新打开 | 显示并激活，停在设置页 |

系统可能不让后台应用激活自己，第二个实例发来 `show` 时就会这样。激活不了，窗口也要排到最前面，不能被挡住。

登录时自动启动用启动时的 Apple 事件判断：`kAEOpenApplication` 的 `keyAEPropData` 是 `keyAELaunchedAsLogInItem`。链接事件在 `applicationDidFinishLaunching` 之前就会送到。

- 登录时启动用 `SMAppService.mainApp`，状态以系统为准。注册失败时提示原因。
- 链接只有两个：`multirun://open?profile=<ID>` 供启动器使用，`multirun://show` 显示桌面窗口。网页和其他应用都能发出链接，所以退出、登录、更新不做成链接。ID 不在列表里或链接不认识时忽略，只记日志。
- 命令行要让运行中的应用做事时，用分布式通知 `dev.multirun.control`，带上数据根目录、请求 ID、命令和参数，应用用 `dev.multirun.control.reply` 回复结果，5 秒没回复就报错。只有 `login`、`update`、`show` 三个命令。网页发不出这种通知。
- 第二次打开 Multi-run 时，后启动的那个发送 `show`，然后退出。不同数据根目录的互不影响。

## 14. 自更新和发布

移植 MultiClaude 的更新流程，来源是 GitHub 仓库 `TTsWorld/multi-run` 的最新 Release。

- 设置"更新 Multi-run"有三种：自动、先询问、关闭，默认先询问。启动 10 秒后检查一次，之后每天一次，失败 3 小时后重试。"检查更新…"随时可用，总会给出结果。先询问时用窗口显示版本说明，可以安装、以后再说、跳过这个版本。
- Release 里要有 `MultiRun-<版本>.zip` 和同名 `.sig`。`.sig` 是对 zip 的 Ed25519 签名，公钥编译进应用。依次核对：下载地址属于这个仓库、大小不超过 128 MB、签名、bundle id、版本号、代码签名。解压的必须是刚验过签名的那份数据。还要求新版本的 `LSMinimumSystemVersion` 不高于当前系统。全部通过后，等到可以重启时才在同一个磁盘卷上替换，不提前换掉正在运行的应用。应用和命令行共用 `update.lock`。
- 正式签名的版本还要求新版本能通过带 Apple 证书链和同一 Team ID 的签名要求，不能只读签名里自报的 Team ID。
- 用户没在使用界面，也没有正在进行的登录、账号操作和弹窗时才重启。"在使用界面"指面板开着，或者桌面窗口开着并且应用在最前面。正在打开窗口、系统还没激活应用的那一小段时间也算，否则点面板里的"打开 Multi-run"，面板一收起就会重启，窗口丢了。应用切到后台、窗口关闭、弹窗关闭后都要重新判断一次。重启不影响客户端窗口。
- 重启时用 `open -g`，不抢用户正在用的应用的焦点。更新前桌面窗口开着，就多传一个参数 `--show-window`，新版本启动后把窗口放回来。
- 替换时把旧版本保留在 `Updates/`。新版本的启动步骤全部做完就写下确认，要等 `update.lock` 时只在后台等，不能挡住启动。重启用的脚本等 30 秒，没等到确认就先结束没能确认的新版本，再把旧版本换回来并重新打开，同时记日志。脚本只结束这次更新启动的那个进程：新版本启动时记下 pid 和启动时间（整秒），脚本用 `/bin/ps` 读出同一个 pid 的启动时间核对，不一致就不动它。确认后才删除旧版本。应用每次启动时核对一次更新记录，脚本已经不在而记录还留着时，清理或回滚，不能让一次中断永久挡住以后的更新。正在运行的就是目标版本，说明它能正常启动，按已确认处理，不回滚。
- 应用没在运行时，命令行的 `update` 直接替换，不启动应用，旧版本保留到下次启动确认后再删。替换前再核对一次应用没在运行，下载期间被打开了就不替换，提示到应用里更新。
- 应用所在目录不可写时，改为打开下载页。版本号带 `-` 的测试版不会被自动替换。
- 没有内置公钥的构建不检查更新，"检查更新…"说明原因并可以打开下载页。

**发布脚本。** `scripts/update-key.sh` 生成签名用的密钥对，私钥存到用户指定的位置，公钥写进 `Resources/update-public-key.txt`。`scripts/release.sh <版本>` 构建 arm64 和 x86_64 通用版本，用 Developer ID 和强化运行时签名，公证并附上票据，再生成 zip、`.sig` 和带"应用程序"快捷方式的 DMG，DMG 同样签名、公证并附上票据。缺少证书、公证凭据或私钥时，在开始前就说明缺什么。加 `--local` 只做临时签名，跳过公证，供本机验证流程。脚本不上传任何东西。

## 15. 界面

桌面窗口是主界面，全部功能都在里面。菜单栏面板是快捷入口，只有账号。

质量以 macOS 自带的应用为准，拿"系统设置"对照：侧栏、工具栏、分组表单、开关、弹窗、菜单都用系统原生的，不自己画控件；颜色用系统语义色，不写死圆角和间距；跟随明暗、强调色和窗口是否在最前面；键盘和旁白都能操作。文案有简体中文和英文，`Info.plist` 声明这两种，系统自带的菜单项也跟着换，见下面的"语言"。

### 用词

每一个可以单独登录、单独打开的 Claude 或 Codex 叫**分身**，和手机上的"应用分身"一个意思。

- **配置**是内部叫法（代码里的 `Profile`，本文其他章节也这么叫）。界面、命令行输出、报错和 README 里一律说"分身"，不出现"配置"。真的指配置文件时例外。
- **账号**只指用户登录的 Claude 或 ChatGPT 账号，例如"平时使用的账号""一次只登录一个 Codex 账号"，不用来指分身。内置的分组仍叫"默认账号"。
- **默认**那一项是官方 App 本身，不是分身，文案里称"默认的"。
- 不用"新建账号""删除账号"，会被理解成注册或注销。

| 位置 | 文案 |
| --- | --- |
| 侧栏段名 | 应用（下面是 Claude、Codex） |
| 副标题 | 2 个运行中 / 都没有运行 |
| ＋、"文件"菜单 | 新建分身（菜单里是"新建分身…"） |
| 弹窗标题、按钮、说明 | 新建 Claude 分身；创建；创建后点“打开”，在新窗口里登录。 |
| 分身设置 | 菜单"分身设置…"，默认的是"设置…"；弹窗标题"“工作”的设置"；各项名称见下面的"分身设置" |
| 只有默认时的引导 | 再开一个分身 / 新建后点“打开”，在新窗口里登录另一个账号。登录、会话和设置都互相分开。 / 按钮：从其他工具导入…、新建分身 |
| 没装客户端 | 把它安装到“应用程序”后，就可以打开和新建分身。 |
| "切换"的悬停提示 | 切换到它的窗口 |
| 复制 | 分身是"复制分身…"，默认的是"复制为分身…"；对话框标题"把“工作”复制成新分身"；完成后"已复制为“工作 副本”。两边暂时登录着同一个 Claude 账号。"或"已复制为“工作 副本”。请在新分身里登录，登录信息没有复制。" |
| 删除 | 菜单"删除分身…"；标题"删除分身“工作”？"；说明"它在本机的登录信息和会话可以移到废纸篓，之后还能恢复；也可以留在原处，以后再导入回来。你的 Claude 账号不受影响。请先退出它，并关闭用它打开的终端。"，Codex 写"你的 ChatGPT 账号"；按钮"移到废纸篓""只从列表移除，保留数据""取消" |
| 从列表移除 | 只有导入的在菜单里有这一项；移除后提示"已从列表移除“工作”，数据还留着。要找回，点 ⋯ → 从其他工具导入。" |
| 分组 | 见"分组说明" |
| 一句话介绍 | 同一个应用，开多个分身，各登各的账号。（"关于"页和 README 开头都用这句，不提具体应用；支持哪些应用另外列出） |

### 语言

界面、菜单、对话框、提示、报错、悬停提示、旁白和命令行输出都有简体中文和英文。设计文档和代码注释仍用中文。

- **选择。** 设置 → 通用 → 语言：跟随系统、简体中文、English。存在本应用偏好设置的 `AppleLanguages` 里，这也是"系统设置 → 通用 → 语言与地区 → 应用程序"用的那个值，两边始终一致；选"跟随系统"就删掉它。跟随系统时由系统从英文、简体中文里挑，挑不出就用英文。
- **重新打开后生效。** 系统自带的菜单项要重新打开才会换，为了不出现一半中文一半英文，整个应用都等重新打开后才换。改完弹确认框：重新打开 / 以后。重新打开不退出分身，不再触发"随 Multi-run 打开"，窗口回到最前面并停在设置页。
- **命令行**用和应用相同的语言。
- **写法。** 代码里两种语言写在一起：`L("新建分身", "New Profile")`。漏了哪种都编译不过，插值不会错位，命令行也不用去找资源文件。测试扫描所有含汉字的字符串，不在 `L` 里的就失败，英文一侧不能有汉字；语言自己的名字和别的应用的名字（Codex 多开助手）除外。
- **默认**那一项没改过名时，名字跟着语言显示"默认"或"Default"；`默认`、`default`、`默认账号`、`Default account` 在两种语言下都是保留名称。
- **系统显示的文字**（自动化权限的说明等）放在 `en.lproj`、`zh-Hans.lproj` 的 `InfoPlist.strings` 里，`Info.plist` 本身用英文。
- 设了 `MULTIRUN_HOME` 时不碰真实的偏好设置，选择存在该目录下。

英文里分身叫 **Profile**。Account 只指登录的 Claude 或 ChatGPT 账号。按 macOS 英文界面的习惯：菜单项和按钮首字母大写（New Profile…），说明和报错用普通句子，引号用弯引号，数量不用单复数会出错的写法（2 running）。不逐字直译，报错先说发生了什么，再说怎么办。

| 中文 | English |
| --- | --- |
| 应用 / 设置 / 关于 | Apps / Settings / About |
| 2 个运行中 / 都没有运行 | 2 running / None running |
| 全部打开 / 全部退出 / 从其他工具导入… | Open All / Quit All / Import from Other Tools… |
| 新建分身 / 新建 Claude 分身 | New Profile / New Claude Profile |
| 运行中 / 未运行 / 正在启动 / 正在退出 / 正在复制 | Running / Not running / Starting… / Quitting… / Duplicating… |
| 平时使用的账号 | Your usual account |
| 打开 / 切换 / 退出 / 切换到它的窗口 | Open / Switch / Quit / Switch to its window |
| 再开一个分身 / 新建后点“打开”，在新窗口里登录另一个账号。登录、会话和设置都互相分开。 | Add Another Profile / Create one, click Open, and sign in to another account in the new window. Sign-ins, chats, and settings stay separate. |
| 没有找到 Claude.app / 把它安装到“应用程序”后，就可以打开和新建分身。 | Claude.app Not Found / Install it in Applications to open it and create profiles. |
| 名称、例如：工作 / 颜色 / 创建后点“打开”，在新窗口里登录。 | Name, For example: Work / Color / Once it’s created, click Open to sign in. |
| Claude 已经有同名分身，请换一个名称。 | Claude already has a profile with this name. Choose another name. |
| 橙、蓝、绿、紫、粉、青、黄、石墨 | Orange, Blue, Green, Purple, Pink, Teal, Yellow, Graphite |
| 只记录位置，不会移动或改动原来的数据。 | Only the location is recorded. Your data isn’t moved or changed. |
| 来自 MultiClaude / 来自终端别名 / 来自目录 Claude-工作 / 之前从列表移除的 | From MultiClaude / From a terminal alias / From the folder Claude-工作 / Previously removed |
| 没有可导入的分身 / 已经在列表里的不会再列出。 | Nothing to Import / Profiles already in the list aren’t shown. |
| 登录时启动 / 登录 Mac 后在后台启动，不打开窗口。 | Open at login / Starts in the background when you log in, without opening the window. |
| 退出 Multi-run 时一起退出分身 / 默认的不会退出。 | Quit profiles with Multi-run / The default one stays open. |
| 语言 / 跟随系统 / 重新打开 Multi-run 后生效。 | Language / System / Takes effect after you reopen Multi-run. |
| 在各自窗口里登录 / 把 Claude 的登录链接交给对应的窗口。MultiClaude 运行时由它处理。 | Sign in within each window / Sends Claude sign-in links to the right window. MultiClaude handles them while it’s running. |
| 客户端更新后重新打开 / Claude 或 Codex 更新时会关掉一些分身，更新后自动重新打开。 | Reopen after updates / Updating Claude or Codex closes some profiles. They reopen automatically afterward. |
| 每个分身一个启动器 App / 默认的也有。放在个人的“应用程序”文件夹里，可以用聚焦搜索打开，也可以固定到程序坞。 | Launcher app for each profile / Includes the default one. Kept in your personal Applications folder, so you can open them with Spotlight or add them to the Dock. |
| 显示当前分身 / 显示运行数量 / 彩色图标 | Show current profile / Show running count / Colored icon |
| 自动 / 先询问 / 关闭 | Automatic / Ask first / Off |
| 同一个应用，开多个分身，各登各的账号。 / 支持的应用 | Run several profiles of the same app, each with its own account. / Supported apps |
| 登录… / 分身设置… / 设置…（默认的） / 上移 / 下移（旁白） / 拖动换位置 | Sign In… / Profile Settings… / Settings… / Move Up / Move Down / Drag to reorder |
| 复制分身… / 复制为分身… / 从列表移除 / 删除分身… | Duplicate Profile… / Duplicate as Profile… / Remove from List / Delete Profile… |
| “工作”的设置 / 保存 | “Work” Settings / Save |
| 分组 / 随 Multi-run 打开 / 启动器 App / 启动器名称 / 放到程序坞 | Group / Open with Multi-run / Launcher app / Launcher name / Keep in Dock |
| 在个人的“应用程序”文件夹里生成一个小 App，可以用聚焦搜索打开它，也可以放到程序坞。 | Creates a small app in your personal Applications folder. Open it with Spotlight or keep it in the Dock. |
| 数据目录 / 在访达中显示（旁白：在访达中显示启动器 / 在访达中显示数据目录） | Data folder / Show in Finder (Show launcher in Finder / Show data folder in Finder) |
| 拷贝别名 / 打开桌面端 / 运行命令行 / 已拷贝 | Copy alias / Open Desktop App / Run Command Line / Copied |
| 分组名称、例如：客户项目 / 初始内容 / 空白 / 默认账号的设置 / 这个分身现在的设置 | Group name, For example: Clients / Start with / Empty / Settings from the default account / This profile’s current settings |
| 设置里的密钥也会一起复制；历史、记忆和登录不会复制。 | Keys stored in the settings are copied too. History, memory, and sign-ins aren’t. |
| 没有分身 / 删除分组… / 共用的设置会移到废纸篓，可以从废纸篓恢复。 | No profiles / Delete Group… / Its shared settings will be moved to the Trash, where you can restore them. |
| 未分组 / 默认账号 / 新建分组… | No Group / Default account / New Group… |
| 删除分身“工作”？ / 它在本机的登录信息和会话可以移到废纸篓，之后还能恢复；也可以留在原处，以后再导入回来。你的 Claude 账号不受影响。请先退出它，并关闭用它打开的终端。 | Delete the profile “Work”? / You can move its sign-in and chats on this Mac to the Trash and restore them later, or keep the data and import it again. Your Claude account isn’t affected. Quit the profile first, and close any Terminal windows opened with it. |
| 移到废纸篓 / 只从列表移除，保留数据 | Move to Trash / Remove from List, Keep Data |
| 已从列表移除“工作”，数据还留着。要找回，点 ⋯ → 从其他工具导入。 | Removed “Work” from the list. Its data is still on this Mac. To get it back, click ⋯ → Import from Other Tools. |

### 图标

两个错开的圆角方块，前面一个完整，后面一个在交叠处断开。App 图标、菜单栏图标和"关于"页都用它。造型是自己画的，不用 SF Symbols。

- App 图标是 `Resources/AppIcon.icon`，深灰底、白色字形，另给深色外观指定了颜色。打包时用 `actool` 编译成 `Assets.car` 和 `AppIcon.icns`，并把它生成的两个图标键写进 `Info.plist`。`actool` 读不到源文件时也返回成功，所以要检查产物。
- 菜单栏图标用代码画，18 pt 见方，模板图，左上角为原点：线宽 1.5，圆头，圆角半径 2（按线的中心算）。后面的方块中心线从 2.25 到 11.25，前面的从 6.75 到 15.75。后面方块的右边线和下边线都只画到 4.5。
- "彩色图标"打开时，用当前账号的颜色画同一个图形，其他时候是模板图。

### 桌面窗口

普通窗口，有程序坞图标和菜单栏菜单。打包时写明真实的 SDK 版本并核对，否则系统会用旧版样式显示。默认 780×540，最小 680×440，第一次居中，之后记住位置和大小（设了 `MULTIRUN_HOME` 时不记，以免写进真实的偏好设置）。关掉窗口后应用继续运行。退出时窗口立即收起，不等清理完成；新建和导入弹窗开着时也能退出，⌘Q、程序坞和注销都一样。

```
┌─────────────┬──────────────────────────────────────┐
│ ● ● ●       │ Claude                       (⋯) (＋) │
│             │ 1 个运行中                            │
│ 应用         ├──────────────────────────────────────┤
│ ▣ Claude  3 │ ┌──────────────────────────────────┐ │
│ ▣ Codex   2 │ │ ▣ 默认                  [打开] ⋯ │ │
│             │ │   未运行 · 平时使用的账号          │ │
│ Multi-run   │ ├──────────────────────────────────┤ │
│ ⚙ 设置       │ │ ▣ 工作           [退出] [切换] ⋯ │ │
│ ⓘ 关于       │ │   ● 运行中                        │ │
│             │ └──────────────────────────────────┘ │
└─────────────┴──────────────────────────────────────┘
```

**侧栏。** `NavigationSplitView` 加侧栏样式的 `List`，宽 180 到 260。Claude、Codex 用官方 App 的图标，没装时用 `app.dashed`，右边的数字是配置总数。设置用 `gearshape`，关于用 `info.circle`。再次显示窗口时停在上次的页，重新启动后回到 Claude。始终有显示和隐藏边栏的按钮：展开时在侧栏上方，收起时在标题前面。四个页面的工具栏高度相同，切换页面时布局不能跳动。

**账号页。** 标题是客户端名，副标题是"2 个运行中"或"都没有运行"。工具栏有两项，都带悬停说明：`ellipsis` 菜单（全部打开、全部退出、从其他工具导入…，不带下拉箭头）和 `plus`"新建分身"。内容是系统的 `List`，每段的行底色拼成一张卡片，边距、圆角、底色、行高和设置页的分组表单一致。不用 `Form`，是因为系统自带的拖动排序（`.onMove`）只在 `List` 里有效。没有分组的在最上面一段，不写标题；下面每个分组一段，段标题是分组名，顺序见第 6 节。空的自建分组也占一段，里面一行写"没有分身"，右边是"删除分组…"。每行：

- 左边是 36 pt 图标。非默认配置和它的副本用同一张图（官方图标加颜色圆和首字），这样和程序坞里看到的能对上；默认配置用官方图标；没装客户端时用颜色圆加首字。图标只画需要的尺寸，按客户端版本、颜色、首字缓存，不能每次刷新重画。
- 中间第一行是名称，第二行是状态：运行中（前面有绿点）、正在启动、正在退出、正在复制、未运行。默认配置后面加"平时使用的账号"。
- 右边是按钮：未运行是"打开"，运行中是"退出"和"切换"，"打开"和"切换"在同一列。启动、退出、复制过程中换成小的进度圈。最右边是 `ellipsis.circle` 菜单，内容和右键菜单相同。
- 双击一行等于点"打开"或"切换"。
- 同一段里的行可以上下拖动换位置，用系统的 `.onMove`：拖起的样子、插入线、靠边滚动、Esc 取消都由系统负责。`.onMove` 挂在每段自己的 `ForEach` 上，所以拖不到别的段，换分组要到分身设置里改。界面告诉数据层的是"放在哪一个前面"，不是序号，命令行同时改了列表也不会放错。旁白可以用行上的"上移""下移"动作。
- 能拖的行，鼠标移上去时在图标左边原有的留白里显示六个小点（两列三行，次要颜色，每个 2pt，间隔 2pt），悬停提示"拖动换位置"，移开就消失。行里的内容不为它挪位置。它只是提示，整行都能拖。感应范围是整行，包括左右留白，否则鼠标移到小点上它反而会消失。同一时间最多一行显示，换完位置就清掉。段里只有一行时不显示，面板里也不显示。对旁白隐藏。
- 双击和拖动要能共存：双击用 `simultaneousGesture`，不能抢走系统表格的按下。
- 菜单在打开时才建，内容是打开那一刻的状态，刷新列表时不去读程序坞列表这类文件。

只有默认配置时，下面显示引导：标题、说明和按钮见上面的"用词"。没装客户端时显示"没有找到 Claude.app"，不能新建和打开。

**新建分身。** 窗口内的弹窗：标题"新建 Claude 分身"，名称（自动获得焦点，提示"例如：工作"），8 个可以点的颜色圆，默认选第一个没用过的颜色，说明"创建后点"打开"，在新窗口里登录。"，按钮"取消"和"创建"。名称为空时不能点创建；重名等错误用红字显示在弹窗里，不关弹窗。

**分身设置。** 窗口内的弹窗，宽 460。标题左边放它的图标，名称和颜色改了，图标跟着变。

```
┌──────────────────────────────────────────────┐
│ ▣ “工作”的设置                                 │
│ ┌──────────────────────────────────────────┐ │
│ │ 名称                                工作 │ │
│ │ 颜色                   ● ● ● ● ● ● ● ●   │ │
│ └──────────────────────────────────────────┘ │
│ ┌──────────────────────────────────────────┐ │
│ │ 分组 ⓘ                          未分组 ⌃⌄ │ │
│ │ 随 Multi-run 打开                    ( ●) │ │
│ └──────────────────────────────────────────┘ │
│ ┌──────────────────────────────────────────┐ │
│ │ 启动器 App ⓘ                         (○ ) │ │
│ │ 启动器名称                Claude 工作  ▭ │ │
│ │ 放到程序坞                           (○ ) │ │
│ └──────────────────────────────────────────┘ │
│ ┌──────────────────────────────────────────┐ │
│ │ 数据目录    ~/.multi-run/claude-3f2a1c9d ▭ │ │   ▭ 是 folder 按钮，在访达中显示
│ │ 拷贝别名        [打开桌面端] [运行命令行]   │ │
│ └──────────────────────────────────────────┘ │
│                              [取消]  [保存]   │
└──────────────────────────────────────────────┘
```

- **取消和保存。** 改动点"保存"才生效，"取消"和 Esc 什么都不改。没有改动、或者名称为空时不能保存。打开时名称获得焦点并全选，直接输入就是改名，回车保存。
- **数据目录。** 直接写出目录，主目录写成 `~`，放不下时省略中间，悬停显示完整路径，文字可以选中拷贝。自建的是 `~/.multi-run/` 下它自己的那个目录，默认的和导入的是传给客户端的数据目录。
- **立刻执行的按钮。** 两个 `folder` 按钮和拷贝别名不等保存。拷贝后按钮上的字变成"已拷贝"，2 秒后变回，宽度不变。启动器还没生成时，它的 `folder` 按钮不能点。
- **分组。** 选择框里是未分组、默认账号、自建的分组，隔开后是"新建分组…"。选它后下面多出两行：分组名称；初始内容 ⓘ（空白、默认账号的设置、这个分身现在的设置，没有自己设置目录的导入分身不给最后一项）。保存时才创建。
- **启动器。** 关着时名称不能改。打开"放到程序坞"会同时打开启动器，关掉启动器会同时关掉"放到程序坞"。名称留空就用灰字提示的默认名，默认名跟着上面的名称变。
- **不适用的不显示。** 默认的和导入的 Codex 没有"分组"；没有终端目录的导入分身没有"运行命令行"。没装客户端时，拷贝别名的按钮不能点。
- **弹窗开着时再打开另一个分身的设置**（只能从面板里点），内容换成新的那个，原来没保存的改动不保留。
- 两个 `folder` 按钮的悬停提示相同，旁白名称要分得清：在访达中显示启动器、在访达中显示数据目录。

保存按这个顺序做：

1. 检查全部输入：分身重名、启动器和官方 App 同名、分组名重名或为空。有问题就用红字写在弹窗里，什么都不改。
2. 换分组而它正在运行时，弹出确认框"退出并更改"，取消就回到弹窗，什么都不改。
3. 一次写入各项设置，写不进去同样用红字说明。写好后关掉弹窗。
4. 更新启动器和程序坞；换分组和新建分组在后台做，进度看列表里那一行，出错用提示行说明。

报错在重新输入后消失。只是把同样的文字再写一遍不算重新输入，系统的输入框在提交后会这样做。

**从其他工具导入。** 窗口内的弹窗，打开时扫描一次。按 Claude、Codex 分段，每行是图标、名称、来源和"导入"按钮，来源写成"来自 MultiClaude""来自 Codex 多开助手""来自终端别名""来自目录 Claude-工作""之前从列表移除的"，悬停显示完整目录。导入后这一行显示"已导入"。顶部说明"只记录位置，不会移动或改动原来的数据。"没有结果时显示空状态。底部按钮"完成"，回车和 Esc 都能关掉。

**设置。** 分组表单，右侧是开关，每项下面一行说明：

| 段 | 选项 | 说明 |
| --- | --- | --- |
| 通用 | 语言 | 选择框：跟随系统、简体中文、English。重新打开 Multi-run 后生效。 |
| | 登录时启动 | 登录 Mac 后在后台启动，不打开窗口。 |
| | 退出 Multi-run 时一起退出分身 | 默认的不会退出。 |
| 分身 | 在各自窗口里登录 | 把 Claude 的登录链接交给对应的窗口。MultiClaude 运行时由它处理。 |
| | 客户端更新后重新打开 | Claude 或 Codex 更新时会关掉一些分身，更新后自动重新打开。 |
| | 每个分身一个启动器 App | 默认的也有。放在个人的"应用程序"文件夹里，可以用聚焦搜索打开，也可以固定到程序坞。 |
| 菜单栏 | 显示当前分身 | 正在使用 Claude 或 Codex 时，在图标旁显示是哪一个。 |
| | 显示运行数量 | 没有显示名称时，显示有几个在运行。 |
| | 彩色图标 | 图标使用当前分身的颜色。 |
| 更新 | 更新 Multi-run | 选择框：自动、先询问、关闭。 |
| | 当前版本 | 右侧是版本号和"检查更新…"。检查时显示进度圈，结果写在下面一行；需要手动下载时带"打开下载页"按钮；有新版本时才弹出更新窗口。 |

**关于。** App 图标、名称、版本、上面的一句话介绍，再是一段表单：支持的应用（Claude、Codex，从代码里的客户端列表生成，以后多支持一个自动出现），GitHub 仓库链接，第三方声明 MultiClaude（Apache-2.0），"查看许可"打开随应用分发的许可文件。

### 菜单栏菜单

- Multi-run：关于 Multi-run（打开窗口的"关于"页）、检查更新…、设置… ⌘,（打开窗口的"设置"页）、服务、隐藏 Multi-run ⌘H、隐藏其他 ⌥⌘H、全部显示、退出 Multi-run ⌘Q。
- 文件：新建分身… ⌘N（用当前页的客户端，在设置和关于页时用上一次的）、从其他工具导入…、关闭 ⌘W。
- 编辑：撤销、重做、剪切、拷贝、粘贴、删除、全选，都走响应链，输入框才能用这些快捷键。
- 显示：显示或隐藏边栏 ⌃⌘S、进入全屏幕 ⌃⌘F。
- 窗口：最小化 ⌘M、缩放、Multi-run（显示主窗口）、前置全部窗口。
- 帮助：Multi-run 帮助，打开 GitHub 仓库页。

从菜单里检查更新没有页面可以显示结果，所以总是弹窗给出结果。

### 菜单栏面板

手感参照 MultiClaude：无边框 `NSPanel`，`NSVisualEffectView` 背景，宽 300，点外面或按 Esc 关闭，点桌面窗口也关闭。

```
┌──────────────────────────────┐
│ （提示行，有内容才出现）        │
│ Claude          1 个运行中 ⋯ ⌄│   ⋯ 里是全部打开、全部退出
│  ● 默认                       │
│  ● 工作                运行中  │   悬停时"运行中"变成 ✕
│ Codex           2 个运行中 ⋯ ⌄│
│  ● 默认                       │
│  ● 个人                 当前   │
│ ─────────────────────────── │
│ 打开 Multi-run                │   显示桌面窗口
│ 退出 Multi-run                │
└──────────────────────────────┘
```

- 各段标题的排列一致：标题、数字、"⋯"、折叠箭头。没有可用操作的段不放"⋯"。折叠状态记在设置里。高度按内容的实际大小计算，不用固定的行高去估。
- 每行是圆形色标加首字、名称、状态。状态有"启动中""运行中""当前""退出中"，未运行时不显示。运行中的色标是实心，未运行是浅色。点一行就是打开或切换过去，然后收起面板。
- 面板紧贴菜单栏图标下方，高度跟随内容，超过屏幕时中间部分滚动。菜单栏图标还没就位时先等它就位，最多 2 秒，仍不行就放在主屏幕右上角。
- 不放应用标题，也不能新建分身，新建只在桌面窗口里做。
- 分组的顺序和窗口一致，不能拖动，空分组不显示。
- 左键和右键点菜单栏图标都是打开或收起面板。某个已知实例在最前面时，图标旁显示"Claude · 工作"，用该配置的颜色；否则显示运行数量，没有运行就只有图标。

### 分身的菜单

`⋯` 按钮、右键、面板和窗口都用同一个。只放动作，其他选项都在"分身设置"里。不适用的不显示：

1. 打开（运行中时是"切换到窗口"）、退出、登录…、在终端打开 Claude Code 或 Codex
2. 分身设置…（默认的是"设置…"）、复制分身…（默认的是"复制为分身…"）
3. 自建的是"删除分身…"，导入的是"从列表移除"，默认的两者都没有

"登录…"先留着：真实登录验证过之后，如果只靠"打开"就够用，再去掉。

从面板点"分身设置…"时打开窗口、切到它所在的页、弹出弹窗，再收起面板。先收面板的话，等着安装的更新可能抢在窗口打开之前重启。

"删除分身…"的确认框让用户选怎么处理数据：移到废纸篓，或者只从列表移除、保留数据。三个按钮都不设为默认，按回车不会误删，Esc 是取消。

### 分组说明

分组的意义要能查到，但平时不占地方：只放一个 `info.circle` 图标按钮，鼠标移上去才显示说明，点一下也用小气泡显示同样的内容，免得点了没反应。列表里自建分组和"默认账号"的段标题旁有一个，分身设置里"分组"旁有一个：

- Claude：共用：CLAUDE.md、记忆、skills、插件和设置，Claude Code 的会话历史，终端里 Claude Code 的登录。/ 仍然分开：桌面端的登录和聊天。/ 退出分组就恢复自己原来的。
- Codex：共用：AGENTS.md、规则、prompts，自己装的技能。/ 仍然分开：登录、会话、记忆、config.toml、插件。/ 退出分组就恢复自己原来的。

斜线处换行。启动器和初始内容旁的 ⓘ 用同一个控件，文案见上面的"语言"。

### 提示

- 面板和窗口都显示。窗口里在内容上方，不随内容滚动。相同的文字只显示一条。登录进行中的提示带"完成"按钮。
- 用户发起的操作失败、完成后有结果要说明，或登录链接需要用户处理时，面板和窗口都没开着就打开窗口。这时应用不在最前面，就只把窗口排到前面，不激活应用，不抢键盘焦点。后台刷新产生的提示不主动弹出。
- 关掉的提示，只要问题还在持续就不再出现，中间做了别的操作也一样；问题消失后再次发生，要重新显示。问题已经解决的提示要自动消失。

### 确认框

面板开着时单独居中显示，否则桌面窗口在屏幕上就附在它上面；窗口上已经有弹窗时附在弹窗上，附在窗口上会一直排队、看不见。不能看它是不是主窗口：在后台的窗口上点右键不会激活应用，这时它不是主窗口。要在收起面板之前判断。

### 在终端打开

运行完 `claude` 或 `codex` 后，提示"要继续使用这个账号，请从 Multi-run 重新打开"并结束，不再进入普通 shell。普通 shell 会重新加载用户的配置文件，可能换成别的账号。非默认配置运行前要清掉会改变账号的变量：`CLAUDE_CONFIG_DIR`、`CLAUDE_CODE_OAUTH_TOKEN`、`ANTHROPIC_API_KEY`、`ANTHROPIC_AUTH_TOKEN`、`ANTHROPIC_BASE_URL`、`CLAUDE_CODE_USE_BEDROCK`、`CLAUDE_CODE_USE_VERTEX`、`CLAUDE_CODE_USE_FOUNDRY`、`CODEX_HOME`、`CODEX_SQLITE_HOME`、`CODEX_ELECTRON_USER_DATA_PATH`、`CODEX_API_KEY`、`CODEX_ACCESS_TOKEN`、`OPENAI_API_KEY`、`OPENAI_BASE_URL`。默认配置等同于用户自己在终端里输入命令，不清任何变量。`PATH` 里没有 `codex` 时，用官方 App 自带的 `Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex`。

调色板 8 色，取自 MultiClaude：橙 `#D97757`、蓝、绿、紫、粉、青、黄、石墨。

## 16. 命令行

```
multirun list [--json]                       序号、名称、颜色、状态、分组和 ID
multirun add <claude|codex> <名称>
multirun open <分身>… | --all [claude|codex]
multirun quit <分身>… | --all [claude|codex]
multirun login <分身>
multirun rename <分身> <新名称>
multirun color <分身> <颜色>
multirun move <分身> <up|down|序号>
multirun duplicate <分身> <新名称> [--quit] [--with-history]
multirun remove <分身>
multirun delete <分身> [--yes]
multirun group list
multirun group set <分身> <分组|default|none>
multirun group create <claude|codex> <名称> [--from default|<分身>]
multirun group delete <claude|codex> <名称> [--yes]
multirun code <分身> [参数…]                 在当前终端运行 claude 或 codex
multirun env <分身>                          输出可以 eval 的 export 语句
multirun path <分身> [--home]
multirun update [--check]
multirun version
```

- `<分身>` 依次按这几种方式匹配，前一种有结果就不看后一种：`codex/工作` 这样的全名、名称、序号、名称的开头、ID 的开头。都不区分大小写。同一种方式匹配到多个才算有歧义，报错并列出候选。纯数字不按 ID 的开头匹配，否则序号超出范围时会选中一个毫不相干的配置。`remove`、`delete` 不接受名称或 ID 的开头，只认全名、名称、序号和完整 ID，否则同一条命令执行两次，第二次会选到名称相近的另一个。`delete` 带 `--yes` 时没有确认这一步，也不接受序号：删掉一个后，后面的序号会前移。默认配置写作 `claude/default`、`codex/default`。颜色用中文名或英文名。
- 会改动配置的命令，执行后打印做了什么和实际选中的配置全名；`duplicate`、`group create --from` 也写明来源。`delete` 的确认提示也写全名，因为 Claude 和 Codex 可以有同名的配置。`quit --all` 只列出确实退出的配置。`open` 只打印 pid，方便脚本使用。
- 分组可以写 `group list` 打印的 `codex/团队`，或名称、名称的开头、ID 的开头；`group delete` 不接受开头。
- 序号就是 `list` 的第一列，顺序和界面一致，见第 6 节。`move` 的序号也用它，只能移到同一组的范围内，超出时报出可用的序号。
- 简写和 MultiClaude 相同：`ls`、`new`、`close`、`signin`、`dup`、`rm`、`mv`、`upgrade`。`help` 打印用法。
- `open` 等到识别出进程后打印 pid，20 秒超时返回非零。`--json` 另外给出 pid、数据目录、设置目录，以及实际使用的官方 App 路径和 bundle id。
- 命令行和应用共用列表和锁，应用最多 2 秒后显示命令行做的修改。
- `duplicate` 遇到来源正在运行时，没带 `--quit` 就报错。`delete` 没带 `--yes` 时在终端里确认，不是终端就报错。
- 环境清洗按子命令进行：会启动客户端的命令照第 8 节清洗；`code` 以用户当前的环境为基础，去掉第 15 节列出的账号变量，再加上该配置的变量，默认配置不去也不加；`env` 只输出对账号变量的 `unset` 和该配置的 `export`，不输出其他变量。`code` 用 `exec` 替换自己，退出码就是客户端的。
- `login`、`update` 在应用运行时按第 13 节交给应用处理。应用没在运行时：`login` 只在没有其他 Claude 实例时继续，否则请用户先打开 Multi-run；`update` 自己完成。任何命令都不会启动应用。`update --check` 只查询，总是由命令行自己完成并打印结果，不改动更新记录；没能查成时返回非零，包括没有公钥。

## 17. 开发和测试开关

只从环境变量读取，不出现在界面和帮助里：

- `MULTIRUN_HOME=<目录>`：所有位置都移到这个目录下，互不影响真实环境：`support`、`profiles`、`Applications`、`Logs`，以及代替用户主目录的 `user`。默认账号、导入扫描都从 `user` 下找。第 1 节第 6 条列出的系统操作换成假实现，每次调用往 `system-calls.jsonl` 写一行。
- `MULTIRUN_CLAUDE_APP`、`MULTIRUN_CODEX_APP`：改用指定的 App，bundle id 从它的 Info.plist 读取。测试用自制的假客户端代替。设了 `MULTIRUN_CLAUDE_APP` 时，完全不改动 `claude://` 的处理程序，既不接手也不归还。
- `MULTIRUN_UPDATE_FEED`、`MULTIRUN_UPDATE_KEY`：改用指定的更新地址和公钥，只在同时设了 `MULTIRUN_HOME`、并且要替换的应用位于该目录下时有效。
- `MULTIRUN_LANGUAGE=zh-Hans|en`：只在同时设了 `MULTIRUN_HOME` 时有效，指定界面和命令行的语言，优先于设置里选的。没设时，隔离环境默认用简体中文。
- `MULTIRUN_QUIET=1`：只在同时设了 `MULTIRUN_HOME` 时有效。不显示程序坞图标，启动时不打开窗口；要求显示窗口时照常显示。端到端脚本用它，免得测试时不停弹窗口。

界面截图由测试生成，产品里不留截图的代码：`MULTIRUN_SNAPSHOTS=<目录> scripts/test.sh --filter InterfaceSnapshotTests` 用演示数据打开真实的窗口和面板，用 ScreenCaptureKit 截自己的窗口，明暗各一张。窗口排在所有窗口后面，不激活应用，不读写任何配置。没设这个变量时跳过。
