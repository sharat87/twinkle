import Foundation
import SQLite3
#if canImport(CommonCrypto)
import CommonCrypto
#endif

/// Reading Chrome's history, bookmarks and cookies, for a one-off import.
/// Each Chrome profile is a folder ("Default", "Profile 1", …) under
/// Chrome's own; macOS keeps them behind Full Disk Access.
public enum Chrome {
    public typealias Failure = ImportFailure

    public static var folder: URL { Home.url.appendingPathComponent("Library/Application Support/Google/Chrome") }

    public struct Profile: Equatable, Sendable {
        public var folder: URL
        public var name: String

        public init(folder: URL, name: String) {
            self.folder = folder
            self.name = name
        }

        public var historyFile: URL { folder.appendingPathComponent("History") }
        public var bookmarksFile: URL { folder.appendingPathComponent("Bookmarks") }
        /// Where Chrome keeps cookies has moved between versions.
        public var cookieFiles: [URL] {
            [folder.appendingPathComponent("Cookies"), folder.appendingPathComponent("Network/Cookies")]
        }
    }

    // MARK: Profiles

    /// Chrome's profiles, the last used first, named as in Chrome. From
    /// `Local State`, or the profile folders when that can't be read.
    public static func profiles(in folder: URL = folder) throws -> [Profile] {
        if let data = try? Data(contentsOf: folder.appendingPathComponent("Local State")) {
            return profiles(localState: data, in: folder)
        }
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else {
            throw Failure.unreadable(folder.path)
        }
        return names.filter { $0 == "Default" || $0.hasPrefix("Profile ") }
            .sorted { ($0 == "Default" ? "" : $0).localizedStandardCompare($1 == "Default" ? "" : $1) == .orderedAscending }
            .map { Profile(folder: folder.appendingPathComponent($0), name: $0) }
    }

    public static func profiles(localState data: Data, in folder: URL) -> [Profile] {
        let profile = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["profile"] as? [String: Any]
        let cache = profile?["info_cache"] as? [String: [String: Any]] ?? [:]
        let lastUsed = profile?["last_used"] as? String ?? "Default"
        var dirs = cache.keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        if dirs.isEmpty { dirs = ["Default"] }
        if let i = dirs.firstIndex(of: lastUsed) { dirs.insert(dirs.remove(at: i), at: 0) }
        return dirs.map { dir in
            Profile(folder: folder.appendingPathComponent(dir), name: cache[dir]?["name"] as? String ?? dir)
        }
    }

    // MARK: History

    /// Chrome counts time in microseconds since 1601.
    static func date(chrome microseconds: Int64) -> Date {
        Date(timeIntervalSince1970: Double(microseconds) / 1_000_000 - 11_644_473_600)
    }

    /// Every web page in the profile's history. Read from a copy, since
    /// Chrome keeps (and locks) the database while it runs.
    public static func history(from file: URL) throws -> [HistoryEntry] {
        try SQLiteCopy.read(file, name: "Chrome's History") { db in
            var entries: [HistoryEntry] = []
            try SQLiteCopy.rows(db, "SELECT url, title, visit_count, last_visit_time FROM urls WHERE last_visit_time > 0",
                                name: "Chrome's History") { s in
                let url = SQLiteCopy.text(s, 0)
                guard isWebAddress(url) else { return }
                entries.append(HistoryEntry(url: url, title: SQLiteCopy.text(s, 1),
                                            visits: max(1, Int(sqlite3_column_int64(s, 2))),
                                            lastVisit: date(chrome: sqlite3_column_int64(s, 3))))
            }
            return entries
        }
    }

    // MARK: Bookmarks

    /// Bookmarks in order (the bookmarks bar, other bookmarks, then mobile),
    /// folders flattened away.
    public static func bookmarks(from file: URL) throws -> [Bookmark] {
        guard let data = try? Data(contentsOf: file) else { throw Failure.unreadable(file.path) }
        return try bookmarks(json: data)
    }

