# <img src="docs/icon.png" alt="" width="40" align="absmiddle"> Twinkle

A minimal web browser for macOS, built on the system's WebKit. Small on purpose: no toolbar, no preferences window, just your tabs and the page.

- Built on system WebKit. Not Chromium.
- Light and fast.
- HTTPS first. If that fails, a warning with a button to load it over HTTP, as in Chrome. Plain HTTP pages say "Not Secure".
- Containers with distinct cookiejars, like Firefox. A single site's cookies can be copied from one to another.
- Sign-in links from other apps (`aws login` and the like) ask which container to open in. Reopening a link in another container starts from its original address, not where it redirected.
- MRU tab switching like Firefox, SublimeText, iTerm2 etc.
- Hints mode, like Pentadactyl or Vimium, with Cmd-I. Cmd-Shift-I focuses the text field you last typed in, or the first one.
- Address bar in monospace font, so look-alike letters are easy to tell apart.
- Settings and bookmarks are JSON files, no extra UI. Auto-reload on focusing Twinkle.
- Window title has the URL host like `Title (host)` so KeepassXC's auto-type can work well.
- Everything is under the menubar. No command palette & toolbar icon buttons. Use a fuzzy searcher for menubar via Alfred or Raycast, or ⌘? to search the menus and see their shortcuts.
- Shortcuts configurable in macOS settings.
- Permissions are denied, never prompted for. Camera and mic can be allowed per site, each on its own, from the Tools menu. Screen capture never.
- Passkeys and security keys always rejected, both setting up and signing in, with no prompt.
- Tabs on the right side.
- No MCP. There's AppleScript support, which your agent can use, only in the containers you open to it (and temporary ones it makes).
- What an agent does in a tab is recorded, with screenshots, to look through later: Tools › Agent Recordings.
- Idle tabs unload to keep a low footprint.
- Shows response status code, like `200 OK` next to address bar.
- Of course, ad & tracker blocking. Cookie banners hidden too, with EasyList's cookie list.
- Tracking parameters (`utm_source`, `fbclid`, `gclid` and the like) are taken off addresses before the page loads, and off links you copy with Copy Link.
- Sends Global Privacy Control (`Sec-GPC: 1`), asking sites not to sell or share your data (macOS 27 and later).

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/screenshot-dark.png">
  <img alt="Twinkle showing Apple's WKWebView documentation in a Work container, with the tab list on the right" src="docs/screenshot-light.png">
</picture>

## Build and run

No packaged builds or Homebrew cask yet: I haven't paid for Apple Developer Program membership, so I can't sign and notarize an app for easy installation. For now, build from source using the instructions below; easiest is to ask your coding agent to do it.

