import AppKit
import ImageIO
import TwinkleCore
import UniformTypeIdentifiers
import WebKit

/// Records what AppleScript does in a tab (Recording), each command with
/// the page before and after it, for Tools › Agent Recordings. Always on,
/// and only ever of tabs a script drives, from its first command there.
@MainActor
final class Recorder {
    static let shared = Recorder()

    let store = RecordingStore(directory: AppState.shared.files.url("recordings"))
    /// Everything on disk happens here, in order.
    private let disk = DispatchQueue(label: "dev.twinkle.recordings", qos: .utility)
    private var live: [UUID: Live] = [:]
    /// Steps not written in full yet: their command, or a screenshot, isn't done.
    private var open: [Entry] = []

    /// A tab left alone this long gets a new recording.
    private static let sitting: TimeInterval = 30 * 60
    /// Pages the tab goes to count as the agent's doing this long after its
    /// last command; later ones are yours.
    private static let agentIsHere: TimeInterval = 30

    /// A recording being made, of one tab.
    final class Live {
        let id: String
        weak var tab: Tab?
        var count = 0
        var lastStep = Date()
        var secrets = Secrets()
        let images = Images()

        init(id: String, tab: Tab) {
            self.id = id
            self.tab = tab
        }
    }

    /// Screenshots written so far; only touched on the disk queue.
    final class Images: @unchecked Sendable {
        var count = 0
        var last: (data: Data, name: String)?
    }

    /// A step being made.
    final class Entry {
        let recording: Live
        var step: RecordedStep
        fileprivate(set) var ended: Date?
        /// Still to get a screenshot of how the page came out.
        fileprivate var wantsAfter = false
        /// Screenshots being saved, and the like.
        fileprivate var waiting = 0
        /// The page was asked what's in its password fields.
        fileprivate var checked = false

        init(recording: Live, step: RecordedStep) {
            self.recording = recording
            self.step = step
        }
    }

    // MARK: Steps

    /// A command starts in `tab`. Its line is written right away, without
    /// the script, as what's secret in that is known only once it has run.
    func begin(_ kind: RecordedStep.Kind, _ title: String, in tab: Tab, script: String? = nil) -> Entry {
        let recording = recording(for: tab)
        recording.count += 1
        recording.lastStep = Date()
        let entry = Entry(recording: recording, step: RecordedStep(number: recording.count, kind: kind, at: Date(), title: RecordedStep.cut(title, to: 2000)))
        entry.step.url = tab.url?.absoluteString
        if kind != .note { write(entry.step, of: recording) }
        entry.step.script = script
        open.append(entry)
        return entry
    }

    /// The command is done. `showing`: a screenshot follows, once the page
    /// has settled.
    func end(_ entry: Entry, result: String? = nil, error: String? = nil, showing: Bool = false) {
        guard entry.ended == nil else { return }
        entry.ended = Date()
        entry.recording.lastStep = Date()
        if let result { entry.step.result = result }
        if let error { entry.step.error = error }
        entry.wantsAfter = showing
        if entry.step.script != nil, let tab = entry.recording.tab, tab.scriptDialog == nil, let webView = tab.webView {
            // What a script put in password fields its own way.
            let done = hold(entry)
            withTimeout(2, { finish in
                webView.callAsyncJavaScript(Self.passwords, arguments: [:], in: nil, in: ScriptFrames.world) { finish(try? $0.get()) }
            }) { (value: Any?) in
                (value as? [String])?.forEach { entry.recording.secrets.add($0) }
                entry.checked = true
                done()
            }
        }
        if showing { awaitSettled(entry) }
        finishIfDone(entry)
    }

    private static let passwords = "return [...document.querySelectorAll('input[type=password]')].map(e => e.value).filter(Boolean)"

    /// The agent's own words, a heading among the steps.
    func note(_ text: String, in tab: Tab) {
        end(begin(.note, text, in: tab))
    }

    /// A `twinkle` helper did something, in the script now running.
    fileprivate func act(_ body: [String: Any], in tab: Tab) {
        guard let entry = open.last(where: { $0.recording.tab === tab && $0.step.kind == .script }),
              let text = body["text"] as? String, entry.step.acts.count < 200 else { return }
        if let secret = body["secret"] as? String { entry.recording.secrets.add(secret) }
        // Only on the screenshot from before the script: a second click's
        // place may be on a page that has changed since.
        let box = (body["box"] as? [NSNumber])?.map(\.doubleValue)
        entry.step.acts.append(.init(text: RecordedStep.cut(text, to: 500), box: box?.count == 4 ? box : nil))
    }

