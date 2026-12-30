<p align="center">
  <img src="Resources/beam-icon.png" alt="Beam icon" width="128" height="128">
</p>

<h1 align="center">Stop hunting for windows and tabs.</h1>

<p align="center">
  Beam to any window, tab, app, Claude session or Slack chat.<br>
  Type a few letters and you're there.
</p>

<p align="center">
  <a href="https://beamlauncher.app"><b>Download for Mac at beamlauncher.app</b></a><br>
  <sub>Built to replace Spotlight on ⌘Space · Pay what you want · macOS 13 or later · Signed and notarized</sub>
</p>

<p align="center">
  <a href="https://beamlauncher.app"><img src="https://beamlauncher.app/media/demo-v1-poster.jpg" alt="Beam: press the hotkey and type a few letters to jump to an open window, tab or tab group" width="720"></a>
</p>

## A few keystrokes, not five clicks

| Without Beam | With Beam |
| --- | --- |
| Dock → Chrome → Window menu → scan 4 windows → find the Gmail tab among 60 (~12 s) | `⌘Space gma ↩` (~2 s) |
| Mission Control → pick the right one of 3 VS Code windows (~8 s) | `⌘Space api ↩` (~2 s) |
| Find the Slack window → sidebar → scroll → find the DM (~8 s) | `⌘Space @dana ↩` (~2 s) |
| Find Claude → scroll the session list → open the session (~8 s) | `⌘Space refactor ↩` (~2 s) |

Spotlight is a floodlight: files, web results, calculations, everything at once. Beam is a beam: one narrow job, done instantly. Get to the window, tab, app or session you meant, and nothing else.

## What it finds

- Floats over the screen the mouse is on; results update as you type.
- Apps: everything in `/Applications`, `/System/Applications`, `~/Applications`, etc.
- Windows: matches window title and app name (via the Accessibility API).
- Chrome tabs and tab groups: matches tab title (via AppleScript).
- Claude sessions: matches session title and project folder (read from Claude desktop's session files).
- Claude projects: the Claude Code projects you've opened recently in Claude desktop, by name (read from its recently visited pages).
- Slack: channels you're in, people and group DMs with their photos (read from Slack desktop's local caches; messages are never used or shown).
- Slack results show only behind Slack's own prefixes: `@` for people and group DMs, `#` for channels; `@` or `#` alone lists the ones you used most recently.
- Ranking: exact → prefix → word-prefix → substring (or all words in any order: `mobile core` finds "core-mobile-team-devs") → fuzzy.

## Small on purpose

Beam does one thing: gets you to what you already have open, fast. No file search, no calculator, no clipboard history, no plugins. That's deliberate. Every extra feature makes the panel a little slower and a little busier, and there are great tools like Raycast and Alfred if you want a Swiss Army knife.

So if you suggest a feature and the answer is "no", please don't take it personally. It usually means the idea is good, just not for Beam. The things Beam will never be are listed in [docs/product.md](docs/product.md#non-goals), and ideas that make the core faster, smarter or more reliable are always welcome.

## Requirements

- macOS 13 (Ventura) or later.
- To build from source: Xcode 15 or later, or at least its Command Line Tools (`xcode-select --install`), which provide Swift 5.9+, `make`, `codesign` and the other tools `make app` uses.
- To run the tests (`make test`): Xcode 16 or later, since they use the Swift Testing framework.
- Swift packages, fetched automatically by SwiftPM on the first build (so the first build needs network access): [KeyboardShortcuts](https://github.com/sindresorhus/KeyboardShortcuts) 2.0+ and [Sparkle](https://github.com/sparkle-project/Sparkle) 2.6+.

## Build from source

Most people should grab the signed build from [beamlauncher.app](https://beamlauncher.app). To build it yourself:

### Build & run

```bash
make run
```

Builds `build/Beam.app` and launches it (no Dock icon).

### Install

```bash
make install    # build, copy to /Applications/Beam.app, relaunch
make uninstall  # quit Beam and remove /Applications/Beam.app
make dmg        # optional: build/Beam.dmg with an Applications shortcut
```

Beam enables launch-at-login on its own at first run. Uninstalling just removes the app; a stale entry may linger under System Settings > General > Login Items and can be removed there.

## Setup

1. **Hotkey:** Beam defaults to ⌥⌘Space. Change it in **Settings…** from Beam's menu bar icon (opens automatically on first launch). **Use ⌘Space (replace Spotlight)** walks you through turning off Spotlight's shortcut and switches over as soon as you do. Settings also warns if macOS's own shortcuts are holding the keys you picked.
2. **Accessibility:** grant Beam access when prompted (needed to list and raise windows).
3. **Automation:** allow Beam to control Google Chrome on first use (needed for tabs).

Keys: ↑/↓ to move, ↩ to go, Esc to dismiss.

## Debug logging

Beam always writes problems with Chrome tab jumps (AppleScript errors, a tab not found, a window that needed extra raising) to the macOS system log. Detail for every jump is off by default. To help debug a jump problem, turn it on:

```bash
defaults write com.beam.launcher chromeFocusVerbose -bool true
```

It applies from the next jump, with no restart, and stays on through updates and reinstalls until you turn it off:

```bash
defaults delete com.beam.launcher chromeFocusVerbose
```

To send the log, save the last hour to a file:

```bash
log show --last 1h --predicate 'subsystem == "com.beam.launcher"' > beam-log.txt
```

`log stream --level debug --predicate 'subsystem == "com.beam.launcher"'` shows most of the same detail live without the setting. The log holds tab and window IDs, window sizes and positions, and app bundle IDs; nothing leaves your Mac unless you send the file.

## Acknowledgements

Beam uses [KeyboardShortcuts](https://github.com/sindresorhus/KeyboardShortcuts) by Sindre Sorhus (MIT) and [Sparkle](https://sparkle-project.org) (MIT, with bundled third-party licenses) for updates. Full license text is in [THIRD_PARTY_NOTICES.txt](THIRD_PARTY_NOTICES.txt), which is also bundled in `Beam.app/Contents/Resources/` and opens from **Settings… → Acknowledgements…**.

Forks: change the bundle ID, `SUFeedURL` and `SUPublicEDKey` in `Resources/Info.plist` and `CodeSigning.officialTeamID`; builds not signed with Beam's Developer ID never start the updater.

## License

Beam is free software under the [GNU General Public License v3.0 or later](LICENSE) (GPL-3.0-or-later: version 3 of the GNU GPL, or any later version). You may use, study, change and share it under those terms.

The **Beam** name and the Beam icon are not covered by the license. If you distribute a modified version, give it a different name and icon so people can tell it apart from the official build.

## How this repo works

Beam is built with a lot of help from AI coding agents (Claude Code). [CLAUDE.md](CLAUDE.md) and [docs/](docs/) are the project's knowledge base: what Beam is and isn't ([product.md](docs/product.md)), how the code fits together ([architecture.md](docs/architecture.md)), and why things are the way they are ([decisions/](docs/decisions/)). Start there before reading code.

## Contributing

Bug reports are welcome; please use the issue templates. Before writing a pull request, open an issue so we can agree on the change first. Because Beam is small on purpose, some well-made features won't be merged; checking first saves you the work. See [CONTRIBUTING.md](CONTRIBUTING.md). Security issues: see [SECURITY.md](SECURITY.md).
