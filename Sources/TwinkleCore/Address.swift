import Foundation

/// Turns what was typed in the address field into a URL to load: an address
/// if it looks like one, otherwise a DuckDuckGo search (whose `!bang`s cover
/// searching elsewhere).
public enum Address {
    public enum Resolution: Equatable, Sendable {
        case url(URL)
        case search(url: URL, query: String)
    }

    static let searchURL = "https://duckduckgo.com/?q=%s"

    public static func resolve(_ raw: String) -> URL? {
        switch parse(raw) {
        case .url(let url), .search(let url, _): return url
        case nil: return nil
        }
    }

    public static func parse(_ raw: String) -> Resolution? {
        let input = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !input.isEmpty else { return nil }
        if let url = asURL(input) { return .url(url) }
        return search(input).map { .search(url: $0, query: input) }
    }

    public static func search(_ query: String) -> URL? {
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "&+=?#/;")
        // Spaces as `+`, the form encoding DuckDuckGo itself uses; a literal
        // `+` is already `%2B`, since it's not in `allowed`.
        let encoded = (query.addingPercentEncoding(withAllowedCharacters: allowed) ?? query)
            .replacingOccurrences(of: "%20", with: "+")
        return URL(string: searchURL.replacingOccurrences(of: "%s", with: encoded))
    }

    /// Whether two addresses are the same page, for reusing an open tab:
    /// scheme and host ignore case, and `https://a.com` is `https://a.com/`.
    public static func samePage(_ a: URL, _ b: URL) -> Bool {
        key(a) == key(b)
    }

    static func key(_ url: URL) -> String {
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url.absoluteString }
        parts.scheme = parts.scheme?.lowercased()
        parts.host = parts.host?.lowercased()
        if parts.host != nil, parts.path.isEmpty { parts.path = "/" }
        return parts.string ?? url.absoluteString
    }

    public static func asURL(_ input: String) -> URL? {
        let lower = input.lowercased()
        for prefix in ["about:", "data:", "file:"] where lower.hasPrefix(prefix) {
            return URL(string: input)
        }
        if input.contains(where: \.isWhitespace) { return nil }
        if let schemeEnd = input.range(of: "://") {
            let scheme = input[..<schemeEnd.lowerBound]
            guard !scheme.isEmpty, scheme.allSatisfy({ $0.isLetter || $0.isNumber || "+.-".contains($0) }) else { return nil }
            return URL(string: input)
        }
        guard let host = host(of: input), looksLikeHost(host, hasPort: hasPort(input)) else { return nil }
        let scheme = isLocal(host) ? "http" : "https"
        return URL(string: "\(scheme)://\(input)")
    }

    public struct SelectedURL: Equatable, Sendable {
        public let url: URL
        public let label: String

        public init(url: URL, label: String) {
            self.url = url
            self.label = label
        }
    }

    /// Turns selected page text into a web URL to open from the context menu,
    /// or nil when it doesn't look like one. Unlike `asURL`, this only accepts
    /// `http`/`https` links and bare hosts (not `file:`, `data:`, `about:`,
    /// other schemes, or email addresses).
    public static func selectedURL(_ raw: String) -> SelectedURL? {
        var input = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let wrappers: [(Character, Character)] = [("(", ")"), ("<", ">"), ("\"", "\""), ("'", "'"), ("`", "`")]
        while input.count >= 2, let first = input.first, let last = input.last,
              wrappers.contains(where: { $0.0 == first && $0.1 == last }) {
            input = String(input.dropFirst().dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard !input.isEmpty, !input.contains(where: \.isWhitespace) else { return nil }
        if let url = parseSelectedWebURL(input) {
            return SelectedURL(url: url, label: truncateLabel(input))
        }
        // Trailing sentence punctuation caught by drag-selecting prose.
        let cleaned = String(input.reversed().drop(while: { ".,;".contains($0) }).reversed())
        if cleaned != input, !cleaned.isEmpty, let url = parseSelectedWebURL(cleaned) {
            return SelectedURL(url: url, label: truncateLabel(cleaned))
        }
        return nil
    }

    private static func parseSelectedWebURL(_ input: String) -> URL? {
        if let schemeEnd = input.range(of: "://") {
            let scheme = input[..<schemeEnd.lowerBound].lowercased()
            guard scheme == "http" || scheme == "https",
                  let url = URL(string: input),
                  let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
                  let host = parts.host, !host.isEmpty else { return nil }
            if let port = parts.port, !(1...65535).contains(port) { return nil }
            guard isValidSelectedHost(host.lowercased(), requireTLD: false, hasPort: parts.port != nil) else { return nil }
            return url
        }

        // Bare host/path: reject user@host (email addresses) and invalid ports.
        var authority = Substring(input)
        if let end = authority.firstIndex(where: { "/?#".contains($0) }) { authority = authority[..<end] }
        guard !authority.isEmpty, !authority.contains("@") else { return nil }

        let host: String
        let hasPort: Bool
        if authority.hasPrefix("[") {
            guard let close = authority.firstIndex(of: "]") else { return nil }
            host = String(authority[...close]).lowercased()
            let rest = authority[authority.index(after: close)...]
            if rest.isEmpty {
                hasPort = false
            } else {
                guard rest.hasPrefix(":"), isValidPort(rest.dropFirst()) else { return nil }
                hasPort = true
            }
        } else if let colon = authority.firstIndex(of: ":") {
            guard isValidPort(authority[authority.index(after: colon)...]) else { return nil }
            host = String(authority[..<colon]).lowercased()
            hasPort = true
        } else {
            host = String(authority).lowercased()
            hasPort = false
        }

        guard isValidSelectedHost(host, requireTLD: true, hasPort: hasPort) else { return nil }
        let scheme = isLocal(host) ? "http" : "https"
        return URL(string: "\(scheme)://\(input)")
    }

    private static func isValidPort(_ port: Substring) -> Bool {
        !port.isEmpty && port.count <= 5 && port.allSatisfy(\.isNumber)
            && (Int(port).map { (1...65535).contains($0) } ?? false)
    }

    private static func isIPv6Literal(_ host: String) -> Bool {
        guard host.hasPrefix("["), host.hasSuffix("]") else { return false }
        let inner = host.dropFirst().dropLast()
        return inner.contains(":") && !inner.isEmpty && inner.allSatisfy { $0.isHexDigit || $0 == ":" || $0 == "." }
    }

    private static func isValidSelectedHost(_ host: String, requireTLD: Bool, hasPort: Bool) -> Bool {
        if host == "localhost" || isIPv4(host) || isIPv6Literal(host) { return true }
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        let validLabels = labels.allSatisfy { label in
            !label.isEmpty && !label.hasPrefix("-") && !label.hasSuffix("-")
                && label.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" }
        }
        guard validLabels else { return false }
        if labels.count == 1 {
            guard host.contains(where: \.isLetter) else { return false }
            return !requireTLD || hasPort
        }
        if !requireTLD { return true }
        guard let tld = labels.last else { return false }
        return (tld.count >= 2 && tld.allSatisfy(\.isLetter)) || (tld.hasPrefix("xn--") && tld.count > 4)
    }

    private static func truncateLabel(_ text: String, maxLength: Int = 50) -> String {
        text.count > maxLength ? String(text.prefix(maxLength - 1)) + "…" : text
    }

    /// The host part of something like `user@example.com:8080/path?q#f`.
    static func host(of input: String) -> String? {
        var rest = Substring(input)
        if let end = rest.firstIndex(where: { "/?#".contains($0) }) { rest = rest[..<end] }
        if let at = rest.lastIndex(of: "@") { rest = rest[rest.index(after: at)...] }
        if rest.hasPrefix("[") {
            // IPv6 literal.
            guard let close = rest.firstIndex(of: "]") else { return nil }
            return String(rest[...close])
        }
        if let colon = rest.firstIndex(of: ":") {
            let port = rest[rest.index(after: colon)...]
            guard !port.isEmpty, port.allSatisfy(\.isNumber) else { return nil }
            rest = rest[..<colon]
        }
        return rest.isEmpty ? nil : String(rest).lowercased()
    }

    static func hasPort(_ input: String) -> Bool {
        guard let h = host(of: input) else { return false }
        return input.lowercased().contains(h + ":")
    }

    static func looksLikeHost(_ host: String, hasPort: Bool) -> Bool {
        if host == "localhost" || host.hasPrefix("[") || isIPv4(host) { return true }
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        let validLabels = labels.allSatisfy { label in
            !label.isEmpty && label.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" }
        }
        guard validLabels else { return false }
        // A single word with a port, like `myserver:8080`.
        if labels.count == 1 { return hasPort }
        // `example.com`; the last label has to be a plausible TLD.
        guard let tld = labels.last, tld.count >= 2, tld.allSatisfy(\.isLetter) else { return false }
        return true
    }

    static func isIPv4(_ host: String) -> Bool {
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        return parts.count == 4 && parts.allSatisfy { p in
            !p.isEmpty && p.count <= 3 && p.allSatisfy(\.isNumber) && (Int(p) ?? 256) <= 255
        }
    }

    /// Whether a link starts an OAuth sign-in, as command-line tools open
    /// (`aws login`, `railway login`, `gh auth login`, Claude's): which
    /// container it opens in decides whose session it gets. Either an
    /// authorization request, or a device-flow page where you type the code
    /// the tool shows (`github.com/login/device`, `microsoft.com/devicelogin`),
    /// or a sign-in page that returns to one of those
    /// (`github.com/login?return_to=…/login/device`).
    public static func isSignIn(_ url: URL, depth: Int = 0) -> Bool {
        guard ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
              let parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return false }
        let segments = parts.path.lowercased().split(separator: "/")
        if segments.contains(where: { ["device", "devicelogin", "deviceauth"].contains($0) }) { return true }
        let items = parts.queryItems ?? []
        let names = Set(items.map(\.name))
        if names.contains("user_code") { return true }
        if names.contains("client_id") && !names.isDisjoint(with: ["redirect_uri", "response_type"]) { return true }
        guard depth < 2 else { return false }
        return items.contains { item in
            guard let value = item.value, let inner = URL(string: value) else { return false }
            return isSignIn(inner, depth: depth + 1)
        }
    }

    /// The `https:` address to try first for an `http:` one, or nil when it
    /// should load as it is: local hosts, and addresses with a port (an
    /// HTTP server on :8080 seldom answers TLS there).
    public static func httpsUpgrade(_ url: URL) -> URL? {
        guard url.scheme?.lowercased() == "http", url.port == nil,
              let host = url.host()?.lowercased(), !host.isEmpty, !isLocal(host),
              var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        parts.scheme = "https"
        return parts.url
    }

    /// Whether a page is fetched in the clear and should say so: `http:`
    /// addresses, except this machine itself (localhost and
    /// loopback addresses, which never leave it).
    public static func isNotSecure(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "http" else { return false }
        let host = (url.host() ?? "").lowercased()
        let loopback = host == "localhost" || host.hasSuffix(".localhost") || host.hasPrefix("127.")
            || host == "[::1]" || host == "::1"
        return !loopback
    }

    /// Whether a page may open `url` in a new tab itself (⌘-click,
    /// target=_blank, Open Frame in New Tab). Not `data:` documents: WebKit
    /// keeps pages from going to those, as they're a way to show a fake
    /// sign-in page under an address that names no site. `data:` images
    /// (Open Image in New Window) are fine, but not SVG, which can hold a
    /// whole page.
    public static func mayOpenFromPage(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "data" else { return true }
        let type = url.absoluteString.dropFirst("data:".count)
            .prefix { $0 != ";" && $0 != "," }
            .trimmingCharacters(in: .whitespaces).lowercased()
        return type.hasPrefix("image/") && !type.hasPrefix("image/svg")
    }

    /// Hosts that usually don't speak HTTPS: local machines and the LAN.
    static func isLocal(_ host: String) -> Bool {
        if host == "localhost" || host.hasPrefix("[") || isIPv4(host) { return true }
        if !host.contains(".") { return true }
        return [".localhost", ".local", ".lan", ".internal", ".home.arpa", ".test"].contains { host.hasSuffix($0) }
    }
}