    public static func bookmarks(json data: Data) throws -> [Bookmark] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let roots = root["roots"] as? [String: Any] else {
            throw Failure.format("Chrome's Bookmarks file isn't laid out as expected")
        }
        var found: [Bookmark] = []
        func walk(_ node: [String: Any]) {
            switch node["type"] as? String {
            case "url":
                guard let url = node["url"] as? String, isWebAddress(url) else { return }
                found.append(Bookmark(title: node["name"] as? String ?? "", url: url))
            case "folder":
                for child in node["children"] as? [[String: Any]] ?? [] { walk(child) }
            default:
                return
            }
        }
        for key in ["bookmark_bar", "other", "synced"] {
            if let node = roots[key] as? [String: Any] { walk(node) }
        }
        return found
    }

    // MARK: Cookies

    /// The profile's cookie database, nil when there's none it can read.
    public static func cookieFile(of profile: Profile) -> URL? {
        profile.cookieFiles.first { FileManager.default.isReadableFile(atPath: $0.path) }
    }

    /// The profile's cookies that outlive the session (Chrome's session
    /// cookies would end when Twinkle quits anyway). Encrypted values are
    /// decrypted with `password`, Chrome's "Chrome Safe Storage" Keychain
    /// item; without it, only cookies stored in the clear come through.
    /// Returns the cookies and how many couldn't be decrypted.
    public static func cookies(from file: URL, password: Data?) throws -> (cookies: [BrowserCookie], undecrypted: Int) {
        let key = password.flatMap(encryptionKey)
        return try SQLiteCopy.read(file, name: "Chrome's Cookies") { db in
            var cookies: [BrowserCookie] = []
            var undecrypted = 0
            try SQLiteCopy.rows(db, """
                SELECT host_key, name, value, encrypted_value, path, expires_utc, is_secure, is_httponly
                FROM cookies WHERE expires_utc > 0
                """, name: "Chrome's Cookies") { s in
                let host = SQLiteCopy.text(s, 0)
                var value = SQLiteCopy.text(s, 2)
                let encrypted = SQLiteCopy.blob(s, 3)
                if value.isEmpty, !encrypted.isEmpty {
                    guard let key, let plain = decrypt(encrypted, key: key, host: host) else {
                        undecrypted += 1
                        return
                    }
                    value = plain
                }
                cookies.append(BrowserCookie(
                    domain: host, name: SQLiteCopy.text(s, 1), path: SQLiteCopy.text(s, 4), value: value,
                    expires: date(chrome: sqlite3_column_int64(s, 5)),
                    secure: sqlite3_column_int(s, 6) != 0, httpOnly: sqlite3_column_int(s, 7) != 0))
            }
            return (cookies, undecrypted)
        }
    }

    /// Whether any of the profile's lasting cookies are encrypted: if none
    /// are, there's no need to ask the Keychain for Chrome's password.
    public static func hasEncryptedCookies(_ file: URL) throws -> Bool {
        try SQLiteCopy.read(file, name: "Chrome's Cookies") { db in
            var found = false
            try SQLiteCopy.rows(db, "SELECT 1 FROM cookies WHERE expires_utc > 0 AND length(encrypted_value) > 0 LIMIT 1",
                                name: "Chrome's Cookies") { _ in found = true }
            return found
        }
    }

    /// Chrome on macOS: AES-128 key = PBKDF2-SHA1(password, "saltysalt",
    /// 1003 rounds).
    static func encryptionKey(password: Data) -> Data? {
        #if canImport(CommonCrypto)
        var key = Data(count: kCCKeySizeAES128)
        let salt = Array("saltysalt".utf8)
        let status = key.withUnsafeMutableBytes { keyBytes in
            password.withUnsafeBytes { passwordBytes in
                CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2),
                                     passwordBytes.baseAddress?.assumingMemoryBound(to: CChar.self), password.count,
                                     salt, salt.count, CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA1), 1003,
                                     keyBytes.baseAddress?.assumingMemoryBound(to: UInt8.self), kCCKeySizeAES128)
            }
        }
        return status == kCCSuccess ? key : nil
        #else
        return nil
        #endif
    }

    /// A "v10" value: AES-128-CBC with an IV of 16 spaces. Newer Chrome
    /// puts the SHA-256 of the cookie's host before the value, to stop
    /// values being moved between sites; that's checked and taken off.
    static func decrypt(_ encrypted: Data, key: Data, host: String) -> String? {
        #if canImport(CommonCrypto)
        guard encrypted.starts(with: Array("v10".utf8)) else { return nil }
        let body = encrypted.dropFirst(3)
        let iv = [UInt8](repeating: 0x20, count: kCCBlockSizeAES128)
        var out = Data(count: body.count + kCCBlockSizeAES128)
        var length = 0
        let outCapacity = out.count
        let status = out.withUnsafeMutableBytes { outBytes in
            body.withUnsafeBytes { inBytes in
                key.withUnsafeBytes { keyBytes in
                    CCCrypt(CCOperation(kCCDecrypt), CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionPKCS7Padding),
                            keyBytes.baseAddress, key.count, iv, inBytes.baseAddress, body.count,
                            outBytes.baseAddress, outCapacity, &length)
                }
            }
        }
        guard status == kCCSuccess else { return nil }
        var plain = out.prefix(length)
        if plain.count >= Int(CC_SHA256_DIGEST_LENGTH), plain.prefix(Int(CC_SHA256_DIGEST_LENGTH)) == sha256(host) {
            plain = plain.dropFirst(Int(CC_SHA256_DIGEST_LENGTH))
        }
        return String(data: plain, encoding: .utf8)
        #else
        return nil
        #endif
    }

    #if canImport(CommonCrypto)
    static func sha256(_ s: String) -> Data {
        let bytes = Array(s.utf8)
        var digest = [UInt8](repeating: 0, count: Int(CC_SHA256_DIGEST_LENGTH))
        CC_SHA256(bytes, CC_LONG(bytes.count), &digest)
        return Data(digest)
    }
    #endif
}
