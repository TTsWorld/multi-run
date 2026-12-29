# MultiRun guide

[README](../README.md) | [简体中文](guide.zh-CN.md)

The details behind the [README](../README.md). To install MultiRun and create your first profile, start there.

## Profiles

A profile is one account of one app.

- **Actions.** The ⋯ menu on each row (or a right-click) holds the actions: open, quit, open in Terminal, duplicate, and delete.
- **Settings.** Everything you can change about a profile is in “Profile Settings…”: its name and color, its group, whether it opens with MultiRun, and its launcher app and Dock icon. It also shows, read-only, the home folder and data folder the client actually uses, the provider set in its configuration files, and whether it’s running.
- **Order.** Drag rows to reorder them within their group.
- **Deleting.** Deleting a profile asks what to do with its data: move it to the Trash, or only remove the profile from the list and keep the data. If you keep the data, you can import the profile again. MultiRun can’t delete imported profiles; it only removes them from the list.
- **Duplicating.** What is copied depends on the app. See [Notes for each app](#notes-for-each-app).
- **Importing.** “Import from Other Tools…” looks for terminal aliases and Claude profile folders only when you ask. Profiles you removed from the list can be brought back from the same place.

## Groups

Change a shared item once and every member of the group sees it.

| | Shared in a group | Still separate |
| --- | --- | --- |
| Claude | `CLAUDE.md`, memory, skills, plugins, agents, commands, settings (`.claude.json` included), Claude Code session history, and the Claude Code sign-in in Terminal | Desktop sign-ins and chats |
| Codex | `AGENTS.md`, `AGENTS.override.md`, rules, prompts, and skills you installed | Sign-ins, sessions, memory, `config.toml`, plugins |

- Nothing is shared unless you put profiles in a group. The one exception is an imported Claude profile with no Terminal folder of its own: it uses your default one.
- Hold the pointer over the ⓘ next to a group name for a summary of what is shared.

## Menu bar, launchers, and language

- **Menu bar.** Click a profile in the menu bar panel to open it or switch to it. Closing the window leaves MultiRun running, and the Dock icon brings the window back.
- **Launchers.** Turn on “Launcher app for each profile” in Settings to give every profile a launcher app, or turn on the launcher for just one in its profile settings.
- **Language.** MultiRun is available in English and Simplified Chinese. It follows your system language unless you choose one in Settings → General → Language. The change takes effect after you reopen MultiRun, which leaves your profiles running. The command line tool uses the same language.

## What MultiRun does to the official apps

- Your installed official app isn’t changed. The copies that profiles open from are made by MultiRun on your Mac.
- A copy gets its own name, such as “Claude Work”, and a custom Finder icon: the official icon with a colored circle and an initial. MultiRun changes nothing inside the copy’s `Contents` folder, which holds `Info.plist` and the code signature.
- If the copy can’t be made, the profile opens from the installed official app instead, still with its own data folder.
- When the installed official app is newer than a copy, MultiRun replaces the copy the next time you open that profile.
- While MultiRun is running, if an update within a profile restarts its app copy, MultiRun reopens the same profile.

## Notes for each app

### Claude Desktop

- **Sign-in links.** While MultiRun is running and you have a Claude profile, it takes over `claude://` links from the official Claude app, so that sign-ins reach the right window. Other registered handlers are left in place. It hands them back when it quits normally; after a crash or a force quit, that only happens once MultiRun has been opened again. You can turn this off in Settings → Profiles → Sign in within each window.
- **Permission.** Passing Claude sign-in links to the right window needs the Automation permission. If it hasn’t been granted, MultiRun tells you how to allow it in System Settings.
- **Duplicating.** Duplicating a Claude profile copies its data folder, including the desktop app’s sign-in, so both desktop apps start out signed in to the same account. The Claude Code credentials file (`.credentials.json`) is left out.

### Codex

- Codex is part of the ChatGPT desktop app, so the copy a Codex profile opens is a copy of ChatGPT.app. Each Codex profile has its own data folder and `CODEX_HOME`.
- Sign in to Codex profiles one at a time.
- **Duplicating.** Duplicating a Codex profile doesn’t copy its sign-in, but it does copy `config.toml`, so any provider or MCP keys written in that file go along. Copying chat history requires quitting the profile first.
- The real path of a Codex home can be at most 60 bytes.
- MultiRun never takes over `codex://` links.
- Codex by default keeps MCP server sign-ins in the keychain under the server’s name and URL, so two profiles that set up the same server share that sign-in.
- OpenAI limits how many paid personal accounts can be used on one device; its [help article](https://help.openai.com/en/articles/20001559-understanding-card-and-device-limits-in-chatgpt) doesn’t give the number.

## Command line

MultiRun never edits your shell configuration. If `/usr/local/bin` is on your PATH and writable, one link is enough:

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

`multirun help` (or `--help`) lists every command. In the preview, `multirun update` and `multirun update --check` only report that they can’t check for updates and exit with a nonzero status.

### Naming a profile

- A selector is matched against the full name, the name, the list number, a name prefix, and an ID prefix, in that order, ignoring case.
- If one step matches more than one profile, the candidates are listed.
- A plain number is never treated as an ID prefix.
- `remove` and `delete` don’t accept prefixes, only a full name, name, number, or full ID, and `delete --yes` doesn’t accept a number either.
- Commands that change a profile print the full name of the one they picked, and `duplicate` and `group create --from` also print the source.
- The default ones are written `claude/default` and `codex/default`.

### Lists and groups

- `list` shows the number, name, color, state, group, and ID in the same order as the app: Claude first, and within each app the ungrouped profiles, then the default account group, then your groups in the order you created them.
- `move` uses those numbers and only moves a profile within its own group.
- A group can be written as `codex/Team`, as its name, or as a name or ID prefix; `group delete` doesn’t accept prefixes.
- Colors can be given by their English or Chinese names.

### Quitting

- After the app quits, `quit` waits up to 10 more seconds for its folders to be released, and still succeeds if they aren’t.
- `quit --all` lists only the profiles that actually quit.

### Short forms

| Short form | Command |
| --- | --- |
| `ls` | `list` |
| `new` | `add` |
| `close` | `quit` |
| `dup` | `duplicate` |
| `rm` | `remove` |
| `mv` | `move` |
| `upgrade` | `update` |

### Environment and the running app

- `code` keeps your current terminal environment, except that for any profile other than the default it first clears the account variables and then points them at the profile’s folders.
- `env` prints only the `unset` and `export` lines for those variables.
- No command starts MultiRun. While the app is running, `update` is handed to it through a local notification that it replies to.
- `update --check` only checks, always runs in the command line tool, and doesn’t change the update record; a failed update exits with a nonzero status.

## Data and privacy

- Profiles and groups you create are in `~/.multi-run/`. Folder names come from IDs, so renaming never moves data.
- The list, settings, locks, app copies, and update backups are in `~/Library/Application Support/MultiRun/`.
- Launchers are in `~/Applications/MultiRun/`, and the log is `~/Library/Logs/MultiRun.log`. When an update is rolled back, that is recorded either in this log or in `~/Library/Application Support/MultiRun/update-recovery.log`.
- The logs don’t record link parameters, credentials, or conversations.
- Automatic updates connect to GitHub.
- If the list or settings file is damaged, MultiRun keeps the original and asks you to fix it rather than overwriting it with nothing.

## Known limitations

- The browser extension connects to whichever profile started last. If you delete that profile, open any other one to restore the connection.
- Official signing and notarization have to be verified on a real system.
- Acceptance checks use isolated data and never sign in to real accounts. The real-client checks require the installed desktop clients.
- The build and release scripts print their messages in Chinese.

Limits that belong to one app are under [Notes for each app](#notes-for-each-app).

## Build from source

You need Xcode at `/Applications/Xcode.app`. The project has been built with Xcode 27.3.

```sh
git clone https://github.com/TTsWorld/multi-run.git
cd multi-run
scripts/test.sh -j 3
scripts/build-app.sh
```

The app is written to `build/MultiRun.app`. Drag it to Applications and open it. It is signed ad hoc and built for your Mac’s processor. Packaging compiles the icon with `actool`, which comes with Xcode.

The repository doesn’t include an update key, so an app built from it never checks for updates.

### Acceptance checks

| Command | Checks |
| --- | --- |
| `scripts/accept.sh` | Fresh build, unit tests, signed update, rollback and background focus |
| `scripts/accept.sh --ui` | Also runs the stand-in clients, real window interactions and update with a window open |
| `scripts/accept.sh --real` | Also checks the installed real clients and user data isolation without signing in |

Combine `--ui --real` before releasing. Both flags can open windows and launch clients, so ask the person using the Mac first. Use `--only build` or `--only window:menus` to run selected steps and their required builds. Repeat `--only` to select multiple steps. Logs are in `build/accept/`.

## Releasing

First generate a private key outside the repository. The script writes the public key into the resources; never commit the private key.

```sh
scripts/update-key.sh /path/outside/the/repo/update-private.key
UPDATE_PRIVATE_KEY=/path/outside/the/repo/update-private.key scripts/release.sh 1.0.1 --local
```

- `--local` signs ad hoc, for testing on your own Mac and for the preview.
- The preview carries no update key: build it with `scripts/release.sh 1.0.1 --local --no-update-key`, with no `Resources/update-public-key.txt` present. That produces a zip and a DMG without a signature file.
- For a signed public release, leave both flags out and provide `SIGN_IDENTITY` together with either `NOTARY_PROFILE` or `NOTARY_KEY`, `NOTARY_KEY_ID`, and `NOTARY_ISSUER`. The script builds a universal app, signs and notarizes it, and produces a zip, its Ed25519 signature, and a DMG.
- The script doesn’t upload anything.
- A build without an embedded public key never checks for updates and only offers the download page.
