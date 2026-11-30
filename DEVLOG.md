# TMacs Development Log

Newest entries first. Use this as project memory: record what was done, decisions, findings, and next steps.

## 2026-11-30: E2 tmux control client
Merged: #7 PTYProcess, #8 typed parser, #10 layout parser, #9 ControlClient actor, #13 version detection; #11 model, #12 sync, #14 fixtures in the final PR. 76 tests (unit, recorded-transcript replay, and integration against real tmux 3.8 via the user-space sshd; CI runs all of them).

### Design
- `ControlClient` (actor) matches replies **strictly FIFO** with one discard slot at the head of the queue for the attach command's own reply. We do not rely on `%begin` flags (tmux 3.8 marks that block flags=0 and client commands flags=1, but other versions may differ). Events (everything except replies) come out on an `AsyncStream`.
- `SessionState` is a pure reducer (`apply(event) -> [Effect]`), so UI model logic is testable without tmux. `TmuxSessionModel` (@MainActor @Observable) does the initial sync, applies events and runs effects (re-query `list-windows`).
- `Layout` parses/serialises tmux's classic layout strings with checksum validation. Verified against real strings.
- `SSHCommand` builds the ssh argv: `--` before the host, host may not start with `-`, remote command single-quoted, attach uses exact-match `=name`.
- Transport is a protocol (`ControlTransport`), so the client is tested with an in-memory mock; `PTYTransport` is the ssh-in-a-pty implementation.

### Findings
1. **Format output sanitisation**: tmux replaces control characters (incl. tab) in `list-*`/`display-message` output with `_`. Use `|` separators, free-text fields (window name, pane title) last, and split with a max count.
2. **tmux 3.8 layouts**: `#{window_layout}` is JSON (`{"V":2,...}`) for normal clients but control-mode clients still receive the classic string unless they enable `new-layouts`. We rely on the classic format. Follow-up #58.
3. **Event ordering**: `%window-pane-changed` can arrive before the `%layout-change` that introduces the pane, and `%session-window-changed` before `%window-add`; `%window-renamed` can arrive before our refresh completes. The reducer keeps such state (placeholder windows).
4. **Raw bytes**: tmux escapes only bytes < 0x20 and `\` as octal in `%output`; bytes >= 0x80 (even invalid UTF-8 like 0xFF) arrive raw. Decoding is byte-based. Reply lines are decoded as UTF-8 strings, so `capture-pane` content with invalid UTF-8 would be mangled (acceptable for now; revisit if it matters).
5. **PTY**: macOS resets the pty window size when the slave is first opened, so the size must be set after `posix_spawn` returns. The child must also get default signal dispositions: a parent that ignores SIGHUP otherwise leaks that to ssh (found because terminate() silently did nothing).
6. Swift Testing already defines `ExitStatus`; ours is `PTYExitStatus`. `NSLock.lock()` is unavailable in async contexts; use `withLock`.
7. Known race (documented, not fixed): pane output arriving between `capture-pane` and the UI subscribing to output can be duplicated or lost. Proper fix is `refresh-client -A %pane:pause` around the capture, planned with backpressure in E6 (#37).

### Not done / next
- Epic E3 (workspace UI): #16 terminal pane view replaces `SpikeSession` and `SpikeTerminalView`.
- Rendering of the spike still not seen on screen (no display on the dev VM).

## 2026-11-30: E1 bootstrap and spike
- #2 merged: XcodeGen project (`project.yml`, generated project not committed), local package `Packages/TMacsCore` depending on SwiftTerm, test targets. Bundle id `com.tmacs.TMacs` is a placeholder.
- #3 merged: CI on GitHub Actions. `macos-15` runners only have Swift 6.1 but SwiftTerm 1.99.4 needs Swift tools 6.2, so CI uses `macos-26` and selects the newest installed Xcode. Builds need `-skipPackagePluginValidation` (SwiftTerm build-info plugin).
- #5 merged: **no Docker** (dev machine is a VM; owner confirmed). Integration harness is `Tests/Integration/sshd.sh`, an unprivileged `/usr/sbin/sshd` on 127.0.0.1:2222 with throwaway keys in `Tests/Integration/.keys/` (gitignored), isolated ssh_config, host alias `tmacs-test`. tmux 3.8 installed with Homebrew.
- #4 spike (PR pending when written): `PTYProcess` (posix_spawn + posix_openpt, `POSIX_SPAWN_SETSID` gives the child a controlling tty), `ControlParser`, `SpikeSession`, SwiftTerm view in the app. Integration test proves ssh-in-pty -> `tmux -CC` -> `send-keys -H` -> decoded `%output` end to end. The app also connects through its UI path (verified a live attached session on the test sshd). Not verified: visual rendering, since the VM has no display for screenshots. Needs a human look.

### Findings from the spike (feed into E2/E6)
1. tmux sends **one unsolicited `%begin`/`%end` block** for the attach command itself. A naive FIFO reply queue is off by one until that block is swallowed. The E2 command queue (#9) must handle this.
2. `-CC` wraps the stream in a DCS (`ESC P 1000p` … `ESC \`). The parser strips the prefix; the trailing `ESC \` is ignored as a non-`%` line.
3. **Remote PATH**: non-interactive ssh commands do not load login PATH, so `tmux` installed in `/opt/homebrew/bin` (or similar) is not found (`command not found`, exit 127). The harness sets PATH via sshd `SetEnv`. The app needs a per-host configurable tmux path (or run via a login shell), and a clear error when tmux is missing. Tracked in #13 / #30.
4. Swift cannot call `fork`; `posix_spawn` with `POSIX_SPAWN_SETSID` + opening the slave in file actions works for pty children.
5. SwiftTerm `TerminalViewDelegate` requires `rangeChanged(source:startY:endY:)` in addition to the documented methods.
6. Swift 6 strict concurrency: SwiftTerm `TerminalView` is `@MainActor`, non-Sendable; hand it to `@Sendable` callbacks through a main-queue hop with a weak box.

### Next
Epic E2 (parser hardening, command queue, layout parser, model), starting with #7-#9.

## 2026-11-30: Project setup
- Created initial plan, then promoted it to SPECIFICATION.md (the original PLAN.md draft was folded in).
- Decisions confirmed by the owner: one macOS window per tmux session (D5); system ssh only (D3); macOS 15 minimum (D1).
- Created labels (`epic`, `task`, `spike`, `E1`…`E8`) and issues #1–#50 on GitHub (8 epics, 42 tasks).
- Added WORKPLAN.md with working agreements: branch per ticket, regular commits, PRs, self-merge unless human input is needed.
- Next: E1 (#2 project skeleton, #3 CI, #4 spike).
