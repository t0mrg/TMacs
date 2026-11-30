# TMacs

A native macOS client for remote tmux sessions over SSH (tmux control mode, like iTerm2's `-CC`).
See [SPECIFICATION.md](SPECIFICATION.md), [WORKPLAN.md](WORKPLAN.md) and [DEVLOG.md](DEVLOG.md).

## Build

Requires macOS 15+, Xcode, and [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`).

```bash
xcodegen generate
xcodebuild -project TMacs.xcodeproj -scheme TMacs -destination 'platform=macOS' -skipPackagePluginValidation test
```

`-skipPackagePluginValidation` is needed because SwiftTerm ships a build-info plugin that Xcode otherwise asks you to trust interactively.

The Xcode project is generated from `project.yml` and is not committed. Core logic lives in the local Swift package `Packages/TMacsCore` (`cd Packages/TMacsCore && swift test`).

## Run locally

```bash
scripts/build-local-app.sh --open   # builds an ad-hoc-signed build/TMacs.app
```

For now the app asks for an SSH host alias (from `~/.ssh/config`) and a tmux session name. The host must already be in `known_hosts` and authenticate without a prompt (ssh-agent or Keychain). tmux 3.2+ must be on the server's non-interactive `PATH`.

## Integration tests

```bash
Tests/Integration/sshd.sh start      # unprivileged sshd + isolated tmux server on 127.0.0.1:2222
cd Packages/TMacsCore && TMACS_TEST_SSH_CONFIG=$PWD/../../Tests/Integration/.keys/ssh_config swift test
Tests/Integration/sshd.sh stop
```
