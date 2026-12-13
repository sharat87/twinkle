import Foundation

/// What an agent did in one tab, through AppleScript, for you to look over
/// later: like a Playwright trace. A folder in `recordings/`, with
/// recording.json (this), steps.jsonl (a RecordedStep a line) and the
/// screenshots.
public struct Recording: Codable, Equatable, Sendable {
    /// The folder's name.
    public var id: String
    public var started: Date
    /// The container's name.
    public var container: String

    public init(id: String, started: Date, container: String) {
        self.id = id
        self.started = started
        self.container = container
    }

    static let infoFile = "recording.json"
    static let stepsFile = "steps.jsonl"

    /// A name for a new recording's folder, sorting by time.
    public static func newID(_ date: Date, random: UUID = UUID()) -> String {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "yyyyMMdd-HHmmss"
        return format.string(from: date) + "-" + random.uuidString.prefix(8).lowercased()
    }
}

/// One thing the agent did, or the page it got.
public struct RecordedStep: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case open, script, read, dialog, note, page, screenshot, wait, close
    }

    /// Part of a script: a `twinkle` helper's click, typing and so on.
    public struct Act: Codable, Equatable, Sendable {
        /// `Clicked [12] button "Add to cart"`
        public var text: String
        /// Where its element was on the screenshot before it, as fractions
        /// of the page's width and height: x, y, width, height.
        public var box: [Double]?

        public init(text: String, box: [Double]? = nil) {
            self.text = text
            self.box = box
        }
    }

    /// Its place, from 1. A step can be written more than once, as it goes
    /// on: the last one counts.
    public var number: Int
    public var kind: Kind
    public var at: Date
    public var title: String
    public var acts: [Act] = []
    public var script: String?
    public var result: String?
    public var error: String?
    /// The page's address once it was done.
    public var url: String?
    /// The HTTP status, for a page that loaded.
    public var status: Int?
    /// Screenshots' file names.
    public var before: String?
    public var after: String?

    public init(number: Int, kind: Kind, at: Date, title: String) {
        self.number = number
        self.kind = kind
        self.at = at
        self.title = title
    }

    /// What it did, in a line: its acts when it had some.
    public var summary: String {
        guard !acts.isEmpty else { return title }
        let shown = acts.prefix(3).enumerated().map { i, act in
            i == 0 ? act.text : act.text.prefix(1).lowercased() + act.text.dropFirst()
        }.joined(separator: ", then ")
        return acts.count > 3 ? "\(shown), and \(acts.count - 3) more" : shown
    }

    /// Text cut to what's worth keeping, so a script that returns a whole
    /// page's HTML doesn't fill the disk.
    public static func cut(_ text: String, to limit: Int = 100_000) -> String {
        text.count > limit ? "\(text.prefix(limit))…\n(cut, of \(text.count) characters)" : text
    }
}

/// The `recordings/` folder.
public struct RecordingStore: Sendable {
    public let directory: URL
    /// How long recordings are kept, and how much of them.
    public static let days = 14
    public static let maxBytes = 2_000_000_000

    public init(directory: URL) { self.directory = directory }

    public func folder(_ id: String) -> URL { directory.appendingPathComponent(id, isDirectory: true) }

    public func create(_ recording: Recording) throws {
        try FileManager.default.createDirectory(at: folder(recording.id), withIntermediateDirectories: true)
        try JSONEncoder().encode(recording).write(to: folder(recording.id).appendingPathComponent(Recording.infoFile), options: .atomic)
    }

    public func append(_ step: RecordedStep, to id: String) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        var line = try encoder.encode(step)
        line.append(0x0A)
        let file = folder(id).appendingPathComponent(Recording.stepsFile)
        if !FileManager.default.fileExists(atPath: file.path) { try Data().write(to: file) }
        let handle = try FileHandle(forWritingTo: file)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: line)
    }

    /// A recording and its steps, in order; nil when there's no such one.
    public func load(_ id: String) -> (Recording, [RecordedStep])? {
        guard Self.isID(id), let info = try? Data(contentsOf: folder(id).appendingPathComponent(Recording.infoFile)),
              let recording = try? JSONDecoder().decode(Recording.self, from: info) else { return nil }
        let lines = (try? Data(contentsOf: folder(id).appendingPathComponent(Recording.stepsFile))) ?? Data()
        return (recording, Self.steps(lines))
    }

    /// Steps from steps.jsonl: the last line for each counts, and a line cut
    /// short by a crash is left out.
    static func steps(_ data: Data) -> [RecordedStep] {
        var steps: [Int: RecordedStep] = [:]
        for line in data.split(separator: 0x0A) {
            if let step = try? JSONDecoder().decode(RecordedStep.self, from: Data(line)) { steps[step.number] = step }
        }
        return steps.values.sorted { $0.number < $1.number }
    }

    /// Newest first.
    public func ids() -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []).filter(Self.isID).sorted(by: >)
    }

    /// Deletes recordings with nothing new for `days`, then the oldest while
    /// they take more than `maxBytes`. Never those in `keeping`.
    public func prune(now: Date, keeping: Set<String>, maxBytes: Int = RecordingStore.maxBytes) {
        let files = FileManager.default
        var total = 0
        for id in ids() {
            let contents = (try? files.contentsOfDirectory(at: folder(id), includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey])) ?? []
            let values = contents.compactMap { try? $0.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]) }
            total += values.reduce(0) { $0 + ($1.fileSize ?? 0) }
            let last = values.compactMap(\.contentModificationDate).max() ?? .distantPast
            if !keeping.contains(id), total > maxBytes || now.timeIntervalSince(last) > Double(Self.days) * 86_400 {
                try? files.removeItem(at: folder(id))
            }
        }
    }

    static func isID(_ text: String) -> Bool {
        text.wholeMatch(of: /\d{8}-\d{6}-[0-9a-f]{8}/) != nil
    }

    /// A screenshot's file, if `name` can be one.
    public func image(_ name: String, in id: String) -> URL? {
        guard Self.isID(id), name.wholeMatch(of: /[0-9]+\.jpg/) != nil else { return nil }
        return folder(id).appendingPathComponent(name)
    }
}

/// Keeps passwords out of recordings, where they can be told apart: what was
/// typed into a password field is blanked wherever else it turns up.
public struct Secrets: Sendable {
    private var values: Set<String> = []

    public init() {}

    public mutating func add(_ value: String) {
        if !value.isEmpty { values.insert(value) }
    }

    public func mask(_ text: String) -> String {
        var text = text
        // Longest first, so that one inside another doesn't leave its rest.
        for value in values.sorted(by: { $0.count > $1.count }) {
            for form in Self.forms(value) {
                let quote = value.count > 2 ? "" : String(form.prefix(1))
                text = text.replacingOccurrences(of: form, with: quote + "•••" + quote)
            }
        }
        return text
    }

    /// The value as it is, and as a script or JSON writes it. A very short
    /// one only in quotes: "1" alone is in everything.
    private static func forms(_ value: String) -> [String] {
        let slashed = value.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\n", with: "\\n")
        let written = [value, slashed, slashed.replacingOccurrences(of: "\"", with: "\\\""),
                       slashed.replacingOccurrences(of: "'", with: "\\'"), slashed.replacingOccurrences(of: "`", with: "\\`")]
        let forms = value.count > 2 ? written : written.flatMap { form in ["\"", "'", "`"].map { $0 + form + $0 } }
        return Array(Set(forms)).sorted { $0.count > $1.count }
    }
}
