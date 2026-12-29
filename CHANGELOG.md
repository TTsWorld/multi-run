# Changelog

## 1.0.3 (preview)

- Fixed: after Claude or Codex updated itself inside a profile, it came back as the default profile, or not at all if the default one was already open. MultiRun now reopens the profile you updated. Keep MultiRun running while you update.
- Fixed: when several profiles opened at once, a Codex profile could be running without showing a window. MultiRun now waits for each Codex window, up to ten seconds, before opening the next profile.

## 1.0.2 (preview)

- Fixed: a Claude group started from existing settings still pointed at the original plugin folders, so changing plugins in the group could change the originals. Groups made with earlier versions aren’t corrected: start a new one from the default account’s settings. Session history stays in the old group.
- Deleting a group now says what else goes to the Trash: Claude Code session history and memory, or Codex skills.

## 1.0.1 (preview)

- The app is now called MultiRun, without the hyphen. Your profiles, their data and the `multirun` command are unchanged.
- Launchers moved from `~/Applications/Multi-run` to `~/Applications/MultiRun`. If you used launchers in 1.0.0, delete the old folder, and turn “Keep in Dock” off and on again for profiles you kept in the Dock.
- Fixed: a profile’s icon could disappear from the Dock after its launcher was updated.

## 1.0.0 (preview)

The first downloadable build. What MultiRun does and how to install it are in the [README](README.md).

Specific to this build:

- Settings still shows the update options (“Update MultiRun”: Automatic, Ask first, Off), but they have no effect.
- It has only been opened on an Apple silicon Mac running macOS 27. Intel Macs and macOS 14 to 26 are untested.
