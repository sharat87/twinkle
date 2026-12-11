import Foundation

/// `settings.json`. Every key is optional in the file; missing ones take the
/// defaults below, so the file only needs what you want to change.
public struct Settings: Codable, Equatable, Sendable {
    /// Filter lists (EasyList/uBlock syntax, or hosts files) to download.
    public var filterLists: [String]
    /// How often the filter lists are downloaded again.
    public var filterListRefreshDays: Double
    /// Background tabs left alone this long are unloaded to free memory, and
    /// load again (with their history) when clicked. 0 turns it off.
    public var unloadTabsAfterMinutes: Double
    /// How long history is kept. 0 keeps no history at all.
    public var historyDays: Double
    /// The monospace font: what pages asking for `monospace` get, and what
    /// plain text and JSON are shown in. Size in CSS pixels.
    public var monospaceFont: String
    public var monospaceFontSize: Double
    /// Sends Global Privacy Control (`Sec-GPC: 1` and
    /// `navigator.globalPrivacyControl`), asking sites not to sell or share
    /// your data. Needs macOS 27.
    public var globalPrivacyControl: Bool

    public static let defaultFilterLists = [
        "https://easylist.to/easylist/easylist.txt",
        "https://easylist.to/easylist/easyprivacy.txt",
        "https://secure.fanboy.co.nz/fanboy-cookiemonster.txt",
    ]

    public init() {
        filterLists = Settings.defaultFilterLists
        filterListRefreshDays = 4
        unloadTabsAfterMinutes = 30
        historyDays = 180
        monospaceFont = "Monaco"
        monospaceFontSize = 18
        globalPrivacyControl = true
    }

    enum CodingKeys: String, CodingKey {
        case filterLists, filterListRefreshDays,
             unloadTabsAfterMinutes, historyDays, monospaceFont, monospaceFontSize, globalPrivacyControl
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = Settings()
        filterLists = try c.decodeIfPresent([String].self, forKey: .filterLists) ?? d.filterLists
        filterListRefreshDays = try c.decodeIfPresent(Double.self, forKey: .filterListRefreshDays) ?? d.filterListRefreshDays
        unloadTabsAfterMinutes = try c.decodeIfPresent(Double.self, forKey: .unloadTabsAfterMinutes) ?? d.unloadTabsAfterMinutes
        historyDays = try c.decodeIfPresent(Double.self, forKey: .historyDays) ?? d.historyDays
        monospaceFont = try c.decodeIfPresent(String.self, forKey: .monospaceFont) ?? d.monospaceFont
        monospaceFontSize = try c.decodeIfPresent(Double.self, forKey: .monospaceFontSize) ?? d.monospaceFontSize
        globalPrivacyControl = try c.decodeIfPresent(Bool.self, forKey: .globalPrivacyControl) ?? d.globalPrivacyControl
    }
}

/// `settings.json` as a whole: the settings, the containers under
/// `"containers"` and settings per domain under `"domains"`.
///
/// `containers` is keyed by name, and its order is the file's: the first
/// one is where tabs open unless a site or bookmark says otherwise. A file
/// without any containers has an error, like any other, so it's never
/// applied and never costs a container its data.
public struct SettingsFile: Equatable, Sendable {
    public var settings: Settings
    /// Never empty.
    public var containers: [Container]
    public var domains: Domains

    public init(settings: Settings = Settings(), containers: [Container] = ContainerList.starter.containers,
                domains: Domains = Domains()) {
        self.settings = settings
        self.containers = containers
        self.domains = domains
    }

    enum CodingKeys: String, CodingKey { case containers, domains }

    /// Decoding loses the order of an object's keys, so it's taken from the text.
    public static func decode(_ data: Data) throws -> SettingsFile {
        let file = try JSONDecoder().decode(Unordered.self, from: data)
        let order = JSONKeyOrder.keys(ofObject: CodingKeys.containers.stringValue, in: data) ?? []
        let containers = file.containers.map { entry in
            Container(id: entry.value.id, name: entry.key, color: entry.value.color,
                      appleScriptEnabled: entry.value.appleScriptEnabled)
        }.sorted {
            (order.lastIndex(of: $0.name) ?? .max, $0.name) < (order.lastIndex(of: $1.name) ?? .max, $1.name)
        }
        return SettingsFile(settings: file.settings, containers: containers, domains: file.domains)
    }