    /// The tab got a page (or Twinkle's error page, saying `problem`).
    func committed(_ tab: Tab, status: Int?, problem: String?) {
        guard let recording = live[tab.id], recording.tab === tab else { return }
        if let entry = open.last(where: { $0.recording === recording && $0.step.kind == .open && $0.step.status == nil && $0.step.error == nil }) {
            entry.step.status = status
            entry.step.error = problem
            return
        }
        guard Date().timeIntervalSince(recording.lastStep) < Self.agentIsHere || open.contains(where: { $0.recording === recording }) else { return }
        let last = recording.lastStep
        let entry = begin(.page, "Went to \(tab.url?.absoluteString ?? "a page")", in: tab)
        entry.step.status = status
        end(entry, error: problem)
        // Only the agent's commands keep it going.
        recording.lastStep = last
    }

    private func recording(for tab: Tab) -> Live {
        if let recording = live[tab.id], recording.tab === tab, Date().timeIntervalSince(recording.lastStep) < Self.sitting { return recording }
        live = live.filter { $0.value.tab != nil }
        let now = Date()
        let recording = Live(id: Recording.newID(now), tab: tab)
        live[tab.id] = recording
        let info = Recording(id: recording.id, started: now, container: AppState.shared.container(tab.containerID)?.name ?? "")
        let keeping = Set(live.values.map(\.id)).union(open.map(\.recording.id))
        disk.async { [store] in
            store.prune(now: now, keeping: keeping)
            do { try store.create(info) } catch { NSLog("Twinkle: no recording: %@", "\(error)") }
        }
        return recording
    }

    /// Old recordings go at launch too, for when no agent comes by.
    func prune() {
        disk.async { [store] in store.prune(now: Date(), keeping: []) }
    }

    private func hold(_ entry: Entry) -> () -> Void {
        entry.waiting += 1
        return { [weak self] in
            entry.waiting -= 1
            self?.finishIfDone(entry)
        }
    }

    private func finishIfDone(_ entry: Entry) {
        guard entry.ended != nil, !entry.wantsAfter, entry.waiting == 0, open.contains(where: { $0 === entry }) else { return }
        open.removeAll { $0 === entry }
        write(entry.step, of: entry.recording)
    }

    private func write(_ step: RecordedStep, of recording: Live) {
        let secrets = recording.secrets, id = recording.id
        disk.async { [store] in
            var step = step
            func clean(_ text: String?) -> String? { text.map { RecordedStep.cut(secrets.mask($0)) } }
            step.title = secrets.mask(step.title)
            step.acts = step.acts.map { .init(text: secrets.mask($0.text), box: $0.box) }
            step.script = clean(step.script)
            step.result = clean(step.result)
            step.error = clean(step.error)
            step.url = clean(step.url)
            try? store.append(step, to: id)
        }
    }

    /// Twinkle is quitting: what there is, now, but not a script that might
    /// still have a password in it.
    func flush() {
        for entry in open {
            if entry.step.script != nil, !entry.checked {
                entry.step.script = "(Twinkle quit before this was checked for passwords.)"
                entry.step.result = nil
            }
            write(entry.step, of: entry.recording)
        }
        open = []
        disk.sync {}
    }

    // MARK: Screenshots

    /// The page as a command finds it, which is also how the one before
    /// left it. `then` runs either way, soon.
    func before(_ entry: Entry, in tab: Tab, then: @escaping () -> Void) {
        shoot(tab) { [self] image in
            if let image {
                var uses: [(Entry, WritableKeyPath<RecordedStep, String?>)] = [(entry, \.before)]
                for earlier in open where earlier.wantsAfter && earlier.recording === entry.recording {
                    earlier.wantsAfter = false
                    uses.append((earlier, \.after))
                }
                save({ image }, as: uses)
            }
            then()
        }
    }

    /// The image the agent itself got (PNG).
    func add(_ png: Data, to entry: Entry) {
        save({ NSBitmapImageRep(data: png)?.cgImage }, as: [(entry, \.after)])
    }

    /// The last screenshot of a tab about to close, if a step waits for one.
    /// `then` may run before this returns.
    func beforeClosing(_ tab: Tab, then: @escaping () -> Void) {
        let waiting = open.filter { $0.wantsAfter && $0.recording.tab === tab }
        guard !waiting.isEmpty else { return then() }
        shoot(tab) { [self] image in
            finishShowing(waiting.filter(\.wantsAfter), image)
            then()
        }
    }

    private func finishShowing(_ entries: [Entry], _ image: CGImage?) {
        entries.forEach { $0.wantsAfter = false }
        if let image {
            save({ image }, as: entries.map { ($0, \.after) })
        } else {
            entries.forEach(finishIfDone)
        }
    }

