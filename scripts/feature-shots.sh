#!/usr/bin/env bash
# Takes the screenshots on docs/features.html, light and dark, from a real
# Twinkle: a test profile of the unsafe build (see AGENTS.md), never your own.
#   scripts/feature-shots.sh            every shot
#   scripts/feature-shots.sh hints tab-list   just these
# Writes docs/features/<name>-light.png and -dark.png.
#
# It needs Screen Recording for the app you run it from (Terminal, iTerm,
# your agent's shell): macOS asks the first time, or turn it on in System
# Settings › Privacy & Security › Screen & System Audio Recording, then run
# it again. It loads real sites (Wikipedia, Hacker News, httpbun.com, GitHub,
# adblock.turtlecute.org, httpforever.com, EFF's Cover Your
# Tracks), and Twinkle's window comes to the front now and then, so leave the
# Mac alone while it runs (about eight minutes). When it's done, look the pictures over: a shot taken
# before a page finished loading is easy to spot, and easy to retake by name.
set -euo pipefail
cd "$(dirname "$0")/.."

profile=/tmp/twinkle-feature-shots
out=docs/features
mkdir -p "$out" .build

# A fresh profile each time, so the tab list and history are the same.
if [[ -f "$profile/instance.lock" ]]; then
  pid="$(lsof -t "$profile/instance.lock" 2>/dev/null || true)"
  [[ -n "$pid" ]] && kill $pid 2>/dev/null && sleep 2
fi
rm -rf "$profile"
mkdir -p "$profile"
cat > "$profile/settings.json" <<JSON
{
  "containers": {
    "Personal": { "id": "$(uuidgen)", "color": "#3B82F6" },
    "Work": { "id": "$(uuidgen)", "color": "#F97316" },
    "Agent": { "id": "$(uuidgen)", "color": "#10B981", "appleScriptEnabled": true }
  },
  "unloadTabsAfterMinutes": 1
}
JSON

tool=.build/window-info
[[ -x "$tool" && "$tool" -nt scripts/window-info.swift ]] || swiftc -O -o "$tool" scripts/window-info.swift

./build.sh release run --unsafe --profile "$profile"
for _ in $(seq 1 40); do [[ -f "$profile/instance.lock" ]] && break; sleep 0.5; done
pid="$(lsof -t "$profile/instance.lock" 2>/dev/null | head -1 || true)"
[[ -n "$pid" ]] || { echo "Twinkle didn't start with the profile in $profile." >&2; exit 1; }

d() { TWINKLE_PROFILE="$profile" ./debug.sh "$@" >/dev/null; }
state() { plutil -extract "$1" raw -o - "$profile/debug/state.json" 2>/dev/null || true; }
# Waits (up to $1 seconds) for the tab in front to finish loading.
loaded() {
  local i sel
  for i in $(seq 1 "${1:-20}"); do
    d; sel="$(state selected)"
    [[ -n $sel && "$(state "tabs.$sel.loading")" == false ]] && return 0
    sleep 1
  done
}
# open_tab <url> <container> [seconds to wait after it loads, for late images]
open_tab() { d open "$1" "${2:-}"; sleep 1; loaded 25; sleep "${3:-2}"; }
front() { d applescript "activate"; sleep 0.5; }

# One window, the same size every time: wide enough for the tab list and a
# page, small enough that the text stays readable on the page's cards.
d applescript "set bounds of window 1 to {120, 120, 960, 680}"
# Once through dark and back, so the first shot's dark one isn't half-drawn.
d appearance dark; sleep 2; d appearance system; sleep 1

# window: the window alone, no shadow. screen: what's on screen over the
# window, for panels that float above it (address suggestions, ⌃Tab list).
capture() {
  local file=$1 how=$2 info id x y w h
  info="$("$tool" "$pid")"
  read -r id x y w h <<<"$info"
  local base=""
  [[ -n ${SHOTS_DEBUG:-} ]] && base="$SHOTS_DEBUG/$(basename "$file" .png)"
  if [[ $how == screen ]]; then
    screencapture -x -R "$x,$y,$w,$h" "$file"
    # The window alone too, without what floats over it.
    [[ -n $base ]] && screencapture -x -o -l "$id" "$base-window.png"
  else
    screencapture -x -o -l "$id" "$file"
  fi
  # With SHOTS_DEBUG=<folder>: WebKit's own picture of the page at the same
  # moment, and Twinkle's state, beside the shot (for
  # scripts/composite-feature-shots.py).
  if [[ -n $base ]]; then
    d; sleep 1
    cp "$profile/debug/state.json" "$base-state.json" 2>/dev/null || true
    cp "$profile/debug/page.png" "$base-page.png" 2>/dev/null || true
    cp "$profile/debug/page-error.txt" "$base-page-error.txt" 2>/dev/null || true
  fi
}

# shot <name> [window|screen] [command to run again before each picture]
shot() {
  local name=$1 how=${2:-window} again=${3:-} look
  for look in light dark; do
    front
    [[ -n $again ]] && eval "$again"
    d appearance "$look"
    sleep 2.5
    capture "$out/$name-$look.png" "$how"
    echo "  $out/$name-$look.png"
  done
  d appearance system
}

# The shots named on the command line, or all of them.
only=" $* "
want() { [[ -z "${only// /}" || $only == *" $1 "* ]]; }

close_tab() { d action closeCurrentTab:; sleep 0.5; }

