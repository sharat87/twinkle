import Foundation

/// The bookmarks file every browser imports and exports (the old Netscape
/// format): `<DT><A HREF="…">Title</A>` lines in nested `<DL>` folders.
public enum BookmarksHTML {
    /// Every web bookmark in the file, in order, folders flattened away.
    public static func parse(_ html: String) -> [Bookmark] {
        let pattern = #"<a\s[^>]*?href\s*=\s*(?:"([^"]*)"|'([^']*)')[^>]*>(.*?)</a>"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive, .dotMatchesLineSeparators]) else {
            return []
        }
        let ns = html as NSString
        return regex.matches(in: html, range: NSRange(location: 0, length: ns.length)).compactMap { m in
            func group(_ i: Int) -> String? {
                m.range(at: i).location == NSNotFound ? nil : ns.substring(with: m.range(at: i))
            }
            let url = decode(group(1) ?? group(2) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard isWebAddress(url) else { return nil }
            let title = decode(stripTags(group(3) ?? "")).trimmingCharacters(in: .whitespacesAndNewlines)
            return Bookmark(title: title, url: url)
        }
    }

    /// The bookmarks as a file other browsers import, in one flat list.
    public static func render(_ bookmarks: [Bookmark]) -> String {
        var lines = [
            "<!DOCTYPE NETSCAPE-Bookmark-file-1>",
            "<!-- This is an automatically generated file.",
            "     It will be read and overwritten.",
            "     DO NOT EDIT! -->",
            #"<META HTTP-EQUIV="Content-Type" CONTENT="text/html; charset=UTF-8">"#,
            "<TITLE>Bookmarks</TITLE>",
            "<H1>Bookmarks</H1>",
            "<DL><p>",
        ]
        for b in bookmarks {
            lines.append(#"    <DT><A HREF="\#(escape(b.url))">\#(escape(b.title.isEmpty ? b.url : b.title))</A>"#)
        }
        lines.append("</DL><p>")
        return lines.joined(separator: "\n") + "\n"
    }

    static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }

    private static func stripTags(_ s: String) -> String {
        s.replacingOccurrences(of: "<[^>]*>", with: "", options: .regularExpression)
    }

    /// Character references: the named ones these files use, and numeric.
    static func decode(_ s: String) -> String {
        guard s.contains("&") else { return s }
        let named = ["amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": "\u{a0}"]
        var out = ""
        var rest = Substring(s)
        while let amp = rest.firstIndex(of: "&") {
            out += rest[..<amp]
            let after = rest[rest.index(after: amp)...]
            if let semi = after.prefix(10).firstIndex(of: ";") {
                let name = String(after[..<semi])
                var char: String?
                if name.hasPrefix("#x") || name.hasPrefix("#X") {
                    char = UInt32(name.dropFirst(2), radix: 16).flatMap(Unicode.Scalar.init).map { String($0) }
                } else if name.hasPrefix("#") {
                    char = UInt32(name.dropFirst()).flatMap(Unicode.Scalar.init).map { String($0) }
                } else {
                    char = named[name.lowercased()]
                }
                if let char {
                    out += char
                    rest = after[after.index(after: semi)...]
                    continue
                }
            }
            out += "&"
            rest = after
        }
        return out + rest
    }
}
