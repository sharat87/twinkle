import AppKit
import TwinkleCore
import WebKit

/// AppleScript (Resources/Twinkle.sdef). Any tab's address and title can be
/// read, which is what launchers like Alfred ask for. Opening, changing,
/// closing and running JavaScript need a tab in a container that allows it
/// (`appleScriptEnabled`, or a temporary container a script made), so a
/// script never touches pages or cookies in your other containers. macOS
/// also asks you once per app before it may script Twinkle at all.
@MainActor
enum Scripting {
    static var browser: BrowserWindowController? {
        NSApp.orderedWindows.lazy.compactMap { $0.windowController as? BrowserWindowController }.first
    }

    static func isOpen(_ tab: Tab) -> Bool {
        NSApp.windows.contains { ($0.windowController as? BrowserWindowController)?.tabs.contains { $0 === tab } == true }
    }

    /// Whether scripts may drive `tab`; if not, the current command fails
    /// with an error saying why.
    static func check(_ tab: Tab) -> Bool {
        if AppState.shared.allowsAppleScript(tab.containerID) { return true }
        let name = AppState.shared.container(tab.containerID)?.name
        fail("The tab is in \(name.map { "the \($0) container" } ?? "no container"), which doesn't allow AppleScript. "
            + "Set \"appleScriptEnabled\": true on a container in settings.json, or open the page with new tab.")
        return false
    }

    static func fail(_ message: String, number: Int = errAEPrivilegeError) {
        guard let command = NSScriptCommand.current() else { return }
        command.scriptErrorNumber = number
        command.scriptErrorString = message
    }

    static func url(_ text: String) -> URL? {
        guard let url = URL(string: text.trimmingCharacters(in: .whitespaces)), url.scheme != nil else {
            fail("Not an address: \(text). Give the whole address, like https://example.com.", number: errAEParamMissed)
            return nil
        }
        return url
    }

    /// What `do JavaScript` returns: text, numbers and booleans as they are,
    /// anything else as JSON text.
    /// A result of type "any" has to be a descriptor: Foundation can't
    /// convert a plain string or number to it, and the failure takes the
    /// app down.
    nonisolated static func result(_ value: Any?) -> NSAppleEventDescriptor? {
        switch value {
        case nil, is NSNull: return nil
        case let text as String: return NSAppleEventDescriptor(string: text)
        case let number as NSNumber:
            if CFGetTypeID(number) == CFBooleanGetTypeID() {
                return NSAppleEventDescriptor(boolean: number.boolValue)
            }
            let double = number.doubleValue
            if double == double.rounded(), abs(double) <= Double(Int32.max) {
                return NSAppleEventDescriptor(int32: Int32(double))
            }
            return NSAppleEventDescriptor(double: double)
        case let other?:
            if JSONSerialization.isValidJSONObject(other),
               let data = try? JSONSerialization.data(withJSONObject: other, options: [.sortedKeys, .withoutEscapingSlashes]) {
                return NSAppleEventDescriptor(string: String(decoding: data, as: UTF8.self))
            }
            return NSAppleEventDescriptor(string: String(describing: other))
        }
    }
}

extension NSWindow {
    private var browser: BrowserWindowController? { windowController as? BrowserWindowController }

    @objc var scriptTabs: [Tab] { browser?.tabs ?? [] }
    @objc var scriptActiveTab: Tab? { browser?.current }

    @objc func valueInScriptTabsWithUniqueID(_ id: String) -> Tab? {
        scriptTabs.first { $0.id.uuidString == id }
    }
}

extension Tab {
    @objc var scriptID: String { id.uuidString }
    @objc var scriptTitle: String { title }
    @objc var scriptLoading: Bool { isLoading }
    @objc var scriptContainer: String { AppState.shared.container(containerID)?.name ?? "" }

    @objc var scriptURL: String {
        get { url?.absoluteString ?? "" }
        set {
            guard Scripting.check(self), let url = Scripting.url(newValue) else { return }
            markActive()
            load(url)
        }
    }

    /// The addresses of the page's frames (not the page itself), for
    /// `do JavaScript … in frame`. Only in containers that allow AppleScript.
    @objc var scriptFrameURLs: [String] { scriptFrames.map(\.url) }

    /// The message of the page's alert, confirm or prompt waiting for an
    /// answer, or empty.
    @objc var scriptDialogMessage: String { scriptDialog?.fromScript ?? "" }

