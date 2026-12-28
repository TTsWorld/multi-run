# Multi-run

English | [简体中文](README.zh-CN.md)

Run several profiles of the same app, each with its own account.

Multi-run is a Mac app that keeps two or more accounts of the same app open side by side, so you don’t have to sign out of one to use another. It’s for people who use a work account and a personal account on one Mac.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/main-en-dark.png">
  <img alt="The Multi-run window, with a work profile and a personal profile of Claude running at the same time" src="docs/images/main-en-light.png" width="820">
</picture>

## Supported apps

| App | Official app you need |
| --- | --- |
| Claude Desktop | Claude.app |
| Codex | ChatGPT.app |

## Features

- **Separate accounts.** Each profile has its own sign-in, chats, and settings.
- **Its own copy of the app.** Every profile except Default opens from its own copy, with a colored badge on the icon.
- **One window.** You do everything in the Multi-run window, and a small menu bar panel gets you to a profile quickly.
- **Groups.** Profiles of one app can share instructions, skills, and similar settings.
- **Launchers.** Open a profile from Spotlight or the Dock.
- **Command line.** The `multirun` tool ships inside the app.

## Get started

### Install

Multi-run requires macOS 14 or later.

This is a preview. The download is not signed with an Apple Developer ID and not notarized, so macOS blocks it the first time you open it.

1. Download `MultiRun-<version>.zip` from the [Releases page](https://github.com/TTsWorld/multi-run/releases) and unzip it.
2. Move `MultiRun.app` to your Applications folder.
3. Open it. macOS shows a warning and does not open the app. Close the warning.
4. Open System Settings > Privacy & Security and scroll down to Security. Next to the message about Multi-run, click **Open Anyway** (newer macOS versions show **Open** first, then **Open Anyway**) and enter your login password. The button stays for about an hour after step 3.

From then on it opens like any other app. If you would rather not allow an unsigned app, [build it from source](docs/guide.md#build-from-source).

### Create your first profile

1. Choose an app in the sidebar, click ＋ in the toolbar, name the profile, and click Create.
2. Click Open and sign in in the new window.

The entry called Default is the official app itself, with the account you already use.

## Good to know

- Profiles are not a security sandbox: they all run as the same macOS user.
- Multi-run doesn’t switch accounts for you or combine their limits. Use each account within the terms of its own service.
- The preview doesn’t check for updates or update itself. Download newer versions from the Releases page.

## Learn more

- [Guide](docs/guide.md): profiles and groups in detail, what Multi-run changes on your Mac, the command line, data and privacy, notes for each app
- [Changelog](CHANGELOG.md)
- [Design](docs/design.md) (in Chinese)

## Contributing

Issues are welcome. Please open an issue before a pull request. There is one maintainer and no promised response time.

## License

[Apache License 2.0](LICENSE).