echo "Opening the tabs every shot has in its tab list…"
front
open_tab "https://github.com/sharat87/twinkle/pulls" Personal
open_tab "https://news.ycombinator.com/" Personal
open_tab "https://en.wikipedia.org/wiki/WebKit?banner=none" Personal
open_tab "https://developer.apple.com/documentation/webkit/wkwebview" Work 4
open_tab "https://httpbun.com/" Personal
d menu "Tools/Download Filter Lists Now" || true
# A new profile starts with an empty tab; leave it out of the shots.
d; if [[ -z "$(state tabs.0.url)" ]]; then d select 0; d action closeCurrentTab:; sleep 1; fi
started=$SECONDS

if want containers; then
  echo containers
  open_tab "https://en.wikipedia.org/wiki/HTTP_cookie?banner=none" Work
  shot containers; close_tab
fi

if want copy-cookies; then
  echo copy-cookies
  open_tab "https://httpbun.com/cookies/set?session=only-this-site" Personal
  d menu "Tools/Copy Site Cookies to Container/Work"; sleep 1; loaded 15
  shot copy-cookies; close_tab; close_tab
fi

if want sign-in-ask; then
  echo sign-in-ask
  # As `aws login` would: a link from another app that looks like a sign-in.
  d external "https://signin.example.com/oauth/authorize?client_id=cli&response_type=code&redirect_uri=http%3A%2F%2F127.0.0.1%3A8400%2Fcallback"
  sleep 2; front
  shot sign-in-ask
  d press "{escape}"; sleep 1
fi

if want tracking-parameters; then
  echo tracking-parameters
  open_tab "https://httpbun.com/get?q=twinkle&utm_source=newsletter&utm_medium=email&fbclid=IwAR2xYz" Personal
  shot tracking-parameters; close_tab
fi

if want gpc; then
  echo gpc
  [[ "$(sw_vers -productVersion | cut -d. -f1)" -ge 27 ]] || echo "  (macOS 27 or later sends Sec-GPC; this Mac doesn't, so the header won't be in the shot)"
  open_tab "https://httpbun.com/headers" Personal
  shot gpc; close_tab
fi

if want https-first; then
  echo https-first
  open_tab "http://httpforever.com/" Personal 4
  # Loaded again in each look: the warning's text takes its colours when
  # it's made, and keeps them through a switch between light and dark.
  shot https-first window 'd action reloadPage:; sleep 1; loaded 20; sleep 1'; close_tab
fi

if want hints; then
  echo hints
  open_tab "https://news.ycombinator.com/news" Personal
  d press "{cmd-i}"; sleep 1
  shot hints
  d press "{escape}"; close_tab
fi

if want recent-tabs; then
  echo recent-tabs
  d select 3; sleep 1; d select 1; sleep 1; d select 4; sleep 1
  front
  d key ctrl-tab; sleep 0.3; d key ctrl-tab; sleep 0.8
  shot recent-tabs screen
  d key ctrl-up
fi

if want address-bar; then
  echo address-bar
  front
  d type "ghpul"; sleep 1
  shot address-bar screen
  d key escape
fi

if want tab-list; then
  echo tab-list
  d select 2; sleep 2
  shot tab-list
fi

if want status-code; then
  echo status-code
  open_tab "https://httpbun.com/status/418" Personal
  shot status-code; close_tab
fi

if want monospace; then
  echo monospace
  open_tab "https://en.wikipedia.org/wiki/IDN_homograph_attack?banner=none" Personal
  shot monospace; close_tab
fi

if want zoom; then
  echo zoom
  open_tab "https://en.wikipedia.org/wiki/Page_zooming?banner=none" Personal
  d action zoomIn:; sleep 0.5; d action zoomIn:; sleep 1.5
  # "Zoom 125%" shows at the foot of the tab list for a few seconds.
  shot zoom window 'd action zoomOut:; sleep 0.5; d action zoomIn:; sleep 1'; close_tab
fi

if want ads; then
  echo ads
  open_tab "https://adblock.turtlecute.org/" Personal 20
  shot ads; close_tab
fi

if want trackers; then
  echo trackers
  open_tab "https://coveryourtracks.eff.org/" Personal
  d press "{cmd-i}"; sleep 0.8; d press "test"; sleep 0.3; d press "{return}"
  sleep 75
  # A taller window, for the verdict under the logo.
  d applescript "set bounds of window 1 to {120, 40, 960, 740}"; sleep 3
  shot trackers
  d applescript "set bounds of window 1 to {120, 120, 960, 680}"; sleep 1; close_tab
fi

if want agent-recordings; then
  echo agent-recordings
  d applescript 'set t to new tab "https://en.wikipedia.org/wiki/Special:Random?banner=none" in container "Agent"
wait for t
note "Looking for a random article to read" in t
snapshot t
do JavaScript "return twinkle.scroll(\"down\")" in t
wait for t timeout 5
close t'
  sleep 2
  d action showRecordings:; sleep 1; loaded 15
  shot agent-recordings; close_tab
fi

if want idle-tabs; then
  echo idle-tabs
  # Tabs in the background unload after a minute here (settings.json above);
  # the check runs once a minute.
  wait=$(( 150 - (SECONDS - started) ))
  (( wait > 0 )) && { echo "  waiting ${wait}s for background tabs to unload"; sleep "$wait"; }
  d select 2; sleep 3
  shot idle-tabs
fi

echo "Done. Quitting the test Twinkle and deleting its profile."
kill "$pid" 2>/dev/null || true
sleep 2
rm -rf "$profile"
