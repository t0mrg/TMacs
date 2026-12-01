<p align="center"><img src="docs/icon.png" width="128" alt="TMacs icon"></p>

<h1 align="center">TMacs</h1>

<p align="center">A native macOS client for remote <a href="https://github.com/tmux/tmux">tmux</a> sessions over SSH.<br>
Tabs for tmux windows, draggable panes, and a home screen of your SSH hosts: tmux control mode (like iTerm2's <code>-CC</code>), without the terminal emulator in the middle.</p>

<p align="center">
  <a href="https://github.com/t0mrg/TMacs/releases/latest/download/TMacs.dmg"><img src="https://img.shields.io/badge/Download-TMacs.dmg-2ea44f?style=for-the-badge&logo=apple&logoColor=white" alt="Download TMacs for macOS"></a>
</p>

<p align="center">macOS 15 (Sequoia) or later · Apple silicon and Intel · <a href="https://github.com/t0mrg/TMacs/releases">All releases</a></p>

## Install

**Homebrew** (recommended):

```bash
brew install --cask t0mrg/tap/tmacs
```

(If Homebrew says the tap is untrusted, run `brew trust t0mrg/tap` first.)

**Or download** [TMacs.dmg](https://github.com/t0mrg/TMacs/releases/latest/download/TMacs.dmg), open it and drag TMacs to Applications.

> **First launch.** TMacs is not yet signed with an Apple Developer ID, so macOS may say the app "can't be opened". The Homebrew cask clears this for you. If you installed from the DMG, either right-click TMacs.app and choose **Open**, or run:
> ```bash
> xattr -dr com.apple.quarantine /Applications/TMacs.app
> ```

The server only needs **tmux** (2.7 or newer; 3.2+ is best) and an SSH login that works from this Mac.

## What it does

- **Home screen** of connections. Hosts in your `~/.ssh/config` (including `Include`d files) appear automatically; add, edit and test new ones from the app. TMacs only ever edits entries it created, marked with a `# tmacs:managed` comment, and keeps a `config.tmacs-backup`. Keys come from `~/.ssh` (generate one, copy its public key).
- **Session picker.** Connect and choose which tmux sessions to open; each opens in its own window. Create a new session by name.
- **Tabs and panes.** tmux windows are tabs (rename, reorder by dragging, close); panes are split, zoomed, closed and resized by dragging the dividers, and rearranged by dragging a pane's grip onto another pane.
- **Uses the system `ssh`.** Your config, keys, agent, `ProxyJump` and Keychain behave as they do in Terminal. Passwords, passphrases and host-key questions appear as native dialogs (with an optional Keychain memory).
- **Resilient.** If the network drops, TMacs reconnects with backoff and restores each pane's screen and scrollback from tmux. Explains failures in plain words.
- **Remote files.** Browse a server's folders as a tree in a window of their own (breadcrumb path, filter, keyboard navigation, new file/folder, rename, delete), read Markdown rendered (GitHub style, tables, task lists, images) or source with syntax highlighting, view images, and **edit** text files with tabs, line numbers, syntax colours and a live Markdown preview. Saving is safe: it writes atomically, keeps permissions and line endings, and refuses to overwrite a file someone else changed meanwhile. Open it from a host's menu, with ⌥⌘B in a session (starts in the pane's directory), or select a path in a pane (`src/app.py:42` works) and press ⌥⌘O. Files are read and written over the SSH connection TMacs already has open; nothing is installed on the server.
- **tmux keys work.** Ctrl-B (or your own prefix) plus a key runs whatever your server's tmux binds it to.
- **Polish.** Colour schemes and fonts, adjustable window transparency with blur, find in pane, scrollback, and menu shortcuts (⌘T new tab, ⌘D split, ⌘1-9 tabs, ⌘W close pane, ...). See Settings → Shortcuts.

## Build from source

Requires macOS 15+, Xcode, and [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`).

```bash
scripts/build-local-app.sh --open   # builds an ad-hoc signed build/TMacs.app
```

Run the tests:

```bash
xcodegen generate
xcodebuild -project TMacs.xcodeproj -scheme TMacs -destination 'platform=macOS' -skipPackagePluginValidation test
```

`-skipPackagePluginValidation` is needed because SwiftTerm ships a build-info plugin that Xcode otherwise asks you to trust interactively. The Xcode project is generated from `project.yml` and is not committed. Core logic lives in the local Swift package `Packages/TMacsCore` (`cd Packages/TMacsCore && swift test`).

### Integration tests

They run against an unprivileged `sshd` and an isolated tmux server on `127.0.0.1:2222` (no Docker, nothing outside the repo is touched):

```bash
Tests/Integration/sshd.sh start
cd Packages/TMacsCore && TMACS_TEST_SSH_CONFIG=$PWD/../../Tests/Integration/.keys/ssh_config swift test
Tests/Integration/sshd.sh stop
```

## Project notes

[SPECIFICATION.md](SPECIFICATION.md) (design decisions), [WORKPLAN.md](WORKPLAN.md) (epics and issues), [DEVLOG.md](DEVLOG.md) (what was built and what was learnt) and [docs/RELEASING.md](docs/RELEASING.md) (how releases are made).

TMacs was built with agentic coding (Claude Code) with light direction, to scratch an itch for a tmux client that feels at home on the Mac. It uses [SwiftTerm](https://github.com/migueldeicaza/SwiftTerm) for terminal emulation.

## Status and licence

Early (0.x) software: expect rough edges, and please [open an issue](https://github.com/t0mrg/TMacs/issues). No licence has been chosen yet, so for now all rights are reserved.
