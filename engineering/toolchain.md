# Toolchain notes

## Swift Testing under the Command Line Tools

The development Mac uses the Command Line Tools (`xcode-select -p` is `/Library/Developer/CommandLineTools`), not Xcode. With Swift 6.4.2, plain `swift test` fails with "plugin for module 'TestingMacros' not found": the tools ship `usr/lib/swift/host/plugins/testing/libTestingMacros.dylib`, but SwiftPM doesn't pass that directory to the compiler.

`scripts/swift-test.sh` adds `-Xswiftc -plugin-path` for that directory when the developer directory is the Command Line Tools, and runs plain `swift test` otherwise (Xcode, the CI runner). `just test`, the pre-push hook and CI all use it. Run focused tests the same way, for example `scripts/swift-test.sh --filter ThrashingDetectorTests`.

Revisit when a toolchain update makes plain `swift test` work under the Command Line Tools.

## Bundling

`uv run --directory scripts` changes the working directory, so paths passed to `bundle.py` must be absolute. The justfile builds them from `justfile_directory()`.
