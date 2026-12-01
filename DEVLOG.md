# TMacs Development Log

Newest entries first. Use this as project memory: record what was done, decisions, findings, and next steps.

## 2026-11-30: E3 follow-up - bugs found in the first real run (#62, #63, #64)
Owner ran build/TMacs.app: connects and splits work, but (1) no resize with the window, (2) typing does nothing, (3) tabs not visible (clicking where a tab should be still switches window).

### How it was investigated
The VM has a display but no screen-capture permission, so I added an env-gated **diagnostic probe** to the app (`TMACS_DEBUG_DUMP=<file>`, `App/TMacs/DebugProbe.swift`): after connecting it dumps the real window, view tree, first responder, tmux window size and status, resizes the window, types a command through `NSApp.sendEvent`, and writes the pane capture. Run it from a copy of the app with a different bundle id (otherwise it conflicts with an already-running TMacs). It showed the real app resizes and types correctly in a clean run, so the cause was in conditions I had not exercised.

### Findings and fixes
- **Focus (typing):** keyboard focus was set once, when the active pane first changed, and skipped if the first responder was any text field. After the connect form the first responder can be a stale field editor, so the terminal never got focus and keystrokes were swallowed. Now: focus is re-asserted whenever it is somewhere useless, follows tmux's active pane, and a local key monitor routes any keystroke to the active terminal unless the user is renaming a tab. Tests: stale-text-field, focus-follows-split, typing.
- **Tab bar:** now in its own `NSHostingView` inside an AppKit `WorkspaceRootView` (the same pattern as the pane controls, which the owner confirmed render) instead of the SwiftUI window root; explicit colours instead of semantic `.primary/.secondary` (which resolve per appearance; test renders it under light and dark); the workspace forces a dark window appearance; tab bar sits in the hidden-title-bar area with room for the traffic lights, and empty space drags the window. NOTE: I could not capture SwiftUI pixels in any way on this VM, so the *visual* result of the tab bar is still unverified by me.
- **Resize / typing on older tmux (likely cause on the owner's setup):** the app never checked the server's tmux version. `send-keys -H` and `refresh-client -C WxH` do not exist / differ before tmux 3.x, and errors from fire-and-forget commands were silently dropped. Now: `ControlClient.setErrorHandler` reports failed fire-and-forget commands, the controller queries the version, and the tab bar shows `tmux X.Y - WxH` plus an orange warning for unsupported/unknown versions or any command error.
- Resize: `PaneCanvasView` is now driven by observation of the model (not a SwiftUI update cycle) and sized by an AppKit root view; verified in the real app: 148x46 -> 93x25 -> 148x46 as the window changes.
- ssh connections are closed when the window closes or the app quits (probe runs had left orphaned ssh processes).

## 2026-11-30: E3 workspace UI
Implemented #16-#21 in one PR (they are tightly coupled): new `TMacsUI` library target in the package (so it is testable with `swift test`), used by the app.

### What exists
- `PaneTerminal`: SwiftTerm view per tmux pane; output from `%output`, keystrokes via `send-keys -H`; initial screen restored from `capture-pane` (live output is held back until the capture is painted).
- `WorkspaceController` (@MainActor @Observable): owns the `TmuxSessionModel`, the terminals, viewport sync and commands (select/new/close/rename window, split/close/zoom pane).
- `PaneCanvasView` (AppKit): lays panes out on **tmux's own cell grid** (layout rects x measured cell size), draws tmux's one-cell gaps as dividers, hover chrome per pane (title, split right/down, zoom, close). Zoom uses the visible layout.
- Size sync (#20): usable area / cell size = cols x rows, debounced 60 ms, sent with `refresh-client -C`. Verified against `#{window_width}x#{window_height}` in tmux.
- `TabBarView` (SwiftUI): numbered tabs, active highlight, hover close, `+`, bell/activity dots, double-click inline rename, context menu.
- App: temporary connect form (host alias + session) replaces the spike; `scripts/build-local-app.sh` builds an ad-hoc-signed Release `build/TMacs.app`.

### Decisions
- Pane chrome is a hover overlay, not a permanent title bar, so pane frames stay exactly on the cell grid (a permanent bar would break the tmux/UI size match). It also doubles as the drag handle for E7.
- Cell size is measured from a real SwiftTerm view (`getOptimalFrameSize`) rather than re-deriving SwiftTerm's font maths.
- Clicking a pane selects it in tmux via a local mouse-down monitor (SwiftTerm's `becomeFirstResponder` is not overridable outside its module).
- tmux's command language is not shell: added `TmuxQuote.argument` (double quotes, escape `\ " $`, `#` -> `##`); verified by renaming a window to `it's "logs" $HOME #1`.

### Testing without a screen
`screencapture` and computer-use are unavailable on the dev VM, so UI tests run the real workspace against real tmux in an offscreen NSWindow, assert geometry (frames on the grid, no overlaps, tmux size == view cells, resize propagates, split/close/zoom/rename/new window) and write PNGs (`TMACS_SNAPSHOT_DIR`). Tab bar renders correctly via `ImageRenderer`. **Limitation:** AppKit bitmap capture shows SwiftTerm's default-background cells as white (SwiftTerm leaves them to the layer colour, which `cacheDisplay` ignores), so terminal background colour/appearance is NOT verified by snapshots; each pane container also has a dark layer as insurance. Needs a human look on a real Mac.

### Test infrastructure fixes
- The harness shared the machine's default tmux server and left sessions behind. Now isolated: sshd sets `TMUX_TMPDIR` to `Tests/Integration/.keys/tmux`, start/stop run `tmux kill-server` there, and every test session name is unique per run.
- 85 tests (81 core incl. integration, 4 UI), stable over repeated runs.

### Bug found by CI
`TmuxSessionModel` could roll state back: a `list-windows` refresh still in flight when a `%window-renamed` arrived returned older data and overwrote the rename. Refreshes are now coalesced (one in flight) and an answer is discarded and re-asked if any event was applied since it was requested. Deterministic regression test: `ModelRaceTests` (verified to fail without the fix).

### Known gaps / next
- First-run host key and passphrase prompts are not handled (E6): the host must already be in known_hosts and log in without a prompt.
- Pane focus ring, dividers are not yet draggable (E7), no keyboard shortcuts yet (E7 #44).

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

## 2026-11-30 - tmux 2.7 compatibility and tab bar overlap

User report: on tmux 2.7 typing does nothing; the tab bar overlapped the first line of the top pane row.

- **tmux < 3.0 input**: `send-keys -H` does not exist. `ControlClient` now has an input mode: `hex` (3.0+) or `legacy` (`send-keys -t %N -l -- "text"` for text, named keys such as `Enter`, `C-c`, `Escape`, `BSpace` for control bytes). Quoting for these uses `TmuxQuote.literal` (no `#` doubling, since `send-keys` does not format-expand). The controller picks legacy mode when `#{version}` is empty (tmux < 3.2 has no such format) or the version is below 3.0.
- **Resize**: `refresh-client -C W,H` (tmux 2.x only knows the comma form; 3.x accepts both; integration tests pass on 3.8).
- Minimum supported version lowered to 2.7; the "unknown version" warning is gone, replaced by `tmux <3.2 (compat mode)` in the status text.
- **Not verified on a real tmux 2.7**: building 2.7 from source in this environment was refused by the sandbox classifier, so the legacy path is covered by unit tests of the generated commands only. Other 2.7 differences (e.g. `%layout-change` shape) are untested.
- **Overlap**: the probe showed the hosted tab bar's safe-area top inset is 32 (hidden title bar), so its SwiftUI content was laid out 32pt lower and drew over the first pane row. Fixed with `safeAreaRegions = []`, `.ignoresSafeArea()`, and clipping the hosting views.

## 2026-11-30 - Prefix key, ghost tabs, app icon

- **Ctrl-B**: `send-keys` bypasses tmux's key tables, so typed prefix sequences reached the shell. `PrefixKeyHandler` (Core) watches the input stream: the prefix byte (from `show-options`, default C-b) arms it, the next key is looked up in the server's `list-keys -T prefix` table and the bound command is run via the control connection. `send-prefix`/double prefix sends the byte to the pane. `command-prompt` and `confirm-before` become native alerts (tmux 3.x prints `{ ... }` templates; older versions use a trailing quoted argument); copy-mode, choose-tree, display-panes etc. are skipped since they need a real terminal client. Status text shows `prefix…` while armed. Verified in the real app with the probe (Ctrl-B c: 3 -> 4 windows).
- **Ghost tab**: tmux 2.x reports a window killed from the shell as `%unlinked-window-close` even for our own session (the window is already unlinked when the notification is built), so the reducer ignored it. Now an unlinked close/rename for a window we hold is applied and a refresh settles the truth. Integration test kills windows from a second ssh client (passes on 3.8; the 2.x behaviour is covered by a reducer test only).
- **Icon**: `scripts/make-icon.swift` renders the AppIcon asset set (tab strip over a tmux-style split workspace with a prompt); regenerate with `swift scripts/make-icon.swift App/TMacs/Assets.xcassets/AppIcon.appiconset`.

## 2026-11-30 - E4: SSH config and keys (#22-#26)

- `SSHConfigDocument` is a lossless line model: every line is kept verbatim, so comments, unknown options, `Match` blocks and CRLF survive any edit (round-trip is byte exact; tests cover odd inputs). Only blocks preceded by `# tmacs:managed` can be updated or removed; anything else throws `notManaged`. Updates replace known options in place and keep unknown options and comments.
- `SSHConfigStore`: read-modify-write at save time (no stale overwrites), backup to `config.tmacs-backup`, temp file + `replaceItemAt`, permissions preserved (default 0600), symlinked configs resolved, no write when nothing changed. `hosts()` follows `Include` (globs, `~`, relative to `~/.ssh`, depth/loop guarded), included hosts are read-only, first definition of an alias wins as in ssh.
- `SSHKeys`: lists private keys in `~/.ssh` via `ssh-keygen -l` (public file preferred so a passphrase is never requested), agent status via `ssh-add -l`, generation via `ssh-keygen` (ed25519/rsa-4096), public key export. Note: a passphrase is passed with `-N`, visible in `ps` for a moment to local users.
- `HostMetadataStore`: `~/Library/Application Support/TMacs/hosts.json`, keyed by alias; favourite, colour, last connected, default session; rename/remove; a corrupt file reads as empty.
- Edge: a config without a trailing newline gains one when TMacs adds a block.

## 2026-11-30 - E5: Home screen and session picker (#27-#32)

- **Probing** (`SSHProbe`): non-interactive ssh (`BatchMode`, `ConnectTimeout`, `StrictHostKeyChecking=yes`) with a shared ControlMaster (`ControlPersist=120`) so the picker, test-connection and repeated refreshes authenticate once. Sockets live in `~/.tmacs/cm/%C` rather than Application Support: unix socket paths are limited to ~104 bytes and `%C` alone is 40. Interactive workspace connections use `ControlMaster=no` with the same `ControlPath`, i.e. they reuse a live master but never create one (so no orphaned masters from attach sessions). `tmux list-sessions -F` uses `|` separators with the name last; results map to sessions / no server / tmux missing / connection failed.
- **Home** (`HomeView`, `AppModel`): grid of cards (alias, user@host:port, last connected, favourite star, colour dot), search, favourites then most recently used first; hosts from `~/.ssh/config` (incl. Includes) appear read-only, TMacs-created ones are editable/deletable. **Editor sheet** with key picker (discovered keys, browse, generate ed25519 + copy public key), jump host, and Test Connection (uses override options so unsaved hosts can be tested).
- **Picker** (`SessionPickerView`): multi-select of sessions (windows, attached clients, last activity), new-session field with tmux name validation, preselects the host's default/only session, Refresh, and "try anyway" when listing fails (BatchMode cannot answer password prompts until E6).
- **One window per session**: `WindowGroup(for: WorkspaceRequest)` (host+session); opening the same pair again focuses the existing window. The home screen is a single `Window`. Dev overrides: `TMACS_SSH_CONFIG`, `TMACS_SUPPORT_DIR`, `TMACS_CONTROL_DIR`, and `TMACS_AUTOCONNECT` still works. Real-app probe confirmed the new window flow (connect, resize, typing, prefix key).
- Not visually verified: the SwiftUI home screen, picker and editor in a real window (no capture on this VM; `ImageRenderer` cannot draw AppKit-backed controls). Cards were rendered offscreen and look right; logic is unit-tested.
- Window restoration on relaunch: `WindowGroup(for:)` may restore workspace windows; untested, left as default.

## 2026-11-30 - E6: Connection lifecycle and auth (#33-#38)

- **Askpass (#34, #35)**: ssh is started with `SSH_ASKPASS=~/.tmacs/askpass` and `SSH_ASKPASS_REQUIRE=force` (OpenSSH 8.4+, macOS 15 has 9.x), so passphrases, passwords and host-key questions no longer land on the pty (where they would have been fed to the control-mode parser). The helper is a small Perl script (perl ships with macOS; no extra build target) that forwards the prompt over a unix socket (`~/.tmacs/ap-<pid>-<id>.sock`, 0600, peer uid checked) to `AskpassServer` in the app, which shows a native dialog (`AskpassCoordinator`): secure field with "Remember in Keychain" (a remembered secret that ssh asks for again within 30 s is treated as wrong and forgotten), or a host-key dialog showing ssh's fingerprint text where **Cancel is the default button** and the other is "Trust and Connect". Verified against real ssh with a passphrase-protected key and an unknown host key (new `tmacs-test-pass` / `tmacs-test-ask` hosts in the test sshd harness). Picker/Test Connection probes are now interactive (they authenticate once, then share the ControlMaster).
- **Failures (#38)**: `PTYTransport` keeps the output printed before the control protocol starts (ssh's errors); `ConnectionFailure.classify` turns it into title/detail/hint (changed host key with `ssh-keygen -R` hint, permission denied, unreachable/DNS, tmux missing, session missing, cancelled). A changed host key is refused by ssh outright (no prompt) and is explained, never auto-removed.
- **States and reconnect (#36)**: `WorkspaceController.connection` = connecting / connected / reconnecting(attempt, retryAt) / ended(reason) / failed(failure). A dropped link after a working session triggers backoff 1,2,4,8,16,30 s with a countdown and "Reconnect Now"; a new `ControlClient`/model replaces the old one, terminals are rebuilt and each pane's screen is restored from `capture-pane`. `%exit` (detached/killed/server exit) shows "Session ended" with a Reconnect button and is not retried automatically; first-connect failures show the explanation with Try Again; non-transient failures never loop. Tests drop the link, kill the session from another client, and use an unresolvable host.
- **Backpressure (#37)**: pane output is fed to SwiftTerm in 64 KB slices per main-queue turn (UI stays responsive); if the backlog exceeds 1 MB the controller sends `refresh-client -A "%N:pause"` (tmux 3.2+) and `continue` below 128 KB. Older tmux only gets the slicing. `pause-after` was not used. Note: SwiftTerm in debug builds feeds roughly 1 MB/s, so floods drain slowly in tests.
- Unverified: the dialogs themselves in a real window (modal NSAlerts, no screen capture here), real-network drops (simulated by killing ssh), tmux < 3.0 behaviour of the new paths.

## 2026-11-30 - E7: Pane and tab interactions (#40-#44)

- **Dividers (#40)**: the canvas hit-tests the one-cell gaps tmux leaves between panes (resize cursor via cursor rects). A drag converts the pointer delta to whole cells and sends `resize-pane -t <pane next to the divider> -x|-y N`; only the newest requested size is kept and one command is in flight at a time, so the layout follows the pointer at the rate tmux answers. No optimistic local layout was needed (tmux's `%layout-change` is quick); revisit if it feels laggy over slow links.
- **Rearranging panes (#41)**: each pane has a grip beside its hover controls (a native view, so no drag-and-drop pasteboard: SwiftTerm views would otherwise be drop targets and paste the payload). Dragging shows a highlighted drop zone on the pane under the pointer: edges -> `join-pane -h|-v [-b] -s src -t dst` (moves the pane beside the target), middle -> `swap-pane`. Only panes in the same window are targets; moving a pane to another tab is not implemented.
- **Tab reordering (#42)**: tabs are draggable (SwiftUI `onDrag`/`onDrop`); dropping on a tab puts the dragged window in that tab's position by a chain of adjacent `swap-window -d` commands (tmux has no insert-at-index), then forces a window-list refresh because tmux does not announce index changes.
- **Zoom (#43)**: the zoomed pane keeps its controls visible (button shows "unzoom") and its tab shows a zoom glyph.
- **Menus and shortcuts (#44)**: `Session` menu plus a replaced Close item, via focused scene values so they act on the key window: New Tab Cmd-T, Rename Tab Shift-Cmd-R, next/previous tab Shift-Cmd-]/[, Cmd-1..9, Split Right Cmd-D, Split Down Shift-Cmd-D, Zoom Shift-Cmd-Return, next/previous pane Cmd-]/[, pane left/right/up/down Opt-Cmd-arrows, Close Pane Cmd-W, Close Tab Shift-Cmd-W. Closing the window is the red button (Cmd-W is the pane, as in a terminal).
- Verified with offscreen UI tests that simulate the mouse events against a real tmux (divider drags both directions, drop zones, stack/swap, tab order, navigation, splits/zoom/close). Not verified: real-pointer feel (grip drag, tab drag preview), menu key equivalents (SwiftUI menu, not exercised offscreen).
- #58 (tmux 3.8 JSON layouts/floating panes) stays open as planned.

## 2026-11-30 - E8: Polish (#46-#50)

- **Themes and fonts (#46)**: seven built-in schemes (TMacs Dark, Solarized Dark/Light, Dracula, Nord, Gruvbox Dark, One Light) with 16 ANSI colours each; chrome colours (tab bar, dividers, overlay cards, tab text) are derived from the scheme, and the window appearance follows its brightness. `Theme` is a lock-protected snapshot readable from any thread; `Preferences` is the only writer. Terminals, canvas, containers, tab bar and overlays update live (observation tracking); a font change re-measures the cell size so panes relayout and tmux is told the new size. Font picker lists installed fixed-pitch families plus the system monospaced font.
- **Preferences (#48)**: SwiftUI `Settings` scene (Cmd-,): Appearance (scheme list with swatches, font, size, live preview), Terminal (cursor shape/blink, scrollback 1k-100k, Option-as-Meta, confirm before closing), Shortcuts (reference list; the shortcuts themselves are not yet user-configurable). Stored in UserDefaults.
- **Scrollback, search, selection, mouse (#47)**: SwiftTerm already provides trackpad scrollback, selection/copy and a find bar (Find... Cmd-F, Next/Previous Cmd-G/Shift-Cmd-G, now in the Edit menu) and sends mouse reports as input, which reach tmux panes through `send-keys`. New: when a pane is shown (first connect or reconnect) its tmux history (up to min(scrollback, 5000) lines) is captured with `capture-pane -S -N` and fed ahead of the visible screen, so scrollback survives reconnects. Alternate-screen apps (vim, less) have no history to restore.
- **Branding (#49)**: icon was done in the previous batch; added a standard About panel with credits and repo link.
- **Release (#50, partly)**: `scripts/make-dmg.sh` (tested locally), `.github/workflows/release.yml` (tag-triggered; imports a Developer ID cert and notarizes when secrets exist, otherwise ad-hoc signs) and `docs/RELEASING.md`. The workflow has never run. **Needs the owner**: Developer ID certificate + notarization secrets, final bundle identifier (still `com.tmacs.TMacs`), and for Sparkle an EdDSA key and a hosted appcast. Sparkle itself is not integrated, so #50 stays open.
- **Test infrastructure**: UI tests share process-wide state (key window, Preferences), so a `.serialUI` test trait (global async gate) now keeps them from overlapping across suites. This explains earlier intermittent failures in the typing and window-resize tests, which had been patched individually.
- Not verified visually: the Settings window, the About panel, and the look of the light themes in a real window (offscreen tests assert colours and layout, not pixels).

## 2026-11-30 - Drag bugs and transparency

User report: dropping a dragged pane did not move it; dragging tabs moved the window; double-clicking the top bar did not zoom the window; wanted blurred transparency.

- **Pane drag**: the grip/drop-zone path worked (a simulated drag moved panes in tests on tmux 3.8) but the user's tmux (2.7) rejects `join-pane` within a single window ("can't join a pane to its own window"), and the error was swallowed. Edge moves are now planned client-side (`LayoutEdit.planMove`: remove the pane from the layout tree giving its space to a neighbour, split the target, reflow so rectangles tile exactly) and applied with `swap-pane -d` (to order the panes) plus `select-layout "<csum,layout>"`, all available in every tmux version. Centre drops still use `swap-pane`. Tests: pure tree-surgery tests over many layouts/moves (tiling invariants, checksum round trip) and a real-tmux test asserting the applied geometry equals the plan. Command failures from the UI are now shown in the tab bar's warning area (`reportError`) instead of being swallowed. Not verified on a real tmux 2.7.
- **Tab drag / window move**: SwiftUI windows are movable by their background, so a drag that started on a tab moved the window instead of starting the tab drag. `isMovableByWindowBackground` is forced off. The tab bar hosting view only accepts clicks inside the frames of tabs and the + button (reported from SwiftUI via a preference key) and passes everything else to the drag strip behind it, which does `performDrag` (move) and, on double-click, the system's title-bar action (zoom, minimise or nothing per `AppleActionOnDoubleClick`). Checked in the real app: `movableByBackground: false`; hit-testing covered by tests. The drag and double-click gestures themselves need a real pointer.
- **Transparency**: Settings > Appearance > Window: opacity 30-100% and "Blur background". Below 100% the window is non-opaque with a clear background; an `NSVisualEffectView` (behind-window blur, HUD material) sits at the back when blur is on. Terminals paint the translucent background (SwiftTerm `nativeBackgroundColor` alpha); panes' containers and the canvas no longer paint a background so it is not applied twice (the canvas paints only the gaps between panes, even-odd). The tab bar uses the same alpha. Pixels not verified here (no screen capture); properties and compositing layers are asserted in tests.

## 2026-12-01 - Contrast and black theme (0.2.1)

- **TMacs Dark** now has a pure black background (the tab bar is lifted slightly lighter than black so it still reads as a bar).
- **Pane borders**: panes now sit in a gutter (the margin and the gaps between panes) of a clearly different colour, derived from the theme by blending toward the foreground until the gutter has >= 1.3:1 contrast against the pane background; each pane gets a 1pt border just outside it (>= 3.4:1 against the pane, >= 2.4:1 against the gutter) and the active pane a 2pt accent ring. They are drawn in the gutter by the canvas so they never cover terminal text (the old inner 1px outline and the faint divider hairline are gone). Tests render the canvas and check the pixels in a dark and a light theme.
- **Readable colours**: every ANSI colour of every theme is moved just far enough to reach 3:1 contrast against its background (so "white" is no longer invisible on light themes, nor "black" on dark ones; colours that were already readable are untouched), and the default text colour to 7:1. Programs that use truecolor/256-colours are covered by a new setting, Settings > Appearance > Text contrast (default 4.5, 1 = off), which uses SwiftTerm's per-cell minimum contrast ratio. Selection colour and caret now follow the theme (selected text is no longer fixed black).
- Pitfall noted while testing: reading a `cacheDisplay` bitmap via `usingColorSpace(.sRGB)` shifts values; read the raw components.

## 2026-12-01 - Pane separation slider (0.2.2)

Inactive panes were still hard to tell apart. Settings > Appearance > **Pane separation** (0-100%, default 60%) now sets how strongly the gutter and pane borders stand out. The gutter's contrast against the pane background runs from 1.15:1 to 3:1; borders reach 3:1 to 9:1 against the pane and 2.2:1 to 3.5:1 against the gutter. Borders now blend toward pure white (dark themes) or black (light themes) instead of toward the text colour, because some themes (Nord, Solarized) have text too close to their background to leave room for a border that stands out from the gutter; the gutter maximum is capped at 3:1 for the same reason (found by the monotonicity test failing for Nord at 100%). Tests cover all themes at several strengths and re-check the rendered pixels at 0%, 60% and 100%. Also de-flaked the scrollback capture test (the shell redraws its prompt between two captures).

## 2026-12-01 - Bell off by default (0.2.3)

The terminal bell (BEL, e.g. readline on Delete at an empty prompt) is now silent by default. Settings > Terminal > Bell: Off (default), Sound, Visual flash, Sound and flash, mapped to SwiftTerm's `bellStyle`. tmux's own bell marker on tabs (the orange dot) is unaffected. Existing installs get the new default too, since the setting did not exist before.

## 2026-12-01 - E9 phase 1: remote file viewer (0.3.0)

Question: could panes render Markdown or host an interactive vim, or should there be a file window? Findings: vim with mouse and tab/buffer plugins already works in a zoomed pane (mouse reports pass through); rich rendering cannot happen inside a pane (it is a terminal fed by tmux, which does not carry images/rich content to control-mode clients), so a native file window it is (epic #79).

- **Access layer** (`RemoteFiles`, #80): plain ssh over the shared ControlMaster running small `sh` snippets: listing parses `ls -lAnL` (portable across GNU and BSD; symlinks followed), reading is `wc -c` + `stat` (GNU `-c`, BSD `-f`) + `head -c N`, with the header and file bytes split at a marker so binary data survives. Paths are shell-quoted, `~` is expanded by the remote shell, errors are mapped (not found, not a directory, permission, connection). Child processes are waited on dispatch threads (see the CI deadlock note). Integration-tested against the test sshd.
- **Window and viewer** (#81, #82): `RemoteFileView` (one window per host+path request): path bar, folders first, hidden-file toggle, click to open. Markdown goes through cmark-gfm (Apple's `swift-cmark`; raw HTML is never passed through, so a remote file cannot inject markup) into a WKWebView with JavaScript disabled and theme-matched CSS; relative links open the target file/folder, relative images are fetched and inlined as data URIs; Preview/Source toggle. Code uses Highlightr (highlight.js via JavaScriptCore) up to 250 KB, plain beyond; images render; binary files are recognised by NUL bytes and not shown; files over 2 MB are cut with a visible notice.
- **From terminals** (#83): Session menu: Browse Remote Files Here (cwd from `#{pane_current_path}`), Open Selected Path (`file:line:col` understood, relative paths resolved against the pane's directory), Open Remote File... Host menu on the home screen: Browse Files.
- Pitfalls: (1) loading HTML with a base URL on an unregistered scheme made macOS pop up "There is no application set to open the URL"; the `tmacs-remote` scheme now has a (failing) WKURLSchemeHandler. (2) Closing a titled NSWindow that is animating crashed the test process (SIGSEGV in `_NSWindowTransformAnimation dealloc`): tests order windows out instead. (3) The test sshd now raises MaxStartups/MaxSessions; the defaults dropped connections when many tests connected at once.
- Verified in the real app (probe): the file window opens and loads a remote Markdown file ("README.md - host"). Not seen: the rendering itself in a real window.
- Phase 2 (editor, #84, polish, #85) is not started.

## 2026-12-01 - E9 phase 2: editor and polish (0.4.0)

- **Bug fixed first**: the viewer showed a thin strip because the content pane's header and text were two sibling views inside an `HSplitView`, which makes every top-level child its own split pane. The detail pane is now a single `VStack` (regression test: the code view must fill most of a 680pt window).
- **Design change from the plan**: the editor is a native `NSTextView` rather than CodeMirror in a WKWebView. CodeMirror 6 needs a bundled JS toolchain (npm packages, a bundler) from the network with no way to review it here; a native editor needs no extra dependency, gives system find, undo, spell/IME and mouse behaviour for free, and Highlightr already provides highlighting. Vim keybindings are not included (a real vim in a zoomed pane covers that).
- **Tabs** (`OpenDocument`, `TabStrip`): a click on a file opens a *preview* tab (italic) that the next file replaces; editing, double-click, or opening from a link keeps it. Dirty tabs show a dot; closing asks Save/Discard/Cancel.
- **Editing** (`CodeEditorView`): Edit/Done per file, line numbers (custom ruler), auto-indent, soft tabs (hard tabs for Makefiles), Shift-Tab outdent, highlighting re-applied 250 ms after typing stops (attribute-only edits, so caret and undo are untouched; skipped above 250 KB), find bar, optional live Markdown preview beside the editor (the page body is swapped in place so scrolling is not lost; JavaScript stays off for page content).
- **Safe saving** (`RemoteFiles.write`): checks size+mtime against what was read (conflict -> alert: Overwrite / Load Theirs / Cancel), writes `.tmacs-save.$$` in the same directory and renames it over the target, restores permissions, falls back to writing in place for symlinks, files owned by someone else and read-only directories, reports permission/directory problems, and handles binary-clean 3 MB payloads. Limits: mtime has one-second resolution, so a same-size change within the same second is not noticed.
- **Encodings and line endings** are preserved (UTF-8, UTF-8 BOM, UTF-16 LE/BE, Latin-1 fallback; CRLF files are edited as LF and written back as CRLF); a character a Latin-1 file cannot hold switches it to UTF-8 and says so.
- **Polish**: files over 2 MB open cut with a "Load All" button (up to 32 MB; editing up to 8 MB, only when complete); the open file is polled every 4 s: a clean buffer reloads automatically (with a notice), a dirty one shows "changed on the server: Load Theirs / Keep Mine"; each host remembers its folder and open tabs (restored lazily: only the active tab is read); the window shows the edited dot and asks before closing with unsaved changes (via a delegate proxy that forwards everything else to SwiftUI's own delegate). Menu: Remote File > Save (Cmd-S), Revert, Edit (Cmd-E), Reload.
- **Not covered**: quitting the app does not ask about unsaved edits (only closing a window does); no new file/rename/delete in the browser; no multi-cursor, no search across files.
- Flaky tests hardened: reconnect (typed before the shell prompt existed). `PTYProcessTests.capturesOutputAndExitCode` failed once under heavy load (output "hello" not seen): not yet investigated.

## 2026-12-01 - File viewer: Source view report and a better browser (0.5.0)

- **"Source shows nothing and loses the buttons"**: could not be reproduced. Checked in the real app (probe: opens a remote window, clicks the Preview/Source control through AppKit, dumps the view tree and counts rendered pixels) with the 0.4.0 build itself and with a 65 KB Markdown file of long table rows: the Source view had the full text, normal frame, the picker was still there and ~1300 text pixels were drawn. Also checked: highlight.js timing on table/prose/list/unmatched-emphasis shapes (0.1-1.0 s up to 120 KB), attribute application strategies (0.3 s), foreground colour coverage of the highlighter output (all characters coloured). The 16 s I saw in one probe was first-use warm-up of the test process, not the code. Hardening done anyway, since freezing the UI is the plausible cause of that symptom: syntax highlighting now runs on its own thread (`HighlightEngine`; text shows plain at once and is coloured when ready), results are applied in one bulk replacement (selection and scroll kept), Markdown source is only coloured up to 40 KB, any language that takes more than 3 s is skipped from then on, and the text and web views report a flexible size so a long file can never size the pane. If it still happens, a screenshot plus the Markdown file (or its size) would help.
- **Browser**: the flat list is now a tree (expand/collapse with the chevron, double-click, Right/Left/Return/Space), with a clickable breadcrumb path (pencil to type one), filter box (folders leading to a match stay visible), reload, up, hidden-file toggle, and a native `NavigationSplitView` with a resizable, collapsible sidebar (the old split view gave the list 480 of 1000 pt). Context menu: open / open in new tab / expand / set as root, **new file, new folder, rename, delete** (files and empty folders only; confirmation; the server's own error shown if it fails), copy path, copy as host:path. Renaming moves open tabs along and is refused while a tab has unsaved changes; deleting closes tabs of the file.
- Server side: `RemoteFiles.makeDirectory/rename/remove` (never overwrite, never delete a non-empty folder; deleting a symlink removes the link).
- Decided against making the file viewer a tab inside the session window: it is its own window by design.
