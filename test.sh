#!/usr/bin/env bash
# Runs the TwinkleCore tests. With only the Command Line Tools installed (no
# Xcode), SwiftPM doesn't find the swift-testing macro plugin on its own.
set -euo pipefail
cd "$(dirname "$0")"
# SwiftPM runs Package.swift inside its own sandbox-exec, which fails with
# EPERM when we're already inside a Seatbelt profile (e.g. Lilac's write watch).
swift_flags=()
if ! sandbox-exec -p '(version 1)(allow default)' /usr/bin/true 2>/dev/null; then
  swift_flags+=(--disable-sandbox)
fi
plugins=/Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing
if [[ -d "$plugins" ]]; then
  exec swift test ${swift_flags[@]+"${swift_flags[@]}"} -Xswiftc -plugin-path -Xswiftc "$plugins" "$@"
fi
exec swift test ${swift_flags[@]+"${swift_flags[@]}"} "$@"
