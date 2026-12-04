import Foundation

/// Query parameters that only say who sent you, or which ad or email you
/// clicked: `utm_source`, `fbclid`, `gclid` and friends. Pages work the same
/// without them, so they're taken off addresses before the page loads.
public enum TrackingParameters {
    /// Removed on every site. A name ending in `*` is a prefix.
    static let everywhere: [String] = [
        "utm_*",
        // Ad clicks: Google, Microsoft, Facebook, X, TikTok, Yandex, LinkedIn.
        "gclid", "gclsrc", "dclid", "gbraid", "wbraid", "gad_source", "gad_campaignid", "srsltid",
        "msclkid", "fbclid", "twclid", "ttclid", "yclid", "li_fat_id",
        // Email and marketing tools: Mailchimp, HubSpot, Marketo, Olytics,
        // Vero, MailerLite, Adobe, Instagram.
        "mc_eid", "_hsenc", "_hsmi", "__hssc", "__hstc", "__hsfp", "hsCtaTracking", "mkt_tok",
        "oly_anon_id", "oly_enc_id", "vero_id", "vero_conv", "ml_subscriber", "ml_subscriber_hash",
        "s_cid", "igshid", "_openstat", "rb_clickid", "wickedid",
    ]

    /// Names too plain to take off every site, removed only on these sites
    /// and their subdomains.
    static let perSite: [String: [String]] = [
        "youtube.com": ["si"],
        "youtu.be": ["si"],
        "spotify.com": ["si"],
        "instagram.com": ["igsh"],
        "x.com": ["s", "t"],
        "twitter.com": ["s", "t"],
        "linkedin.com": ["trk", "trackingId", "lipi"],
        "tiktok.com": ["_r", "_t", "is_from_webapp", "sender_device"],
    ]

    /// `url` without tracking parameters, or nil when it has none. The rest
    /// of the address is kept exactly as it was, encoding and order included.
    public static func clean(_ url: URL) -> URL? {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              var parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let query = parts.percentEncodedQuery, !query.isEmpty else { return nil }
        let host = parts.host ?? ""
        let names = everywhere + perSite.filter { Hosts.covers($0.key, host) }.flatMap(\.value)

        let pairs = query.split(separator: "&", omittingEmptySubsequences: false)
        let kept = pairs.filter { pair in
            let raw = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false).first ?? ""
            let name = String(raw).removingPercentEncoding ?? String(raw)
            return !names.contains { $0.hasSuffix("*") ? name.hasPrefix($0.dropLast()) : name == $0 }
        }
        guard kept.count < pairs.count else { return nil }
        parts.percentEncodedQuery = kept.isEmpty ? nil : kept.joined(separator: "&")
        return parts.url
    }
}
