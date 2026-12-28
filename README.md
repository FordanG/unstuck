# Unstuck

A small Mac menu bar app that finds stuck processes, shows what is slowing your Mac down, and clears caches and old worktrees safely. Free and open source, with no tracking, no network access and no dependencies.

It never stops or deletes anything by itself. Made by [Vendrato](https://vendrato.com/open-source/#unstuck).

| Stuck | Apps | Storage |
|---|---|---|
| ![The Stuck section, listing leftover jobs and a stalled render](docs/stuck.png) | ![The Apps section, listing apps by memory and processor use](docs/apps.png) | ![The Storage section, listing caches with checkboxes](docs/storage.png) |

## What it does

**Stuck** lists these, and stops them when you click:

| | Listed when |
|---|---|
| Leftover job | A command-line job whose parent has closed and that is idle for 5 minutes, or at once if it is over an hour old and has barely run |
| Stalled render | Blender without a window, ffmpeg and similar have done no work for 3 minutes |
| Frozen app | macOS has marked it as not responding for 10 seconds |
| Stale Node session | A Node, Bun or Deno session has been open for over 6 hours and hardly used, even if something still holds it open. MCP and language servers are left out |
| Paused job | It has been suspended for 5 minutes |
| Idle simulator | An iOS simulator has been on for 10 minutes with none of your apps open |

Working jobs, waiting queues and file copies are shown separately, so you know what to leave alone. The menu bar icon shows three bars in line, and one slips out when something is stuck.

**Apps** shows the heaviest apps and tools with their helpers added up, by memory or processor. Each has a button to quit or stop it. Apps can still ask you to save, and force quitting is a separate step. Tools with several copies running, such as Node or Claude Code sessions, can be stopped one at a time. Finder can be closed and reopened. Only macOS's own services have no button.

Apps you are not using move to the top, and Unstuck can send you an alert about them. An app counts as unused when it has not been in front for two hours (one when memory is tight), does almost nothing and holds over 300 MB. Tools count when they have done no work for that long. Time away from the Mac is not counted for apps. Music, calls and exports that keep the Mac awake count as use. Menu bar apps, Claude, queues, file copies and MCP servers are never suggested. You get at most one alert an hour, and you can turn alerts off or tell Unstuck to never suggest an app again.

You can also slow an app down so that other work goes first. Slowing down can be undone, and is undone when Unstuck quits. There is no "free up memory" button, because macOS manages memory itself and those buttons mostly make it do the work twice.

**Storage** measures app caches, developer caches and old logs. Caches that are known to be rebuilt are ticked for you. The rest is your choice, and nothing is deleted until you confirm.

It also lists git worktrees and simulators with their size and last use. These are never ticked for you. A worktree can only be removed when it has no uncommitted changes, no unpushed commits and no ignored files that exist nowhere else, such as a lone `.env`. Otherwise it says what is still in it.

## Safety

- A process is checked by ID and start time right before it is stopped, so a reused ID is never hit. It is asked to quit first. Force stop is a separate step.
- Processes of macOS and other users are never stopped. Claude is never listed as stuck or unused, so that coding sessions are not cut off. You can still stop a session yourself in Apps, after confirming.
- Only a fixed set of cache folders in your home folder can be emptied, and links are never followed.
- A cache that any program has open is locked. This is checked again right before clearing.
- Clearing shows what is being deleted and how far it is, and you can stop it at any point.
- Folders that look like caches but hold more are left out, such as JetBrains and Android Studio (edit history) and Poetry (Python environments).
- Worktrees are removed by git and simulators by Xcode's own tool, after checking again. A worktree's branch stays in the repository.
- Passwords and tokens in commands are hidden.
- Nothing that is cleared goes to the Trash.

## Install

**[Download Unstuck](https://github.com/FordanG/unstuck/releases/latest/download/Unstuck.dmg)**, open the disk image and drag Unstuck to Applications. It is signed and notarized by Apple, and runs on Apple silicon and Intel Macs with macOS 14 or later.

To build it yourself you need Xcode or its command line tools:

```bash
git clone https://github.com/FordanG/unstuck.git
cd unstuck
./build.sh install
open ~/Applications/Unstuck.app
```

## Weight

Measured on an M4 Pro: about 1.9 MB on disk for the download, which covers both kinds of Mac (960 KB if you build it yourself), 20 MB of memory while it sits in the menu bar and 35 MB with its window open. It checks every 30 seconds, or every 5 while its window is open.

## Command line

```bash
/Applications/Unstuck.app/Contents/MacOS/Unstuck --scan      # list stuck processes
/Applications/Unstuck.app/Contents/MacOS/Unstuck --storage   # list caches
```

Use `~/Applications` instead if you built it yourself. Both only list. Neither stops or deletes anything.

## Development

- Shortcuts in the window: Command-1, 2 and 3 switch sections, and Command-R checks again.
- Tests: `swift test`. They only touch processes and folders they create.
- Click test: `swift build && .build/debug/Unstuck --click-test`
- Release: `tools/release.sh` builds, signs and notarizes the disk image. It needs a Developer ID certificate and an App Store Connect key.
- Limits are in `Sources/UnstuckCore/Detector.swift`, program names in `Rules.swift`, and cache folders in `Cleaner.swift`.

The frozen-app check and the grouping of helpers use macOS functions that Apple does not document. If a macOS update removes them, those parts switch off and the rest keeps working.

## License

[MIT](LICENSE)
