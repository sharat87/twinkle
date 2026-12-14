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
    /// with an error saying why. Reads settings.json again first, so an
    /// `appleScriptEnabled` just edited counts without switching to Twinkle.
    static func check(_ tab: Tab) -> Bool {
        AppState.shared.reload()
        if AppState.shared.allowsAppleScript(tab.containerID) { return true }
        let name = AppState.shared.container(tab.containerID)?.name
        fail("The tab is in \(name.map { "the \($0) container" } ?? "a deleted container"), which doesn't allow AppleScript. "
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

/// Every window's tabs, so a script can find a tab by its id alone
/// (`tab id "…"`), whichever window it's in.
extension NSApplication {
    @objc var scriptAllTabs: [Tab] {
        windows.flatMap { ($0.windowController as? BrowserWindowController)?.tabs ?? [] }
    }

    @objc func valueInScriptAllTabsWithUniqueID(_ id: String) -> Tab? {
        scriptAllTabs.first { $0.id.uuidString == id }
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
            let step = Recorder.shared.begin(.open, "Opened \(url.absoluteString)", in: self)
            load(url)
            Recorder.shared.end(step, showing: true)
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
        guard Scripting.check(self) else { return nil }
        Recorder.shared.end(Recorder.shared.begin(.close, "Closed the tab", in: self))
        // Once the recording has seen how the last step came out, which is
        // often right away. The command waits only if not: resumed before
        // this returns, it'd be sent here again, until the stack runs out.
        nonisolated(unsafe) let command = command
        var closed = false, suspended = false
        Recorder.shared.beforeClosing(self) {
            self.host?.tabWantsClose(self)
            closed = true
            if suspended { command.resumeExecution(withResult: nil) }
        }
        if !closed {
            suspended = true
            command.suspendExecution()
        }
        return nil
    }

    @objc func handleWaitScriptCommand(_ command: NSScriptCommand) -> Any? {
        WaitCommand.run(command, on: self)
        return nil
    }

    @objc func handleSnapshotScriptCommand(_ command: NSScriptCommand) -> Any? {
        SnapshotCommand.run(command, on: self)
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
                state.reload()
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
            let step = Recorder.shared.begin(.open, "Opened \(url.absoluteString)", in: tab)
            _ = tab.viewForDisplay()
            Recorder.shared.end(step, showing: true)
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
    /// For the recording: it's over, with this error if any.
    var onEnd: ((String?) -> Void)?
    var isOver: Bool { command == nil }

    init(_ command: NSScriptCommand) { self.command = command }

    func finish(_ result: Any?) {
        guard let command else { return }
        self.command = nil
        onEnd?(nil)
        command.resumeExecution(withResult: result)
    }

    /// `expected`: not a failure to the recording, only to the caller.
    func fail(_ message: String, expected: Bool = false) {
        guard let command else { return }
        self.command = nil
        onEnd?(expected ? nil : message)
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

extension Scripting {
    /// Runs `code` as the body of an async function in the tab's page (or
    /// the frame whose address has `frameText` in it) for `command`, which
    /// waits meanwhile. In Twinkle's own script world, after the `twinkle`
    /// helpers, unless `pageWorld`. `then` gets the result, and finishes
    /// the call; errors fail the command. Recorded as `kind`, with the page
    /// as it was just before and how it came out.
    static func evaluate(_ code: String, in tab: Tab, frame frameText: String?, pageWorld: Bool = false,
                         recordedAs kind: RecordedStep.Kind = .script, title: String = "Ran a script",
                         command: NSScriptCommand, then: @escaping (Any?, ScriptCall, Recorder.Entry) -> Void) {
        guard check(tab) else { return }
        let step = Recorder.shared.begin(kind, title, in: tab, script: kind == .script ? code : nil)
        func fail(_ message: String, number: Int) {
            Scripting.fail(message, number: number)
            Recorder.shared.end(step, error: message)
        }
        if let message = tab.scriptDialog?.fromScript {
            fail("The page is showing a dialog (\(message)), and runs nothing until it's answered: answer dialog true in the tab.",
                 number: errAEEventFailed)
            return
        }
        let wasUnloaded = tab.isUnloaded
        guard let webView = tab.viewForDisplay() else {
            fail("The tab has no page.", number: errAEEventFailed)
            return
        }
        if wasUnloaded {
            fail("The tab had been unloaded, idle, and is loading again: wait for it, then run the script.", number: errAEEventFailed)
            return
        }
        var frame: WKFrameInfo?
        if let frameText, !frameText.isEmpty {
            guard let match = tab.scriptFrames.last(where: { $0.url.localizedCaseInsensitiveContains(frameText) }) else {
                let urls = tab.scriptFrames.map(\.url)
                fail("No frame's address has \(frameText) in it. "
                    + (urls.isEmpty ? "The page has no frames (or they loaded before AppleScript was allowed: reload it)."
                                    : "Its frames: \(urls.joined(separator: ", "))."), number: errAEEventFailed)
                return
            }
            frame = match.frame
        }
        let call = ScriptCall(command)
        call.onEnd = { Recorder.shared.end(step, error: $0, showing: kind == .script) }
        tab.scriptCalls.append(call)
        command.suspendExecution()
        let body = pageWorld ? code : AgentHelpers.prelude + code
        let run = { [weak tab] in
            // The tab may have closed, or gone to another page, meanwhile.
            guard !call.isOver else { return }
            ActsHandler.install(in: webView)
            webView.callAsyncJavaScript(body, arguments: [:], in: frame, in: pageWorld ? .page : ScriptFrames.world) { outcome in
                tab?.scriptCalls.removeAll { $0 === call }
                switch outcome {
                case .success(let value):
                    if kind != .screenshot { step.step.result = describe(value) }
                    then(value, call, step)
                case .failure(let error):
                    let info = (error as NSError).userInfo
                    let message = info["WKJavaScriptExceptionMessage"] as? String ?? error.localizedDescription
                    call.fail("JavaScript error: \(message)")
                }
            }
        }
        if kind == .script { Recorder.shared.before(step, in: tab, then: run) } else { run() }
    }

    /// A script's result as text, for the recording.
    private static func describe(_ value: Any?) -> String? {
        guard let value, !(value is NSNull) else { return nil }
        if let text = value as? String { return text }
        if let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() { return number.boolValue ? "true" : "false" }
        if JSONSerialization.isValidJSONObject(value),
           let data = try? JSONSerialization.data(withJSONObject: value, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]) {
            return String(decoding: data, as: UTF8.self)
        }
        return String(describing: value)
    }
}

/// `do JavaScript "…" in tab [in frame "text"] [with page world]`: runs the
/// script as the body of an async function, so `return` gives the result
/// and `await` works. In Twinkle's own script world, with the `twinkle`
/// helpers (AgentHelpers), unless `page world`. Pages' Content Security
/// Policies don't apply, as with Safari's.
@objc(TwinkleDoJavaScriptCommand)
final class DoJavaScriptCommand: NSScriptCommand {
    override func performDefaultImplementation() -> Any? {
        let code = directParameter as? String ?? ""
        let frameText = evaluatedArguments?["frame"] as? String
        let pageWorld = (evaluatedArguments?["pageWorld"] as? NSNumber)?.boolValue ?? false
        nonisolated(unsafe) let command = self
        MainActor.assumeIsolated {
            guard let tab = evaluatedArguments?["tab"] as? Tab else {
                Scripting.fail("Say which tab: do JavaScript \"…\" in active tab of front window.", number: errAEParamMissed)
                return
            }
            Scripting.evaluate(code, in: tab, frame: frameText, pageWorld: pageWorld, command: command) { value, call, _ in
                call.finish(Scripting.result(value))
            }
        }
        return nil
    }
}

/// `snapshot tab [in frame "text"] [with all]`: the page as text, numbering
/// what can be acted on (AgentHelpers). Sent to the tab, like `wait for`.
@objc(TwinkleSnapshotCommand)
final class SnapshotCommand: NSScriptCommand {
    static func run(_ command: NSScriptCommand, on tab: Tab) {
        let frameText = command.evaluatedArguments?["frame"] as? String
        let all = (command.evaluatedArguments?["all"] as? NSNumber)?.boolValue ?? false
        nonisolated(unsafe) let command = command
        MainActor.assumeIsolated {
            Scripting.evaluate("return twinkle.snapshot({ all: \(all) })", in: tab, frame: frameText, recordedAs: .read,
                               title: all ? "Read the whole page" : "Read the page", command: command) { value, call, _ in
                call.finish(value as? String ?? "")
            }
        }
    }
}

/// `note "Comparing the two cheapest" in tab`: the agent's own words, for
/// whoever looks through the recording (Recorder).
@objc(TwinkleNoteCommand)
final class NoteCommand: NSScriptCommand {
    override func performDefaultImplementation() -> Any? {
        let text = (directParameter as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        MainActor.assumeIsolated {
            guard let tab = evaluatedArguments?["tab"] as? Tab, !text.isEmpty else {
                Scripting.fail("Say what, and in which tab: note \"…\" in tab id \"…\".", number: errAEParamMissed)
                return
            }
            if Scripting.check(tab) { Recorder.shared.note(text, in: tab) }
        }
        return nil
    }
}

/// `agent guide`: how to drive Twinkle, for an agent exploring its
/// dictionary.
@objc(TwinkleAgentGuideCommand)
final class AgentGuideCommand: NSScriptCommand {
    override func performDefaultImplementation() -> Any? { AgentHelpers.guide }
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
                        } else if !tab.isLoading, !tab.isStarting, now.timeIntervalSince(start) >= 0.5,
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
                    if !result, let tab, Scripting.isOpen(tab), AppState.shared.allowsAppleScript(tab.containerID) {
                        Recorder.shared.end(Recorder.shared.begin(.wait, "Waited for the page", in: tab),
                                            error: "Still loading after \(timeout.formatted()) seconds.")
                    }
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
            var ok = true
            var text: String?
            // A direct parameter of type "any" comes as the descriptor itself.
            switch value {
            case let given as String: text = given
            case let given as NSNumber: ok = given.boolValue
            case let d as NSAppleEventDescriptor:
                switch d.descriptorType {
                case typeTrue, typeFalse, typeBoolean: ok = d.booleanValue
                default: text = d.stringValue
                }
            default: break
            }
            let answer = text.map { "\"\($0)\"" } ?? (ok ? "OK" : "Cancel")
            let step = Recorder.shared.begin(.dialog, "Answered \(answer) to \"\(dialog.fromScript ?? "")\"", in: tab)
            dialog.answer(ok, text: text)
            Recorder.shared.end(step, showing: true)
        }
        return nil
    }
}

/// `screenshot tab`: what's on screen of the page, as base64 PNG text.
/// `screenshot tab [with marks]`. Sent to the tab, like `wait for`. The
/// marks are drawn on the image here, never on the page.
@objc(TwinkleScreenshotCommand)
final class ScreenshotCommand: NSScriptCommand {
    static func run(_ command: NSScriptCommand, on tab: Tab) {
        let marked = (command.evaluatedArguments?["marks"] as? NSNumber)?.boolValue ?? false
        nonisolated(unsafe) let command = command
        MainActor.assumeIsolated {
            let shoot: (ScriptCall, Recorder.Entry, [String: Any]?) -> Void = { call, step, marks in
                guard let webView = tab.webView else { return call.fail("The tab has no page.") }
                Screenshot.take(webView, marks: marks) { png, problem in
                    if let png {
                        Recorder.shared.add(png, to: step)
                        call.finish(png.base64EncodedString())
                    } else {
                        call.fail("No screenshot: \(problem ?? "WebKit gave no image").")
                    }
                }
            }
            if marked {
                Scripting.evaluate("return twinkle.marks()", in: tab, frame: nil, recordedAs: .screenshot,
                                   title: "Took a screenshot, with marks", command: command) { value, call, step in
                    shoot(call, step, value as? [String: Any])
                }
            } else {
                guard Scripting.check(tab) else { return }
                guard tab.viewForDisplay() != nil else {
                    Scripting.fail("The tab has no page.", number: errAEEventFailed)
                    return
                }
                let step = Recorder.shared.begin(.screenshot, "Took a screenshot", in: tab)
                let call = ScriptCall(command)
                call.onEnd = { Recorder.shared.end(step, error: $0) }
                command.suspendExecution()
                shoot(call, step, nil)
            }
        }
    }
}

/// WebKit paints a page for a snapshot even in a tab that isn't on
/// screen, or with Twinkle hidden.
@MainActor
enum Screenshot {
    /// `marks`: from twinkle.marks(), `width` (the page's, in CSS pixels)
    /// and `marks`, [number, x, y, width, height] each.
    static func take(_ webView: WKWebView, marks: [String: Any]? = nil, done: @escaping (Data?, String?) -> Void) {
        webView.takeSnapshot(with: nil) { image, error in
            guard let image, let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
                return done(nil, error?.localizedDescription)
            }
            let rep = NSBitmapImageRep(cgImage: cg)
            if let marks, let width = (marks["width"] as? NSNumber)?.doubleValue, width > 0,
               let list = marks["marks"] as? [[NSNumber]] {
                draw(list.map { $0.map(\.doubleValue) }, on: rep, scale: Double(rep.pixelsWide) / width)
            }
            done(rep.representation(using: .png, properties: [:]), nil)
        }
    }

    /// A box round each element, and its number in a tag at its top left.
    private static func draw(_ marks: [[Double]], on rep: NSBitmapImageRep, scale: Double) {
        guard let context = NSGraphicsContext(bitmapImageRep: rep) else { return }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        let height = Double(rep.pixelsHigh)
        let font = NSFont.boldSystemFont(ofSize: 11 * scale)
        let colors: [NSColor] = [.systemRed, .systemBlue, .systemGreen, .systemOrange, .systemPurple, .systemPink, .systemTeal]
        for mark in marks where mark.count == 5 {
            let color = colors[Int(mark[0]) % colors.count]
            // Bitmap coordinates start at the bottom left.
            let box = NSRect(x: mark[1] * scale, y: height - (mark[2] + mark[4]) * scale, width: mark[3] * scale, height: mark[4] * scale)
            color.setStroke()
            let outline = NSBezierPath(rect: box.insetBy(dx: scale / 2, dy: scale / 2))
            outline.lineWidth = scale
            outline.stroke()
            let text = NSAttributedString(string: "\(Int(mark[0]))", attributes: [.font: font, .foregroundColor: NSColor.white])
            let size = text.size()
            // Just above the box, so it doesn't hide what's in it; inside
            // at the top of the image.
            var tag = NSRect(x: box.minX, y: box.maxY, width: size.width + 4 * scale, height: size.height)
            if tag.maxY > height { tag.origin.y = box.maxY - size.height }
            color.setFill()
            NSBezierPath(roundedRect: tag, xRadius: 2 * scale, yRadius: 2 * scale).fill()
            text.draw(at: NSPoint(x: tag.minX + 2 * scale, y: tag.minY))
        }
        NSGraphicsContext.restoreGraphicsState()
    }
}
