import Foundation
import SQLite3

/// What the importers from other browsers (Safari, Chrome) have in common.

public enum ImportFailure: Error, CustomStringConvertible {
    case unreadable(String), format(String)
    public var description: String {
        switch self {
        case .unreadable(let s): "can't read \(s)"
        case .format(let s): s
        }
    }
}

/// A cookie read from another browser, to be set in WebKit.
public struct BrowserCookie: Equatable, Sendable {
    public var domain: String
    public var name: String
    public var path: String
    public var value: String
    public var expires: Date
    public var secure: Bool
    public var httpOnly: Bool

    public init(domain: String, name: String, path: String, value: String, expires: Date, secure: Bool, httpOnly: Bool) {
        self.domain = domain
        self.name = name
        self.path = path
        self.value = value
        self.expires = expires
        self.secure = secure
        self.httpOnly = httpOnly
    }

    /// The host to look up a container for: without the leading dot.
    public var host: String { domain.hasPrefix(".") ? String(domain.dropFirst()) : domain }
}

/// A bookmark: bookmarks.json is one flat list, searched by the address
/// bar above plain history.
public struct Bookmark: Codable, Equatable, Sendable {
    public var title: String
    public var url: String
    /// Name of the container the bookmark opens in, or
    /// `Domains.noContainer` for no container. Missing: wherever the
    /// address would open anyway.
    public var container: String?

    public init(title: String, url: String, container: String? = nil) {
        self.title = title
        self.url = url
        self.container = container
    }

    public static let file = "bookmarks.json"

    /// The container this bookmark opens in (`.some(nil)`: no container).
    /// nil when it doesn't say, or names a container that doesn't exist.
    public func target(in containers: [Container]) -> Container?? {
        guard let name = container?.trimmingCharacters(in: .whitespaces), !name.isEmpty else { return nil }
        if Domains.isNoContainer(name) { return .some(nil) }
        let match = containers.first { $0.name == name }
            ?? containers.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }
        return match.map { .some($0) }
    }
}

func isWebAddress(_ url: String) -> Bool {
    let lower = url.lowercased()
    return lower.hasPrefix("http://") || lower.hasPrefix("https://")
}

/// Another browser's SQLite database, read from a copy (with its -wal and
/// -shm), since the browser keeps it open and may be writing to it.
enum SQLiteCopy {
    static func read<T>(_ file: URL, name: String, _ body: (OpaquePointer?) throws -> T) throws -> T {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("twinkle-import-\(UUID().uuidString)")
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }
        let copy = dir.appendingPathComponent(file.lastPathComponent)
        do {
            try fm.copyItem(at: file, to: copy)
        } catch {
            throw ImportFailure.unreadable(file.path)
        }
        for suffix in ["-wal", "-shm", "-journal"] {
            try? fm.copyItem(at: URL(fileURLWithPath: file.path + suffix), to: URL(fileURLWithPath: copy.path + suffix))
        }
        var db: OpaquePointer?
        guard sqlite3_open_v2(copy.path, &db, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK else {
            sqlite3_close(db)
            throw ImportFailure.format("\(name) won't open")
        }
        defer { sqlite3_close(db) }
        return try body(db)
    }

    /// Each row of `sql`, or a format error naming `name`.
    static func rows(_ db: OpaquePointer?, _ sql: String, name: String, _ row: (OpaquePointer?) -> Void) throws {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else {
            throw ImportFailure.format("\(name) isn't laid out as expected: \(String(cString: sqlite3_errmsg(db)))")
        }
        defer { sqlite3_finalize(statement) }
        while sqlite3_step(statement) == SQLITE_ROW { row(statement) }
    }

    static func text(_ statement: OpaquePointer?, _ i: Int32) -> String {
        sqlite3_column_text(statement, i).map { String(cString: $0) } ?? ""
    }

    static func blob(_ statement: OpaquePointer?, _ i: Int32) -> Data {
        guard let bytes = sqlite3_column_blob(statement, i) else { return Data() }
        return Data(bytes: bytes, count: Int(sqlite3_column_bytes(statement, i)))
    }
}