Needs macOS 14+ and Swift 6 (the Command Line Tools are enough; Xcode isn't needed).

Twinkle runs in the App Sandbox, signed with a code signing identity of your own, so macOS keeps its cookies, site data and history from other apps (they'd otherwise be plain files any script could read). Make the identity once per Mac:

```sh
scripts/make-signing-identity.sh   # "Twinkle Local Signing", in your login keychain
```

The first build then asks for your login password so `codesign` can use it; choose Always Allow. The private key stays in your keychain; never copy or commit it. Without the identity `./build.sh` won't build, and an unsandboxed or ad-hoc signed Twinkle won't start.

```sh
./build.sh            # release build → build/Twinkle.app
./build.sh debug run  # debug build, then (re)launch it
./test.sh             # tests for TwinkleCore
```

Twinkle › Restart Twinkle quits and opens the app again, so a rebuild with `./build.sh` takes effect when you're ready.

`--profile <folder>` runs a separate Twinkle that keeps everything in that folder, with its own cookies and filter lists, for testing without touching your own: `./build.sh release run --profile <folder>`. The sandbox only allows profile folders under `/tmp`.

`--unsafe` (only with `--profile`) builds `build/Twinkle Unsafe.app` instead, ad-hoc signed so no password is asked for: handy for agents and scripts. It's still sandboxed, but as a different app (`dev.twinkle.Twinkle.unsafe`) with its own container, so it can't reach your Twinkle's cookies or data, and it won't start without a profile.

## Files

Everything lives in Twinkle's sandbox container, in `~/Library/Containers/dev.twinkle.Twinkle/Data/Library/Application Support/Twinkle/`. The first time another app (your text editor, say) opens one of these, macOS asks whether it may access Twinkle's data.

| File | What |
|---|---|
| `settings.json` | Filter lists, your containers, and settings per domain (`zoom`, `adBlockingOff`, `allowPopups`, `allowCamera`, `allowMicrophone`, `keepTrackingParameters`, `container`). Missing keys take defaults. |
| `session.json` | Open tabs, restored at launch. |
| `tab-history/` | Each open tab's back/forward list (with scroll positions and form contents), one file per tab named by its id in `session.json`, so tabs come back with their Back and Forward. |
| `filters/custom.txt` | Your own filter rules. |
| `filters/cache/` | Downloaded filter lists, refreshed every 4 days. |
| `bookmarks.json` | Bookmarks (yours, and imported), searched by the address bar. |
| `history.sqlite` | Pages visited (address, title, visits, last visit), kept 180 days. Not written for temporary containers. History › Clear History empties it. |
| `recordings/` | What agents did through AppleScript: a folder each, with `steps.jsonl` and screenshots, kept 14 days. |
| `site-icons/` | Site icons for the tab list, small PNGs per host and appearance. Not written for temporary containers. |

The Twinkle menu opens each of these. WebKit keeps each container's site data in the container's `Library/WebKit/`. When a container is gone from `settings.json`, its cookies and site data are deleted at the next launch.

Downloads go to `~/Downloads`: that's all the sandbox lets Twinkle write.

If Twinkle can't open a local page, choose **Grant explicit access to folder** on the error page. Confirm the file's containing folder to retry. Twinkle remembers read access to that folder and its contents across restarts. To forget a folder, quit Twinkle and remove its entry from `folder-access.json` in the Twinkle data folder. Test profiles don't save grants. In the regular app, containers open to AppleScript can't load local files. For those, serve the page on localhost instead.

### settings.json

```json
{
  "filterLists": [
    "https://easylist.to/easylist/easylist.txt",
    "https://easylist.to/easylist/easyprivacy.txt",
    "https://secure.fanboy.co.nz/fanboy-cookiemonster.txt"
  ],
  "unloadTabsAfterMinutes": 30,
  "monospaceFont": "Monaco",
  "monospaceFontSize": 18
}
```

Searches go to DuckDuckGo, and there's no search setting: use DuckDuckGo's `!bang`s (`!g swift`, `! swift` for the first result) or, for keyword searches, Alfred or Raycast.

`domains` holds settings per domain (`zoom`, which ⌘+ and ⌘- remember, `adBlockingOff`, `allowPopups`, `allowCamera`, `allowMicrophone`, `keepTrackingParameters`, and `container` by container name): `"domains": {"example.com": {"zoom": 1.25, "adBlockingOff": true, "container": "Default"}}`. An entry covers its subdomains, the most specific one winning. `"*"` sets defaults across all sites: `"*": {"adBlockingOff": true}` turns ad blocking off everywhere except sites with `"adBlockingOff": false`, and `"*": {"zoom": 1.1}` sets a default zoom level for all URLs. `allowCamera` and `allowMicrophone` are the exception: `"*"` is ignored for them.

Tracking parameters come off links, typed addresses and redirects, but not form posts or back/forward. The list is built in (see `Sources/TwinkleCore/TrackingParameters.swift`); `"keepTrackingParameters": true` leaves a site's addresses alone, and on `"*"`, every site's.

The third filter list hides cookie banners (and blocks the scripts behind many of them), which is as good as declining them: nothing is accepted. A few sites leave a dimmed page behind, and "pay or accept" walls are left alone, as a subscription offer. It's an ordinary list: remove it from `filterLists` to see banners again.

`unloadTabsAfterMinutes: 0` keeps every tab loaded. `monospaceFont` and `monospaceFontSize` (CSS pixels) are what pages asking for `monospace` get, and what plain text and JSON are shown in; they apply to tabs opened after the change. The window title ends in ` (host)` so KeePassXC auto-type can match on it.

### Camera and microphone

A site that asks for the camera or microphone is refused without a prompt, with a line at the bottom of the tab list saying so (its tooltip says how to allow it). Tools › Allow Camera for This Site and Allow Microphone for This Site let it, each on its own, so an ID check that takes your photo needn't get the mic (they're `"allowCamera": true` and `"allowMicrophone": true` in `domains`). A page that asks for both at once needs both. Turning one off stops it right away.

A frame from another site, as some ID checks are, needs its own domain allowed as well as the page's: add it to `domains` yourself. Containers open to AppleScript never get either, whatever the site: an agent would be the one using them.

macOS also asks, once each, whether Twinkle may use the camera and microphone at all. That's usually when you first allow a site, but can be when any site first asks, since WebKit checks with macOS before Twinkle. Saying yes there doesn't allow the site.

A tab using them has a red camera or microphone icon in the tab list, crossed out while muted. Only the tab in front of its window can use them: switch to another and they're muted, with the call still going, until you come back. Switching to another window or app doesn't mute them.

Tools › Camera chooses the camera pages get, for Twinkle only. Tools › Microphone changes the Mac's sound input, as in System Settings › Sound, for every app: WebKit has no setting of its own for it. A page can still offer its own choice of either, as Google Meet does.

### Importing from Safari

File › Import from Safari… copies Safari's history, bookmarks and cookies in. macOS keeps those behind Full Disk Access, so first add Twinkle under System Settings › Privacy & Security › Full Disk Access (the import offers to open it), quit and reopen Twinkle, and import. Turn the access off again afterwards if you like.

- History is merged into `history.sqlite`: visits add up, pages older than 180 days are left out.
- Bookmarks go into `bookmarks.json` (title, address, folder), which the address bar searches above history. There's no bookmarks bar; edit the file to change them.
- Cookies go into the container their site always opens in, or the first container. Expired ones are skipped.

### Importing from Chrome

File › Import from Chrome… does the same from a Chrome profile (it asks which, if there are several). macOS keeps Chrome's files behind Full Disk Access too. Chrome encrypts its cookies with a key in your login Keychain, so macOS asks whether Twinkle may use "Chrome Safe Storage": Allow is enough, and Deny imports everything but the cookies. Session cookies are left out, as they'd end when Twinkle quits.

### Bookmarks files

History › Import Bookmarks… reads the HTML bookmarks file every browser exports (folders are flattened), and History › Export Bookmarks… writes `bookmarks.json` out as one, for other browsers to import.

A bookmark can name the container it opens in, which wins over the site's own `container` in `domains`:

```json
[{"title": "Work mail", "url": "https://mail.google.com/", "container": "Work"}]
```

Picking it in the address bar (or typing its exact address) opens it in that container: in the current tab if that's already the container, or else in a new tab next to it (in place of an empty one). The tab then keeps that site in its container. Links to it from other apps (Alfred included) open there too, or bring forward a tab already showing it in that container. An unknown container name is ignored.

Running it again only adds what's new.

### The address bar

Type and suggestions appear under the field: open tabs and history, matched fuzzily like Sublime Text, so the letters need only appear in order (`ghpul` finds github.com/…/pulls, `devswui` the SwiftUI docs). Matches that start words or run together rank higher, then pages visited often and lately, and site roots before deep links. Addresses are matched without their `?query`, so tracking parameters don't match everything; search result pages still match by title.

When what you type is the start of an address you've visited, it's completed inline (`git` → `git|hub.com`); keep typing to replace the completion, ⌫ to drop it.

↑/↓ choose, ↩ opens (or switches to an open tab), ⌘↩ opens in a new tab, ⇥ puts the chosen address in the field to edit, ⎋ closes. The first row is always what the field says: the completed address, or a search.

History is searched in memory (read from `history.sqlite` once), so typing never waits on the disk: about 2 ms a keystroke with the list redrawn, and under 10 ms to search 50,000 pages.

### Containers

They're the `containers` object in settings.json: each container name is a key, and its value has `id` (keys the cookie jar; keep it), `color`, and optional `appleScriptEnabled` (defaults to `false`). Every tab is in a container. They're listed in the file's order, and the first one is the default: where new windows, links from other apps and imported cookies go, unless a site or bookmark says otherwise. File › New Container… adds one at the end. A settings.json without any containers has an error, like any other: it isn't applied, and none of their data is deleted.

```json
{
  "containers": {
    "Default": { "id": "E00727EE-…", "color": "#3B82F6" },
    "Work": { "id": "8BB4415B-…", "color": "#F97316" }
  },
  "domains": {
    "example.com": { "container": "Default" },
    "mail.example.com": { "container": "Work" },
    "corp.io": { "container": "Work" }
  }
}
```

A `domains` entry covers its subdomains, and the most specific entry wins: here `mail.example.com` opens in Work and the rest of `example.com` in Default. `""` undoes a parent domain's assignment, letting a subdomain open in whichever container its tab is in. Tools › Always Open This Site In sets it from the menu: a container, or Any Container to unassign. A link or redirect to an assigned site moves to its container: a fresh tab is replaced, a tab with history keeps its page and the site opens beside it. Form posts, reloads, back/forward and pop-ups (sign-in windows talk to their opener) never move. Nor does a tab you put somewhere yourself with Reopen in Container, Duplicate, Reopen Closed Tab or a restored session.

A link from another app opens in the first container unless its site is assigned. One that looks like an OAuth sign-in (it has `client_id`, and `redirect_uri` or `response_type`) asks first, if there is more than one container, before loading anything: ↑/↓ or Tab and Return, the start of a container's name and Return, or just its number, as in `⌃⌘1`–`9`. Escape closes the tab. Where it redirects stays in the container you chose. Until you go elsewhere in a tab another app opened, Reopen in Container starts from the link it was given, so a sign-in that redirected starts afresh.

Tools › Copy Site Cookies to Container copies the cookies of the current tab's site (its whole registrable domain, so `app.example.com` copies all of `example.com`) from the tab's container to another, then opens the page there. It's for handing one sign-in to a container without what it was signed in with: sign in to a site with Google in one container, and copy just that site to the one your agent uses. Cookies of the same name there are replaced. Only cookies are copied, as WebKit can't copy other storage, so a site that keeps its session in local storage or IndexedDB will be signed out there.

Tools › Sites with Data in This Container lists every site the tab's container has cookies or storage for (not just caches), to check what's in it.

### AppleScript

The application and each window expose `tabs` (so `tab id "…"` finds a tab in any window), a window its `active tab`, with tab properties `id`, `URL`, `title`, `name` (alias of `title`), `container` (its name), `loading`, `frames` and `dialog` (both below). Any tab's properties can be read, Chromium-style, which is what launchers like Alfred ask for:

```applescript
tell application "Twinkle" to get {URL, title} of active tab of front window
```

Everything else (opening tabs, setting a tab's `URL`, `close`, `do JavaScript`, `snapshot`, `answer dialog`, `screenshot`) works only in containers with `"appleScriptEnabled": true` in settings.json, and in temporary containers a script made. Each such command reads settings.json again first, so turning it on takes effect right away. A script can't touch your other containers' pages or cookies, and sites assigned to other containers don't pull its tabs out.

```applescript
tell application "Twinkle"
  set t to new tab "https://example.com"                 -- a new temporary container
  set u to new tab "https://example.org" in container "Agent"
  do JavaScript "return document.title" in t             -- an async function body: return, await
  set URL of t to "https://example.net"
  wait for t                                              -- true once loaded, false after 30 s
  snapshot t                                              -- the page as text, [1] link "More information…"
  do JavaScript "return twinkle.click(1)" in t
  wait for t timeout 10
  set png to screenshot t with marks                      -- base64 PNG text, the snapshot's numbers drawn on
  close t
end tell
```

`search "query"` (optionally `limit 10`; default 30) searches bookmarks and history as the address bar does, best first, and gives each page's `title`, `URL` and whether it's `bookmarked`. Like reading tabs, it's allowed for any script macOS lets in.

`new tab` opens in the background (requiring a full URL with scheme); pass `in container` an AppleScript-enabled container name (case-insensitive) or a script-created temporary container name (like `"Temporary 2"`, from `container of t`) to share its cookies. `do JavaScript` returns text, numbers and booleans as they are, anything else as JSON text; pages' Content Security Policies don't apply. It runs in Twinkle's own script world: the page's DOM, but none of the page's JavaScript, so the page can't see it or change the built-ins it uses. Add `with page world` to run in the page's world instead, to reach the page's own variables. Page sizes are the window's, even for a tab never shown.

`agent guide` gives an agent all it needs to drive Twinkle, in Markdown; the dictionary points agents to it. `snapshot t` gives the page as text for an agent to read: `[12] button "Add to cart"` (role, name, state) for each thing to act on, plain lines for text, `#` lines for headings, and `*` for what's new since the last snapshot of the page, after an element's number or before text. It covers what's near the screen; `with all` for the whole page, `in frame` for a frame. An Amazon search page is about 7 KB of snapshot, against 1.5 MB of HTML. In Twinkle's world, `do JavaScript` has `twinkle.click(n)`, `fill(n, text)`, `select(n, option)`, `press(key, n)`, `scroll(where)`, `read(n)` and `el(n)` for the snapshot's numbers, which only that world knows. `click` clicks after returning, so a click that loads another page doesn't fail the script, and `fill` types as the editor does, which frameworks like React pick up.

`do JavaScript` fails, not hangs, if the page goes away before the script returns: to click something that loads another page, click in a `setTimeout` and return, then `wait for` the tab. `wait for` returns once the page has loaded and no other load has started for half a second, so a load a click started just now counts; give it a `timeout` in seconds (default 30) and it returns false when that runs out.

A page's alert, confirm or prompt holds back every script's result until it's answered, so `do JavaScript` fails when one comes up, saying so. `dialog of t` is its message (empty when there's none), and `answer dialog true in t` answers OK, `false` Cancel, and text answers a prompt with that text.

`frames of t` lists the addresses of the page's frames, and `do JavaScript "…" in t in frame "pay.example"` runs in the latest frame whose address has that text in it, even a frame from another site, out of the page's own reach. Frames announce themselves as they load, so a page loaded before its container allowed AppleScript needs a reload first.

`screenshot t` gives what's on screen of the page as a PNG in base64 text (`osascript … | base64 -d > page.png`), even for a tab in the background or with Twinkle hidden. `with marks` draws the last snapshot's numbers on it, on the image only, never on the page.

A script-made tab unloads when idle like any other (each script command counts as use); `do JavaScript` on one that has unloaded fails and starts it loading again, so `wait for` it and run the script again.

Scripts click and type through the page's DOM, so the page sees `isTrusted: false` events; most sites don't mind.

macOS asks once per app (Terminal, your agent) before it may script Twinkle.

### Agent recordings

What a script or agent does in a tab is recorded, for you to look through later, like a Playwright trace: each command in order, with its script and result, the page before and after it, and a box around what it clicked or typed in. Tools › Agent Recordings lists them by day, in a tab; in a recording, ↑/↓ go through the steps and ←/→ switch between before and after. `note "Comparing the two cheapest" in t` adds the agent's own words, and `agent guide` asks agents to use it.

It's always on, starting with a script's first command in a tab (reading tabs' addresses and titles doesn't count), and covers the temporary containers scripts make, though those otherwise leave no history. Recordings are kept for 14 days, or 2 GB, only in Twinkle's sandbox container. Scripts can't read them: the pages open only in a container of their own, closed to AppleScript.

Passwords typed into password fields are blanked in the steps, where they can be told apart. Anything else on the page is in its screenshots, including what you type there yourself while an agent is at work. To delete a recording, delete its folder (Twinkle › Show Twinkle Folder).

### Alfred

`t <query>` in Alfred searches Twinkle's bookmarks (★) and history (🕒), using `search` above; ↩ opens the page in Twinkle, ⌘C copies its address. Twinkle has to be running. Build and import it with:

```sh
scripts/make-alfred-workflow.sh install   # build/Twinkle.alfredworkflow, opened in Alfred
```

The workflow lives in `alfred/`; run that again after changing it, and Alfred offers to update the one it has. Its `bundleid` variable picks the Twinkle to ask (`dev.twinkle.Twinkle.unsafe` for the test build). macOS asks once before Alfred may script Twinkle.

## Keys

| | |
|---|---|
| `⌘N` new window · `⌘T` new tab (same container) · `⌃⌘1`–`9` new tab in container · `⌥⌘T` new temporary container | `⌘W` close · `⇧⌘T` reopen closed tab · `⇧⌘N` reopen closed window · `⌘P` print (or Save as PDF, from the print panel) |
| `⌘L` address · `⌘I` follow link · `⇧⌘I` focus first field (or the last one typed in) · `⌘F` find · `⌘G` / `⇧⌘G` next / previous | `⌘[` / `⌘]` back / forward · `⌘E` the tab's back/forward list (↑/↓ and Return, or click) · `⌘R` reload · `⇧⌘R` reload from origin |
| `⌃Tab` recently used tabs (hold `⌃`, tap Tab to go further back or click a tab, `⇧` reverses, Escape cancels) · `⇧⌘]` / `⇧⌘[` next / previous tab · `⌘1`–`⌘9` jump · `⇧⌘↑` / `⇧⌘↓` move tab up / down | `⌘+` (or `⌘=`) / `⌘-` / `⌘0` zoom, remembered per site · `⌃⌘S` tab list |
| `⌥⇧⌘⌫` clear cookies and data for this site (Tools menu): everything the tab's container holds for the site, then a reload. For sign-ins that get stuck, like AWS. | `⇧⌘C` copy the page's address · `⌥⇧⌘C` copy it as a Markdown link, `[title](address)` |

File › Show QR Code shows the page's address as a QR code, to open it on a phone with its camera; File › Share… is macOS's share sheet (AirDrop, Messages, Notes). Neither has a shortcut; give them one in System Settings.

Drag a tab between windows to move it without reloading the page. Drag it within a tab list to reorder it. Drag the blank space in the tab list (above, around or below the tabs) to move the window.
Window › Move Tab to New Window and Window › Move Tab to Window do the same moves from the menu.

⌘-click or middle-click a link to open it in a background tab in the same container; add ⇧ to switch to it. Middle-click a tab to close it. Right-click a tab to reopen it in another container (or a new temporary one), or to unload it now.

## Code

```
Sources/TwinkleCore/   Foundation only: settings, containers, session, address
                       parsing, window titles, the filter-list converter,
                       history and its fuzzy search.
                       Nothing Mac-specific, so another platform's shell
                       (e.g. WebKitGTK on Linux) could reuse it.
Sources/Twinkle/       The macOS app (AppKit + WKWebView).
  BrowserWindowController  window, address row, sidebar, find bar, session
  Tab                      one web view: navigation, pop-ups, downloads, dialogs, permissions
  Blocker                  filter lists → compiled WKContentRuleLists
  AppState                 settings/containers files, one data store per container
  Downloads                WKDownload to the downloads folder
  Favicons                 site icons, fetched without cookies
  Scripting                AppleScript commands; AgentHelpers has what agents get
  Recorder                 records what scripts do, for Tools › Agent Recordings
  JSONViewer               pretty-prints JSON responses
  AddressSuggestions       the address bar's dropdown
  Debug                    inspection hook used by debug.sh
  Exceptions               "Error in Twinkle": exceptions AppKit caught
scripts/make-icon.swift    draws the app icon (build.sh runs it)
alfred/                    the Alfred workflow (scripts/make-alfred-workflow.sh packs it)
```

The content-blocker JSON that `FilterConverter` produces is WebKit's format, which WebKitGTK also reads, and the data files are plain JSON. Porting means writing a new shell, not translating data.

### When something goes wrong

If Twinkle's own code throws an exception that macOS catches, it keeps running and the bottom of the tab list says **Error in Twinkle**. Click it for the error, stack trace and build commit; Copy puts it all on the clipboard, to paste into a coding agent or an issue. Nothing is sent anywhere. A crash isn't covered: macOS writes its own report for those, in Console › Crash Reports.

### Looking inside a running Twinkle

`TWINKLE_PROFILE=<folder> ./debug.sh` asks the Twinkle running with `--profile <folder>` to write `state.json` (tabs, titles, URLs, loading state), `text.json` (each loaded tab's text), `window.png` and `page.png` to `<folder>/debug/`, then prints the state. Only a `--profile` Twinkle listens: anything on the Mac could send these, so your own Twinkle ignores them. `./debug.sh open <url> [container]` opens a tab (`temporary` for a new temporary container) and `./debug.sh select <index>` brings one to the front. This works without Screen Recording permission. The page snapshot needs the window to be visible on screen.

## Licence

MIT. See [LICENSE](LICENSE).
