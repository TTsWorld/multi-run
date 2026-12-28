# MultiRun

[English](README.md) | 简体中文

同一个应用，开多个分身，各登各的账号。

MultiRun 是一个 macOS 应用，让同一个应用的两个以上账号同时开着，不用退出一个再登另一个。适合在一台 Mac 上同时用工作账号和个人账号的人。

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/main-zh-dark.png">
  <img alt="MultiRun 的窗口，“工作”和“个人”两个 Claude 分身同时在运行" src="docs/images/main-zh-light.png" width="820">
</picture>

## 支持的应用

| 应用 | 需要先装好的官方客户端 |
| --- | --- |
| Claude Desktop | Claude.app |
| Codex | ChatGPT.app |

## 功能

- **账号分开。** 每个分身有独立的登录、会话和设置。
- **各有一份 App 副本。** 除默认的以外，每个分身从自己的副本打开，图标上带颜色标记。
- **一个窗口。** 所有操作都在 MultiRun 的窗口里，菜单栏另有一个小面板当快捷入口。
- **分组。** 同一应用的几个分身可以共用一套指令、技能等设置。
- **启动器。** 从聚焦搜索或程序坞打开分身。
- **命令行。** `multirun` 随 App 提供。

## 开始使用

### 安装

需要 macOS 14 或更新版本。

目前是预览版。安装包没有用 Apple 开发者证书签名，也没有公证，所以第一次打开时 macOS 会拦下它。

1. 到 [Releases 页面](https://github.com/TTsWorld/multi-run/releases)下载 `MultiRun-<版本>.zip` 并解压。
2. 把 `MultiRun.app` 移到“应用程序”文件夹。
3. 打开它。macOS 会弹出警告，不会打开应用。关掉警告。
4. 打开“系统设置”>“隐私与安全”，向下滚动到“安全性”。在提到 MultiRun 的那条消息旁点“仍要打开”（较新的 macOS 先显示“打开”，再显示“仍要打开”），然后输入登录密码。这个按钮在第 3 步之后大约一小时内可用。

之后它就和普通应用一样打开。如果不想放行未签名的应用，可以[从源码构建](docs/guide.zh-CN.md#从源码构建)。

### 新建第一个分身

1. 在侧栏选一个应用，点工具栏的 ＋，填好名称，点“创建”。
2. 点“打开”，在新窗口里登录。

“默认”那一项就是官方 App 本身，用你原有的账号。

## 须知

- 分身之间没有安全隔离：都以同一个 macOS 用户运行，不是沙盒。
- MultiRun 不会替你切换账号，也不会合并额度。每个账号都要遵守所属服务的条款。
- 预览版不会检查更新，也不会自动更新，新版本请到 Releases 页面下载。
- 想把分身留在程序坞，打开它设置里的“放到程序坞”。不要直接固定正在运行的图标：MultiRun 没在运行时，从那里打开的是默认账号。
- 只删除 MultiRun，分身的登录和会话还会留在 `~/.multi-run`。想一起删掉，先在 MultiRun 里删除分身和分组并退出，再删 App、清空废纸篓。

## 更多

- [使用指南](docs/guide.zh-CN.md)：分身和分组的细节、MultiRun 在你的 Mac 上改了什么、命令行、数据和隐私、各应用的说明
- [更新日志](CHANGELOG.md)（英文）

## 参与

欢迎提 issue。提 PR 前请先开 issue 讨论。只有一个人维护，不保证回复时间。

## 许可证

[Apache License 2.0](LICENSE)。
