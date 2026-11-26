# Toolchain notes

## Swift Testing under the Command Line Tools

When `xcode-select -p` points to `/Library/Developer/CommandLineTools` instead of Xcode, plain `swift test` fails under Swift 6.4.2 with "plugin for module 'TestingMacros' not found": the tools ship `usr/lib/swift/host/plugins/testing/libTestingMacros.dylib`, but SwiftPM doesn't pass that directory to the compiler.

`scripts/swift-test.sh` adds `-Xswiftc -plugin-path` for that directory when the developer directory is the Command Line Tools, and runs plain `swift test` otherwise (Xcode, the CI runner). `just test`, the pre-push hook and CI all use it. With Xcode active (`xcode-select -p` is `/Applications/Xcode.app/Contents/Developer`), plain `swift test` also works directly.

The shell's `log` is a zsh builtin; use `/usr/bin/log` (or `just logs`) to read Roche's unified log.

## SwiftUI macros under the Command Line Tools

In the macOS 27 SDK, SwiftUI's `@State` is a macro whose plugin (`SwiftUIMacros`) ships only with Xcode, so a view using `@State` fails to build when only the Command Line Tools are installed. The app keeps transient view state on the `@Observable` `AppModel` instead, which builds under both Xcode and the Command Line Tools. With Xcode installed locally (matching CI), `@State` is available if needed, though keeping CLT compatibility avoids breaking builds on machines without Xcode.

## Bundling

`uv run --directory scripts` changes the working directory, so paths passed to `bundle.py` must be absolute. The justfile builds them from `justfile_directory()`.
