# TMacs Development Log

Newest entries first. Use this as project memory: record what was done, decisions, findings, and next steps.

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