    override var objectSpecifier: NSScriptObjectSpecifier? {
        guard let window = host?.window, let windowSpecifier = window.objectSpecifier,
              let description = window.classDescription as? NSScriptClassDescription else { return nil }
        return NSUniqueIDSpecifier(containerClassDescription: description, containerSpecifier: windowSpecifier,
                                   key: "scriptTabs", uniqueID: scriptID)
    }

    @objc func handleCloseScriptCommand(_ command: NSCloseCommand) -> Any? {
        if Scripting.check(self) { host?.tabWantsClose(self) }
        return nil
    }

    @objc func handleWaitScriptCommand(_ command: NSScriptCommand) -> Any? {
        WaitCommand.run(command, on: self)
        return nil
    }

    @objc func handleScreenshotScriptCommand(_ command: NSScriptCommand) -> Any? {
        ScreenshotCommand.run(command, on: self)
        return nil
    }
}

/// `search "query" [limit 30]`: bookmarks and history, ranked as in the
/// address bar (bookmarks a step ahead of plain history), each page once.
/// What the Alfred workflow (alfred/) lists, since other apps can't read
/// Twinkle's files themselves.
@objc(TwinkleSearchCommand)
final class SearchCommand: NSScriptCommand {
    override func performDefaultImplementation() -> Any? {
        let query = (directParameter as? String ?? "").trimmingCharacters(in: .whitespaces)
        let limit = max(1, evaluatedArguments?["limit"] as? Int ?? 30)
        guard !query.isEmpty else { return [] as [Any] }
        nonisolated(unsafe) var result: [[String: Any]] = []
        MainActor.assumeIsolated {
            let state = AppState.shared
            let now = Date()
            let ranked = (state.bookmarkIndex.search(query, limit: limit, now: now).map { ($0.entry, $0.score + 25, true) }
                + state.suggestionIndex.search(query, limit: limit, now: now).map { ($0.entry, $0.score, false) })
                .sorted { $0.1 > $1.1 }
            var shown = Set<String>()
            for (entry, _, bookmarked) in ranked where result.count < limit {
                guard shown.insert(HistoryIndex.bare(entry.url)).inserted else { continue }
                result.append(["title": entry.title, "URL": entry.url, "bookmarked": bookmarked])
            }
        }
        return result
    }
}

/// `new tab "https://…" [in container "Agent"]`: opens a tab in the
/// background and loads it. Without a container, in a new temporary one.
@objc(TwinkleNewTabCommand)
final class NewTabCommand: NSScriptCommand {
    override func performDefaultImplementation() -> Any? {
        let text = directParameter as? String ?? ""
        let name = evaluatedArguments?["container"] as? String
        nonisolated(unsafe) var result: Any?
        MainActor.assumeIsolated {
            guard let url = Scripting.url(text), let browser = Scripting.browser else { return }
            let state = AppState.shared
            let container: Container
            if let name {
                let wanted = name.lowercased()
                let allowed = state.containers.filter(\.appleScriptEnabled)
                    + state.temporaries.filter { state.scriptTemporaries.contains($0.id) }
                guard let match = allowed.first(where: { $0.name.lowercased() == wanted }) else {
                    Scripting.fail("No container named \(name) allows AppleScript. "
                        + "Set \"appleScriptEnabled\": true on it in settings.json, or leave out the container for a temporary one.")
                    return
                }
                container = match
            } else {
                container = state.newScriptTemporaryContainer()
            }
            let tab = browser.openTab(url: url, container: container.id, select: false, exempt: true)
            _ = tab.viewForDisplay()
            result = tab
        }
        return result
    }
}

/// A `do JavaScript` waiting for the page's answer: resumed once, by the
/// answer or by the tab when the page goes away first (Tab.failScriptCalls).
@MainActor
final class ScriptCall {
    private var command: NSScriptCommand?

    init(_ command: NSScriptCommand) { self.command = command }

    func finish(_ result: NSAppleEventDescriptor?) {
        guard let command else { return }
        self.command = nil
        command.resumeExecution(withResult: result)
    }

    func fail(_ message: String) {
        guard let command else { return }
        self.command = nil
        command.scriptErrorNumber = errAEEventFailed
        command.scriptErrorString = message
        command.resumeExecution(withResult: nil)
    }
}

