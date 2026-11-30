# TMacs Specification

TMacs is a native macOS app that connects to remote tmux sessions over SSH. It maps tmux windows to tabs and panes to native, draggable panes, using tmux control mode (`tmux -CC`) as iTerm2 does. It has a home page of saved connections.

Status: living document. Decisions are recorded in section 2 and in DEVLOG.md.

## 1. Goals and non-goals

Goals
- Elegant native macOS UI: tabs for tmux windows, split panes with draggable dividers, drag-to-rearrange, "x" to close.
- Handle SSH connections. Hosts are stored in `~/.ssh/config`; keys come from `~/.ssh`.
- Home page of stored connections. On connect, list the remote tmux sessions and let the user pick which to open.
- tmux remains the source of truth, so sessions survive disconnects and are shareable with other clients.

Non-goals (v1)
- Mac App Store distribution (needs the sandbox, which blocks spawning ssh).
- Local shells, a built-in SSH implementation, iOS/iPadOS.
- Windows/Linux.

## 2. Decisions

| # | Decision | Date |
|---|---|---|
| D1 | Swift 6, SwiftUI shell with AppKit for pane canvas/drag/drop. **macOS 15 minimum.** | 2026-11-30 |
| D2 | Terminal emulation: SwiftTerm. | 2026-11-30 |
| D3 | **Transport: system `/usr/bin/ssh` under a pty only.** No built-in SSH library. | 2026-11-30 |
| D4 | tmux control mode (`-CC`), tmux 3.2+ recommended. | 2026-11-30 |
| D5 | **Each tmux session opens in its own macOS window**; tmux windows are tabs inside it. | 2026-11-30 |
| D6 | Hosts live in `~/.ssh/config`; app-only metadata in `~/Library/Application Support/TMacs/hosts.json`. | 2026-11-30 |
| D7 | Distribution: Developer ID signed and notarized, hardened runtime, no App Sandbox. | 2026-11-30 |
| D8 | Project name TMacs. Repo: github.com/t0mrg/TMacs. Bundle id `io.github.t0mrg.TMacs` (no owned domain; changed from the `com.tmacs.TMacs` placeholder before the first release). | 2026-11-30 |

## 3. Architecture

```
TMacs (app target)
├─ App/                    App entry, scenes, menu commands
├─ Features/
│  ├─ Home/                host grid, search, add/edit host
│  ├─ SessionPicker/       list remote sessions, multi-select, new
│  └─ Workspace/           tab bar, pane canvas, toolbar
TMacsCore (local Swift package)
├─ SSHConfig/              ~/.ssh/config parser/writer
├─ Keys/                   key discovery, ssh-keygen wrapper
├─ Transport/              PTYProcess, askpass IPC
├─ Tmux/                   ControlParser, ControlClient (actor), LayoutParser, Model
└─ Terminal/               PaneTerminal (SwiftTerm fed by %output)
```

### Connection flow
1. Home reads `~/.ssh/config` (following `Include`), listing non-wildcard `Host` entries.
2. Clicking a host runs `ssh <host> tmux list-sessions -F '#{session_id}|#{session_name}|#{session_windows}|#{session_attached}|#{session_activity}'` over a ControlMaster socket (`ControlPath` in the app support dir), so later connections reuse authentication.
3. The session picker lists sessions (and "New session…"), and handles tmux-not-installed and no-server cases.
4. For each selected session, open a window running `ssh -tt <host> tmux -CC new-session -A -s <name>` (or `attach -t`). One control client per session.
5. After attach: `refresh-client -C <cols>x<rows>`, `list-windows -F …`, `capture-pane -p -e -J -t %N` per pane.

### tmux control mode
- Handle: `%output`, `%extended-output` (with `pause-after`), `%begin/%end/%error`, `%window-add/-close/-renamed`, `%layout-change`, `%window-pane-changed`, `%session-changed`, `%sessions-changed`, `%session-window-changed`, `%pane-mode-changed`, `%exit`.
- `%output` escapes bytes < 0x20 and `\` as octal; decode to raw bytes before feeding the emulator.
- Input: `send-keys -H -t %N <hex>`. Paste is chunked.
- Layout strings are parsed (with checksum validation) into a tree and rendered.
- Commands are serialised in an actor and correlated via `%begin`/`%end`.

## 4. UI requirements

- **Home**: grid of host cards (alias, hostname, user, status, last connected, favourite); search; "+" opens the Add Host sheet (alias, HostName, User, Port, IdentityFile picker, ProxyJump) with "Test connection".
- **Session picker**: sessions with window count, attached clients, last activity; multi-select; create new.
- **Workspace window** (one per tmux session)
  - Tab bar = tmux windows: rename, new, close "x", reorder by drag, activity/bell indicator.
  - Pane canvas = recursive split view from the layout tree. Each pane has a slim title bar with close "x" and a split menu. Dividers are draggable (`resize-pane`). Panes are draggable to rearrange (`join-pane`/`swap-pane`) with drop-zone overlays. Zoom toggle (`resize-pane -Z`).
  - Toolbar: connection status, reconnect, search.
- Dark/light, vibrancy, themes, font picker, Cmd-shortcuts (Cmd-T new window, Cmd-D split, Cmd-W close pane, Cmd-1…9 tabs).

## 5. Auth, keys and security

- Prompts via `SSH_ASKPASS` + `SSH_ASKPASS_REQUIRE=force` with a helper in the app bundle talking to the app over a Unix socket; host-key prompts surfaced natively.
- Offer `AddKeysToAgent yes` / `UseKeychain yes`; store passphrases in the Keychain only on opt-in.
- Never store passwords in `hosts.json`.
- Writes to `~/.ssh/config` are atomic, preceded by a backup (`config.tmacs-backup`), and touch only app-owned `Host` blocks, each tagged with a `# managed by TMacs` comment.

## 6. Resilience

- `-o ServerAliveInterval=15`; on drop show an overlay and auto re-attach with backoff, then resync state.
- Handle `%exit` reasons.
- Backpressure with `pause-after` / `refresh-client -A`.

## 7. Testing

- Unit: parser, octal decoding, layout parse/checksum, ssh_config round-trip (golden files), recorded transcripts.
- Integration: user-space sshd + tmux (`Tests/Integration/sshd.sh`; no Docker) driven by Swift Testing, enabled by `TMACS_TEST_SSH_CONFIG`.
- UI: XCUITest smoke flows (add host, list sessions, open, split, close).

## 8. Risks and open questions

- Remote PATH: non-interactive ssh may not find `tmux`; needs a per-host tmux path setting and a clear error (DEVLOG finding 3).

- tmux version differences; alternate-screen and scrollback restore after reattach.
- Native scrollback vs tmux copy mode (proposal: native scrollback seeded by `capture-pane -S -`).
- Askpass design and FIDO/hardware keys.
- Open: whether to restore windows on relaunch.