    /// Pretty-printed with sorted keys, except the containers, which keep
    /// their order. Throws for two containers with one name, or none.
    public func encoded() throws -> Data {
        let path = [CodingKeys.containers]
        guard !containers.isEmpty else {
            throw EncodingError.invalidValue(containers, .init(codingPath: path, debugDescription: Self.noContainers))
        }
        guard Set(containers.map(\.name)).count == containers.count else {
            throw EncodingError.invalidValue(containers, .init(codingPath: path, debugDescription: "Container names must be unique."))
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        // "containers" sorts before every other key, so it goes first.
        var text = "{\n  \"containers\" : {\n"
        for (i, container) in containers.enumerated() {
            let name = String(decoding: try encoder.encode(container.name), as: UTF8.self)
            let value = String(decoding: try encoder.encode(ContainerSettingsValue(container: container)), as: UTF8.self)
            // Encoded strings have no raw newlines, so this only indents.
            text += "    \(name) : " + value.replacingOccurrences(of: "\n", with: "\n    ")
            text += i == containers.count - 1 ? "\n" : ",\n"
        }
        text += "  },\n"
        let rest = String(decoding: try encoder.encode(Rest(settings: settings, domains: domains)), as: UTF8.self)
        text += rest.dropFirst(2)  // its "{\n"
        return Data(text.utf8)
    }

    static let noContainers = "There must be at least one container. Tabs open in the first one, unless a site or bookmark says otherwise."

    private struct Unordered: Decodable {
        var settings: Settings
        var containers: [String: ContainerSettingsValue]
        var domains: Domains

        init(from decoder: Decoder) throws {
            settings = try Settings(from: decoder)
            let c = try decoder.container(keyedBy: CodingKeys.self)
            let found = try c.decodeIfPresent([String: ContainerSettingsValue].self, forKey: .containers) ?? [:]
            guard !found.isEmpty else {
                throw DecodingError.dataCorrupted(.init(codingPath: [CodingKeys.containers], debugDescription: SettingsFile.noContainers))
            }
            containers = found
            domains = try c.decodeIfPresent(Domains.self, forKey: .domains) ?? Domains()
        }
    }

    private struct Rest: Encodable {
        var settings: Settings
        var domains: Domains

        func encode(to encoder: Encoder) throws {
            try settings.encode(to: encoder)
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(domains, forKey: .domains)
        }
    }
}

private struct ContainerSettingsValue: Codable {
    var id: UUID
    var color: String
    var appleScriptEnabled: Bool

    init(container: Container) {
        id = container.id
        color = container.color
        appleScriptEnabled = container.appleScriptEnabled
    }

    enum CodingKeys: String, CodingKey { case id, color, appleScriptEnabled }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        color = try c.decodeIfPresent(String.self, forKey: .color) ?? ContainerList.palette[0]
        appleScriptEnabled = try c.decodeIfPresent(Bool.self, forKey: .appleScriptEnabled) ?? false
    }
}

/// The order of keys in a JSON object, which `JSONDecoder` doesn't keep.
enum JSONKeyOrder {
    /// The keys of the object under `key` in the top-level object, as the
    /// text has them. nil when there's no such object or the text isn't JSON.
    static func keys(ofObject key: String, in data: Data) -> [String]? {
        let bytes = [UInt8](data)
        var found: [String]?
        let top = scanObject(bytes, at: skipSpace(bytes, 0)) { name, valueStart in
            guard name == key else { return }
            var keys: [String] = []
            if scanObject(bytes, at: valueStart, { inner, _ in keys.append(inner) }) != nil { found = keys }
        }
        return top == nil ? nil : found
    }

    /// Calls `each` with every key and where its value starts; returns
    /// the index after the object.
    private static func scanObject(_ b: [UInt8], at start: Int, _ each: (String, Int) -> Void) -> Int? {
        guard start < b.count, b[start] == UInt8(ascii: "{") else { return nil }
        var i = skipSpace(b, start + 1)
        if i < b.count, b[i] == UInt8(ascii: "}") { return i + 1 }
        while i < b.count {
            guard b[i] == UInt8(ascii: "\""), let end = skipString(b, i),
                  let name = try? JSONDecoder().decode(String.self, from: Data(b[i..<end])) else { return nil }
            i = skipSpace(b, end)
            guard i < b.count, b[i] == UInt8(ascii: ":") else { return nil }
            i = skipSpace(b, i + 1)
            each(name, i)
            guard let after = skipValue(b, i) else { return nil }
            i = skipSpace(b, after)
            guard i < b.count else { return nil }
            if b[i] == UInt8(ascii: "}") { return i + 1 }
            guard b[i] == UInt8(ascii: ",") else { return nil }
            i = skipSpace(b, i + 1)
        }
        return nil
    }

    private static func skipSpace(_ b: [UInt8], _ start: Int) -> Int {
        var i = start
        while i < b.count, [0x20, 0x09, 0x0A, 0x0D].contains(b[i]) { i += 1 }
        return i
    }

    /// The index after the string starting at `start`.
    private static func skipString(_ b: [UInt8], _ start: Int) -> Int? {
        var i = start + 1
        while i < b.count {
            if b[i] == UInt8(ascii: "\\") { i += 2; continue }
            if b[i] == UInt8(ascii: "\"") { return i + 1 }
            i += 1
        }
        return nil
    }

    private static func skipValue(_ b: [UInt8], _ start: Int) -> Int? {
        guard start < b.count else { return nil }
        if b[start] == UInt8(ascii: "\"") { return skipString(b, start) }
        var depth = 0
        var i = start
        while i < b.count {
            switch b[i] {
            case UInt8(ascii: "\""):
                guard let end = skipString(b, i) else { return nil }
                i = end
                continue
            case UInt8(ascii: "{"), UInt8(ascii: "["):
                depth += 1
            case UInt8(ascii: "}"), UInt8(ascii: "]"):
                if depth == 0 { return i }
                depth -= 1
                if depth == 0 { return i + 1 }
            case UInt8(ascii: ","):
                if depth == 0 { return i }
            default:
                break
            }
            i += 1
        }
        return depth == 0 ? i : nil
    }
}
