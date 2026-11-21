#!/usr/bin/env bash
# Run `swift test`, pointing the compiler at the Swift Testing macro plugin when
# the active developer directory is the Command Line Tools. Xcode finds the
# plugin by itself; the Command Line Tools ship it but SwiftPM doesn't load it.
set -euo pipefail
dev_dir="$(xcode-select -p 2>/dev/null || true)"
plugin="$dev_dir/usr/lib/swift/host/plugins/testing"
if [[ "$dev_dir" == *CommandLineTools* && -d "$plugin" ]]; then
    exec swift test -Xswiftc -plugin-path -Xswiftc "$plugin" "$@"
fi
exec swift test "$@"
