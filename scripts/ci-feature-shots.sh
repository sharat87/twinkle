#!/usr/bin/env bash
# Runs scripts/feature-shots.sh on a GitHub Actions Mac (see
# .github/workflows/feature-shots.yml) and gathers what it made, with what
# helps when it goes wrong, in $RUNNER_TEMP/feature-shots for the artifact.
set -uo pipefail
cd "$(dirname "$0")/.."
out="${RUNNER_TEMP:-/tmp}/feature-shots"
mkdir -p "$out"
{
  sw_vers
  ls -d /Applications/Xcode*.app
  xcode-select -p
  swift --version
  system_profiler SPDisplaysDataType | grep -E "Resolution|Retina|Display Type" || true
} 2>&1 | tee "$out/mac.txt"

status=0
scripts/feature-shots.sh "$@" 2>&1 | tee "$out/log.txt" || status=$?
status=${PIPESTATUS[0]}

screencapture -x "$out/screen-at-end.png" || true
cp docs/features/*.png "$out/" 2>/dev/null || true
cp -R /tmp/twinkle-feature-shots/debug "$out/debug" 2>/dev/null || true
ls -la "$out"
exit "$status"
