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
  echo "SDK $(xcrun --sdk macosx --show-sdk-version)"
  system_profiler SPDisplaysDataType | grep -E "Resolution|Retina|Display Type" || true
} 2>&1 | tee "$out/mac.txt"

# GitHub's Macs may have no Xcode with the macOS 27 SDK yet. Twinkle's few
# macOS 27 calls (each behind #available, so they never run on macOS 26) are
# taken out of this throwaway build so it compiles; nothing is committed.
sdk="$(xcrun --sdk macosx --show-sdk-version | cut -d. -f1)"
if (( sdk < 27 )); then
  echo "macOS $sdk SDK: leaving out the macOS 27 calls for this build" | tee -a "$out/mac.txt"
  perl -0pi -e 's/^\s*if #available\(macOS 27, \*\) \{ item\.preferredImageVisibility = \.visible \}\n//mg' \
    Sources/Twinkle/AppDelegate.swift
  perl -0pi -e 's/preferences\.globalPrivacyControlEnabled = true/_ = preferences/;
               s/if #available\(macOS 27, \*\), !\(action\.navigationType == \.other && webView\.isLoading\) \{/if false {/;
               s/preferences\.alternateRequest = request/_ = request/' Sources/Twinkle/Tab.swift
  git diff --stat | tee -a "$out/mac.txt"
fi

mkdir -p "$out/debug"
SHOTS_DEBUG="$out/debug" scripts/feature-shots.sh "$@" 2>&1 | tee "$out/log.txt"
status=${PIPESTATUS[0]}

screencapture -x "$out/screen-at-end.png" || true
# The page into each window capture, and the spotlights (see that script).
mkdir -p "$out/raw"
cp docs/features/*.png "$out/raw/" 2>/dev/null || true
cp -R "$out/debug" "$out/raw/debug"
python3 -m pip install --quiet --break-system-packages pillow 2>&1 | tail -1 || true
python3 scripts/composite-feature-shots.py "$out/raw" "$out" | tee -a "$out/log.txt"
rm -rf "$out/raw"
ls -la "$out"
# The pictures again, as base64 in the log, for reading them where the
# artifact can't be downloaded: between "=== <file>" and "=== end" lines.
for f in "$out"/*.png "$out"/debug/*-page.png; do
  [[ -f $f ]] || continue
  echo "=== ${f#"$out"/}"; base64 -b 76 -i "$f"; echo "=== end"
done
exit "$status"