    /// Once the page has loaded and been quiet for a second, or the next
    /// command comes first (see `before`).
    private func awaitSettled(_ entry: Entry) {
        let start = Date(), limit: TimeInterval = entry.step.kind == .open ? 30 : 10
        Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self, entry.wantsAfter else { return timer.invalidate() }
                guard let tab = entry.recording.tab, tab.webView != nil else {
                    timer.invalidate()
                    return self.finishShowing([entry], nil)
                }
                let now = Date()
                let settled = !tab.isLoading && !tab.isStarting && now.timeIntervalSince(start) >= 1
                    && now.timeIntervalSince(tab.lastNavigationEvent) >= 1
                guard settled || now.timeIntervalSince(start) >= limit else { return }
                timer.invalidate()
                if entry.step.kind == .open { entry.step.url = tab.url?.absoluteString }
                self.shoot(tab) { image in
                    // The next command's screenshot may have come first.
                    if entry.wantsAfter { self.finishShowing([entry], image) }
                }
            }
        }
    }

    /// nil when WebKit gives no image in time: a page held up by a dialog,
    /// or busy, mustn't hold up the agent.
    private func shoot(_ tab: Tab, done: @escaping (CGImage?) -> Void) {
        guard let webView = tab.webView, webView.url != nil, tab.scriptDialog == nil else { return done(nil) }
        withTimeout(1.5, { finish in
            webView.takeSnapshot(with: nil) { image, _ in
                finish(image?.cgImage(forProposedRect: nil, context: nil, hints: nil))
            }
        }, then: done)
    }

    private func withTimeout<T>(_ seconds: TimeInterval, _ start: (@escaping (T?) -> Void) -> Void, then: @escaping (T?) -> Void) {
        var waiting = true
        let finish: (T?) -> Void = { value in
            guard waiting else { return }
            waiting = false
            then(value)
        }
        start(finish)
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { finish(nil) }
    }

    /// Saves the image once for all `uses`, or not at all when it's the same
    /// as the last one.
    private func save(_ image: @escaping () -> CGImage?, as uses: [(Entry, WritableKeyPath<RecordedStep, String?>)]) {
        guard let recording = uses.first?.0.recording else { return }
        let done = uses.map { hold($0.0) }
        let images = recording.images, id = recording.id
        disk.async { [store] in
            let name = image().flatMap(Self.jpeg).flatMap { data -> String? in
                if let last = images.last, last.data == data { return last.name }
                images.count += 1
                let name = "\(images.count).jpg"
                guard let file = store.image(name, in: id), (try? data.write(to: file)) != nil else { return nil }
                images.last = (data, name)
                return name
            }
            DispatchQueue.main.async {
                for (entry, key) in uses { entry.step[keyPath: key] = name }
                done.forEach { $0() }
            }
        }
    }

    nonisolated private static func jpeg(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, [
            kCGImageDestinationLossyCompressionQuality: 0.6,
            kCGImageDestinationImageMaxPixelSize: 1800,
        ] as CFDictionary)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }
}

/// Hears from the `twinkle` helpers (AgentHelpers) what they do. Only
/// Twinkle's script world has the handler.
@MainActor
final class ActsHandler: NSObject, WKScriptMessageHandler {
    private static let shared = ActsHandler()
    private static let installed = NSHashTable<WKUserContentController>.weakObjects()

    /// Pop-ups share their opener's controller, so only once for each.
    static func install(in webView: WKWebView) {
        let controller = webView.configuration.userContentController
        guard !installed.contains(controller) else { return }
        installed.add(controller)
        controller.add(shared, contentWorld: ScriptFrames.world, name: "twinkleActs")
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any], let webView = message.webView,
              let tab = NSApp.scriptAllTabs.first(where: { $0.webView === webView }) else { return }
        Recorder.shared.act(body, in: tab)
    }
}

/// Serves the recordings' pages (`twinkle://recordings/`), only to tabs in
/// the Agent Recordings container, which scripts can't drive.
final class RecordingsPage: NSObject, WKURLSchemeHandler {
    private var running: Set<ObjectIdentifier> = []

    func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
        guard let url = task.request.url, let request = RecordingPages.Request(url) else {
            return task.didFailWithError(URLError(.badURL))
        }
        let key = ObjectIdentifier(task)
        running.insert(key)
        let store = MainActor.assumeIsolated { Recorder.shared.store }
        DispatchQueue.global(qos: .userInitiated).async {
            var type = "text/html"
            var data: Data?
            switch request {
            case .list: data = Data(RecordingPages.list(store.ids().compactMap(store.load)).utf8)
            case .recording(let id): data = Data((store.load(id).map { RecordingPages.recording($0.0, $0.1) } ?? RecordingPages.notFound()).utf8)
            case .image(let name, let id):
                type = "image/jpeg"
                data = store.image(name, in: id).flatMap { try? Data(contentsOf: $0) }
            }
            DispatchQueue.main.async { [self] in
                // WebKit throws if a stopped task is answered.
                guard running.remove(key) != nil else { return }
                guard let data else { return task.didFailWithError(URLError(.fileDoesNotExist)) }
                task.didReceive(URLResponse(url: url, mimeType: type, expectedContentLength: data.count, textEncodingName: type == "text/html" ? "utf-8" : nil))
                task.didReceive(data)
                task.didFinish()
            }
        }
    }

    func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {
        running.remove(ObjectIdentifier(task))
    }
}