/// Each frame of a page in a container that allows AppleScript tells
/// Twinkle it's there (and when it goes), so `do JavaScript … in frame` can
/// reach frames from other sites, which the page's own script can't. The
/// script runs in a world of its own, out of the page's sight.
@MainActor
enum ScriptFrames {
    static let world = WKContentWorld.world(name: "Twinkle AppleScript")

    private final class Handler: NSObject, WKScriptMessageHandler {
        weak var tab: Tab?
        weak var webView: WKWebView?

        init(tab: Tab, webView: WKWebView) {
            self.tab = tab
            self.webView = webView
        }

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            MainActor.assumeIsolated {
                guard let tab, let webView, message.webView === webView, !message.frameInfo.isMainFrame,
                      let body = message.body as? [String: Any], let id = body["id"] as? String else { return }
                tab.scriptFrames.removeAll { $0.id == id }
                if body["gone"] as? Bool != true {
                    tab.scriptFrames.append((id, message.frameInfo, body["url"] as? String ?? "", Date()))
                }
            }
        }
    }

    static func install(_ controller: WKUserContentController, tab: Tab, webView: WKWebView) {
        let name = "twinkleFrames_\(UUID().uuidString.replacingOccurrences(of: "-", with: ""))"
        controller.add(Handler(tab: tab, webView: webView), contentWorld: world, name: name)
        controller.addUserScript(WKUserScript(source: """
            (() => {
              if (window === window.top) return;
              const id = Math.random().toString(36).slice(2) + Date.now().toString(36);
              const post = gone => { try { webkit.messageHandlers["\(name)"].postMessage({ id, url: location.href, gone }); } catch (e) {} };
              post(false);
              addEventListener('pagehide', () => post(true));
              addEventListener('pageshow', e => { if (e.persisted) post(false); });
            })();
            """, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: world))
    }
}

/// `do JavaScript "…" in tab [in frame "text"]`: runs the script as the
/// body of an async function in the page (or the frame whose address has
/// that text in it), so `return` gives the result and `await` works.
/// Pages' Content Security Policies don't apply, as with Safari's.
@objc(TwinkleDoJavaScriptCommand)
final class DoJavaScriptCommand: NSScriptCommand {
    override func performDefaultImplementation() -> Any? {
        let code = directParameter as? String ?? ""
        let frameText = evaluatedArguments?["frame"] as? String
        nonisolated(unsafe) let command = self
        MainActor.assumeIsolated {
            guard let tab = evaluatedArguments?["tab"] as? Tab else {
                Scripting.fail("Say which tab: do JavaScript \"…\" in active tab of front window.", number: errAEParamMissed)
                return
            }
            guard Scripting.check(tab) else { return }
            if let message = tab.scriptDialog?.fromScript {
                Scripting.fail("The page is showing a dialog (\(message)), and runs nothing until it's answered: answer dialog true in the tab.",
                               number: errAEEventFailed)
                return
            }
            let wasUnloaded = tab.isUnloaded
            guard let webView = tab.viewForDisplay() else {
                Scripting.fail("The tab has no page.", number: errAEEventFailed)
                return
            }
            if wasUnloaded {
                Scripting.fail("The tab had been unloaded, idle, and is loading again: wait for it, then run the script.",
                               number: errAEEventFailed)
                return
            }
            var frame: WKFrameInfo?
            if let frameText, !frameText.isEmpty {
                guard let match = tab.scriptFrames.last(where: { $0.url.localizedCaseInsensitiveContains(frameText) }) else {
                    let urls = tab.scriptFrames.map(\.url)
                    Scripting.fail("No frame's address has \(frameText) in it. "
                        + (urls.isEmpty ? "The page has no frames (or they loaded before AppleScript was allowed: reload it)."
                                        : "Its frames: \(urls.joined(separator: ", "))."), number: errAEEventFailed)
                    return
                }
                frame = match.frame
            }
            let call = ScriptCall(command)
            tab.scriptCalls.append(call)
            command.suspendExecution()
            webView.callAsyncJavaScript(code, arguments: [:], in: frame, in: .page) { [weak tab] outcome in
                tab?.scriptCalls.removeAll { $0 === call }
                switch outcome {
                case .success(let value):
                    call.finish(Scripting.result(value))
                case .failure(let error):
                    let info = (error as NSError).userInfo
                    let message = info["WKJavaScriptExceptionMessage"] as? String ?? error.localizedDescription
                    call.fail("JavaScript error: \(message)")
                }
            }
        }
        return nil
    }
}

