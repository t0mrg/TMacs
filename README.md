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
