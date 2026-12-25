# Multi-run

English | [简体中文](README.zh-CN.md)

Run several profiles of the same app, each with its own account. Claude Desktop and Codex are supported today.

Multi-run is a Mac app. You do everything in its window, and a small menu bar panel gets you to a profile quickly. Each profile has its own sign-in, chats, and settings, plus its own copy of the app with a colored badge.

It requires macOS 14 or later and the official app you want to run.

Unofficial: not affiliated with or endorsed by Anthropic or OpenAI.

## Status

There is no release yet, so you have to build Multi-run yourself. The repository doesn’t include an update key, so an app built from it never checks for updates. Signing in to real accounts through Multi-run hasn’t been tested yet.

## Who it’s for

People who use a work account and a personal account on one Mac.

Use each account within the terms of its own service. OpenAI also limits how many paid personal accounts can be used on one device; its [help article](https://help.openai.com/en/articles/20001559-understanding-card-and-device-limits-in-chatgpt) doesn’t give the number.

## Install and use

You need Xcode at `/Applications/Xcode.app`. The project has been built with Xcode 27.3.

```sh
git clone https://github.com/TTsWorld/multi-run.git
cd multi-run
scripts/test.sh -j 3
scripts/build-app.sh
```

The app is written to `build/MultiRun.app`. Drag it to Applications and open it. It is signed ad hoc and built for your Mac’s processor. Packaging compiles the icon with `actool`, which comes with Xcode.

Choose Claude or Codex in the sidebar, click ＋ in the toolbar to create a profile, then click Open and sign in in the new window. The entry called Default is the official app itself, with the account you already use.

The ⋯ menu on each row (or a right-click) holds the actions: open, quit, sign in, open in Terminal, duplicate, and delete. Everything you can change about a profile is in “Profile Settings…”: its name and color, its group, whether it opens with Multi-run, its launcher app and Dock icon, its data folder, and shell aliases for it. Drag rows to reorder them within their group.

Deleting a profile asks what to do with its data: move it to the Trash, or only remove the profile from the list and keep the data.

Profiles of one app can be put in a group so that they share instructions, skills, and similar settings: change them once and every member sees it, while desktop sign-ins stay separate. Hold the pointer over the ⓘ next to a group name to see exactly what is shared.

Already using another tool? “Import from Other Tools…” looks for existing profiles only when you ask. Profiles you removed from the list can be brought back from the same place.

Clicking the menu bar icon opens a panel that lists your profiles; click one to open it or switch to it. Closing the window leaves Multi-run running, and the Dock icon brings the window back.

To open profiles from Spotlight or the Dock, give them launcher apps: turn on “Launcher app for each profile” in Settings for all of them, or turn on the launcher for just one in its profile settings.

Multi-run is available in English and Simplified Chinese. It follows your system language unless you choose one in Settings → General → Language. The change takes effect after you reopen Multi-run, which leaves your profiles running. The command line tool uses the same language.

## What it does to the official apps

- Your installed official app isn’t changed. Every profile except Default opens from a copy that Multi-run makes on your Mac.
- The copy gets its own name, such as “Claude Work”, and a custom Finder icon: the official icon with a colored circle and an initial. Multi-run changes nothing inside the copy’s `Contents` folder, which holds `Info.plist` and the code signature.
- If the copy can’t be made, the profile opens from the installed official app instead, still with its own data folder.
- When the installed official app is newer than a copy, Multi-run replaces the copy the next time you open that profile.
- While Multi-run is running and you have a Claude profile, it becomes your Mac’s handler for `claude://` links, so that sign-ins reach the right window. It hands them back when it quits normally; after a crash or a force quit, that only happens once Multi-run has been opened again. You can turn this off in Settings → Profiles → Sign in within each window.

## Command line

The tool ships inside the app, and Multi-run never edits your shell configuration. If `/usr/local/bin` is on your PATH and writable, one link is enough:

```sh
ln -s /Applications/MultiRun.app/Contents/Helpers/multirun /usr/local/bin/multirun
```

Other command line tools are also called `multirun`. This project isn’t related to them. If you already have one, the names clash, so give the link a different name.

Common commands:

```sh
multirun add codex Work
multirun open codex/Work
multirun list
multirun list --json
multirun code codex/Work exec --json 'Review this project'
multirun update --check
```

`multirun help` (or `--help`) lists every command.

**Naming a profile.** A selector is matched against the full name, the name, the list number, a name prefix, and an ID prefix, in that order, ignoring case. If one step matches more than one profile, the candidates are listed. A plain number is never treated as an ID prefix. `remove` and `delete` don’t accept prefixes, only a full name, name, number, or full ID, and `delete --yes` doesn’t accept a number either. Commands that change a profile print the full name of the one they picked, and `duplicate` and `group create --from` also print the source. The default ones are written `claude/default` and `codex/default`.

**Lists and groups.** `list` shows the number, name, color, state, group, and ID in the same order as the app: Claude first, and within each app the ungrouped profiles, then the default account group, then your groups in the order you created them. `move` uses those numbers and only moves a profile within its own group. A group can be written as `codex/Team`, as its name, or as a name or ID prefix; `group delete` doesn’t accept prefixes. Colors can be given by their English or Chinese names.

**Quitting.** After the app quits, `quit` waits up to 10 more seconds for its folders to be released, and still succeeds if they aren’t. `quit --all` lists only the profiles that actually quit.

Short forms: `ls`, `new`, `close`, `signin`, `dup`, `rm`, `mv`, and `upgrade` stand for `list`, `add`, `quit`, `login`, `duplicate`, `remove`, `move`, and `update`.

`code` keeps your current terminal environment, except that for any profile other than the default it first clears the account variables and then points them at the profile’s folders. `env` prints only the `unset` and `export` lines for those variables. No command starts Multi-run. While the app is running, `login` and `update` are handed to it through a local notification that it replies to. `update --check` only checks, always runs in the command line tool, and doesn’t change the update record; a failed update exits with a nonzero status.

## Data and privacy

- Profiles and groups you create are in `~/.multi-run/`. Folder names come from IDs, so renaming never moves data.
- The list, settings, locks, app copies, and update backups are in `~/Library/Application Support/MultiRun/`.
- Launchers are in `~/Applications/Multi-run/`, and the log is `~/Library/Logs/MultiRun.log`. When an update is rolled back, that is recorded either in this log or in `~/Library/Application Support/MultiRun/update-recovery.log`.

Deleting a profile and choosing Move to Trash puts its data in the Trash. Removing it from the list keeps the data, and you can import it again. Multi-run can’t delete imported profiles; it only removes them from the list. If the list or settings file is damaged, Multi-run keeps the original and asks you to fix it rather than overwriting it with nothing.

Duplicating a Claude profile copies its data folder, including the desktop app’s sign-in, so both desktop apps start out signed in to the same account. The Claude Code credentials file (`.credentials.json`) is left out.

Duplicating a Codex profile doesn’t copy its sign-in, but it does copy `config.toml`, so any provider or MCP keys written in that file go along.

The logs don’t record link parameters, credentials, or conversations. Automatic updates connect to GitHub.

## Permissions

Passing Claude sign-in links to the right window needs the Automation permission. If it hasn’t been granted, Multi-run tells you how to allow it in System Settings.

## Releasing

First generate a private key outside the repository. The script writes the public key into the resources; never commit the private key.

```sh
scripts/update-key.sh /path/outside/the/repo/update-private.key
UPDATE_PRIVATE_KEY=/path/outside/the/repo/update-private.key scripts/release.sh 1.0.0 --local
```

`--local` signs ad hoc, for testing on your own Mac. For a public release, leave it out and provide `SIGN_IDENTITY` together with either `NOTARY_PROFILE` or `NOTARY_KEY`, `NOTARY_KEY_ID`, and `NOTARY_ISSUER`. The script builds a universal app, signs and notarizes it, and produces a zip, its Ed25519 signature, and a DMG. It doesn’t upload anything. A build without an embedded public key never checks for updates and only offers the download page.

## Known limitations

- The real path of a Codex home can be at most 60 bytes.
- Duplicating a Codex profile doesn’t copy its sign-in, and copying chat history requires quitting it first.
- Sign in to Codex profiles one at a time.
- Multi-run never takes over `codex://` links, and leaves `claude://` links to MultiClaude while that is running.
- Some imported Claude profiles have no Terminal folder of their own.
- The browser extension connects to whichever profile started last. If you delete that profile, open any other one to restore the connection.

Official signing and notarization have to be verified on a real system. `scripts/e2e.sh` is run by hand with temporary stand-in apps and made-up data; it doesn’t test signing in to real accounts. The build and release scripts print their messages in Chinese.

## Contributing

Issues are welcome. Please open an issue before a pull request. There is one maintainer and no promised response time.

The design and development rules are in [docs/design.md](docs/design.md) (in Chinese).

## License

[Apache License 2.0](LICENSE). Parts of the code are adapted from [MultiClaude](https://github.com/QuentinCar0n/multiclaude); see [NOTICE](NOTICE). Third-party notices ship with the app; see [ThirdPartyNotices](ThirdPartyNotices).
