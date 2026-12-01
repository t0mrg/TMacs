# TMacs Workplan

All planned work is tracked as GitHub issues at https://github.com/t0mrg/TMacs/issues. Epics carry the `epic` label and a task checklist. Tasks carry `task`, the epic label (`E1`…`E9`) and say which epic they belong to. This file is a snapshot index; GitHub is authoritative for status.

## Working agreements
- Work on a branch per ticket or small group of tickets (`feat/<n>-short-name`, `docs/...`), never directly on `main`.
- Commit regularly. Reference the issue (`Refs #n`, or `Closes #n` on the final PR).
- Push and open a PR. Claude may merge its own PRs once CI is green, unless the change needs human input (design decisions, secrets, release/signing, anything the spec leaves open). Those are flagged in the PR and the issue.
- Every piece of planned work needs a ticket. New work discovered mid-development gets a new issue before it is started.
- Update DEVLOG.md at the end of each work session; update SPECIFICATION.md when a decision changes.

## Order of work
E1 → E2 → E3 → E4 → E5 → E6 → E7 → E8. E2 and E4 are independent and can interleave.

## Epics and tasks

### E1 Bootstrap and spike (#1)
- #2 Xcode project skeleton (macOS 15+, Swift 6)
- #3 GitHub Actions CI
- #4 Spike: ssh pty + tmux -CC rendering one pane
- #5 Integration test harness (user-space sshd + tmux; no Docker)

### E2 tmux control client (#6)
- #7 PTYProcess transport
- #8 Control-mode parser and octal decoder
- #9 Command queue actor
- #10 Layout string parser with checksum
- #11 Session/window/pane model
- #12 Initial state sync on attach
- #13 tmux version detection
- #14 Transcript fixtures and parser tests

### E3 Workspace UI (#15)
- #16 Terminal pane view
- #17 Window tab bar
- #18 Pane layout canvas
- #19 Pane title bar with close and split menu
- #20 Size sync
- #21 Window actions: new, close, rename

### E4 SSH config and keys (#22)
- #23 ssh_config parser/writer
- #24 Managed host entries and safe writes
- #25 Key discovery and generation
- #26 Host metadata store

### E5 Home and session picker (#27)
- #28 Home host grid
- #29 Add/Edit host sheet
- #30 ControlMaster probe and session listing
- #31 Session picker UI
- #32 One workspace window per session

### E6 Connection lifecycle and auth (#33)
- #34 SSH_ASKPASS helper
- #35 Host key verification dialogs
- #36 Reconnect with backoff and resync
- #37 Backpressure
- #38 %exit handling

### E7 Pane and tab interactions (#39)
- #40 Draggable dividers
- #41 Drag panes to rearrange
- #42 Tab reordering
- #43 Pane zoom
- #44 Keyboard shortcuts

### E8 Polish and release (#45)
- #46 Themes and fonts
- #47 Scrollback, search, selection, mouse
- #48 Preferences
- #49 App icon
- #50 Signing, notarization, DMG, Sparkle (needs human input: Developer ID credentials)

## Needs human input (known)
- Bundle identifier (#2).
- Signing certificates and notarization credentials (#50).
- Any visual design sign-off beyond the spec.

### E9 Remote files: browse, preview, edit (#79)
- #80 Remote file access layer
- #81 Remote file window: browser and viewer
- #82 Markdown preview and code view
- #83 Open files from terminal panes
- #84 Editor window (phase 2)
- #85 Polish (phase 2)