/// `wait for tab [timeout 30]`: until the page has stopped loading and no
/// navigation has started for half a second, so a load a click started
/// just now counts. True then (or when the page shows a dialog), false
/// at the timeout.
/// Cocoa sends it to the tab (handleWaitScriptCommand:), which is the
/// direct parameter.
@objc(TwinkleWaitCommand)
final class WaitCommand: NSScriptCommand {
    static func run(_ command: NSScriptCommand, on tab: Tab) {
        let timeout = (command.evaluatedArguments?["timeout"] as? NSNumber)?.doubleValue ?? 30
        nonisolated(unsafe) let command = command
        MainActor.assumeIsolated {
            tab.markActive()
            let start = Date()
            command.suspendExecution()
            Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak tab] timer in
                MainActor.assumeIsolated {
                    let now = Date()
                    let result: Bool?
                    if let tab, Scripting.isOpen(tab) {
                        if tab.scriptDialog != nil {
                            result = true
                        } else if !tab.isLoading, now.timeIntervalSince(start) >= 0.5,
                                  now.timeIntervalSince(tab.lastNavigationEvent) >= 0.5 {
                            result = true
                        } else {
                            result = now.timeIntervalSince(start) >= timeout ? false : nil
                        }
                    } else {
                        command.scriptErrorNumber = errAEEventFailed
                        command.scriptErrorString = "The tab closed."
                        result = false
                    }
                    guard let result else { return }
                    timer.invalidate()
                    command.resumeExecution(withResult: NSNumber(value: result))
                }
            }
        }
    }
}

/// `answer dialog true|false|"text" in tab`: OK, Cancel, or OK with that
/// text, for the page's alert, confirm or prompt.
@objc(TwinkleAnswerDialogCommand)
final class AnswerDialogCommand: NSScriptCommand {
    override func performDefaultImplementation() -> Any? {
        let value = directParameter
        MainActor.assumeIsolated {
            guard let tab = evaluatedArguments?["tab"] as? Tab else {
                Scripting.fail("Say which tab: answer dialog true in active tab of front window.", number: errAEParamMissed)
                return
            }
            guard Scripting.check(tab) else { return }
            guard let dialog = tab.scriptDialog else {
                Scripting.fail("The page isn't showing a dialog.", number: errAEEventFailed)
                return
            }
            tab.markActive()
            // A direct parameter of type "any" comes as the descriptor itself.
            switch value {
            case let text as String: dialog.answer(true, text: text)
            case let ok as NSNumber: dialog.answer(ok.boolValue, text: nil)
            case let d as NSAppleEventDescriptor:
                switch d.descriptorType {
                case typeTrue, typeFalse, typeBoolean: dialog.answer(d.booleanValue, text: nil)
                default: dialog.answer(true, text: d.stringValue)
                }
            default: dialog.answer(true, text: nil)
            }
        }
        return nil
    }
}

/// `screenshot tab`: what's on screen of the page, as base64 PNG text.
/// Sent to the tab, like `wait for`.
@objc(TwinkleScreenshotCommand)
final class ScreenshotCommand: NSScriptCommand {
    static func run(_ command: NSScriptCommand, on tab: Tab) {
        nonisolated(unsafe) let command = command
        MainActor.assumeIsolated {
            guard Scripting.check(tab) else { return }
            guard let webView = tab.viewForDisplay() else {
                Scripting.fail("The tab has no page.", number: errAEEventFailed)
                return
            }
            command.suspendExecution()
            Screenshot.take(webView) { png, problem in
                if let png {
                    command.resumeExecution(withResult: png.base64EncodedString())
                } else {
                    command.scriptErrorNumber = errAEEventFailed
                    command.scriptErrorString = "No screenshot: \(problem ?? "WebKit gave no image")."
                    command.resumeExecution(withResult: nil)
                }
            }
        }
    }
}

/// WebKit paints a page for a snapshot even in a tab that isn't on
/// screen, or with Twinkle hidden.
@MainActor
enum Screenshot {
    static func take(_ webView: WKWebView, done: @escaping (Data?, String?) -> Void) {
        webView.takeSnapshot(with: nil) { image, error in
            guard let image, let tiff = image.tiffRepresentation,
                  let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else {
                return done(nil, error?.localizedDescription)
            }
            done(png, nil)
        }
    }
}
