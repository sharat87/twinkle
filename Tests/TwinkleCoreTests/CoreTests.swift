import Foundation
import Testing
import CommonCrypto
@testable import TwinkleCore

@Suite struct AddressTests {
    @Test(arguments: [
        ("example.com", "https://example.com"),
        ("example.com/path?q=1", "https://example.com/path?q=1"),
        ("https://example.com/a", "https://example.com/a"),
        ("http://example.com", "http://example.com"),
        ("localhost:3000", "http://localhost:3000"),
        ("localhost", "http://localhost"),
        ("192.168.1.10/admin", "http://192.168.1.10/admin"),
        ("myserver:8080", "http://myserver:8080"),
        ("printer.local", "http://printer.local"),
        ("about:blank", "about:blank"),
        ("  github.com  ", "https://github.com"),
    ])
    func addresses(input: String, expected: String) {
        #expect(Address.resolve(input)?.absoluteString == expected)
    }

    @Test(arguments: ["hello world", "swift", "what is 2+2?", "foo.bar baz", "1.5"])
    func searches(input: String) {
        let url = Address.resolve(input)
        #expect(url?.host() == "duckduckgo.com")
    }

    @Test func searchEncoding() {
        let url = Address.resolve("a&b c")
        #expect(url?.absoluteString == "https://duckduckgo.com/?q=a%26b+c")
        #expect(Address.resolve("what is 2+2?")?.absoluteString == "https://duckduckgo.com/?q=what+is+2%2B2%3F")
    }

    @Test func noSearchPrefixes() {
        // DuckDuckGo's own !bangs do this; Twinkle passes them through.
        #expect(Address.parse("!g swift concurrency")
            == .search(url: URL(string: "https://duckduckgo.com/?q=!g+swift+concurrency")!, query: "!g swift concurrency"))
    }

    @Test func samePage() {
        let u = { (s: String) in URL(string: s)! }
        #expect(Address.samePage(u("https://example.com"), u("https://example.com/")))
        #expect(Address.samePage(u("HTTPS://Example.com/a?b=1"), u("https://example.com/a?b=1")))
        #expect(!Address.samePage(u("https://example.com/a"), u("https://example.com/A")))
        #expect(!Address.samePage(u("https://example.com/"), u("http://example.com/")))
        #expect(!Address.samePage(u("https://example.com/#x"), u("https://example.com/")))
        #expect(!Address.samePage(u("https://example.com/?a=1"), u("https://example.com/")))
    }

    @Test(arguments: [
        "https://us-east-1.signin.aws.amazon.com/v1/authorize?response_type=code&client_id=arn:aws:signin:::devtools/same-device&state=x&code_challenge_method=SHA-256&scope=openid&redirect_uri=http://127.0.0.1:53682/oauth/callback",
        "https://claude.com/cai/oauth/authorize?code=true&client_id=x&response_type=code&redirect_uri=http%3A%2F%2Flocalhost%3A54545%2Fcallback",
        "https://login.example.com/authorize?client_id=x&response_type=code",
        "HTTPS://login.example.com/?redirect_uri=http%3A%2F%2Flocalhost&client_id=x",
        "https://github.com/login/device",
        "https://github.com/login?return_to=https%3A%2F%2Fgithub.com%2Flogin%2Fdevice",
        "https://microsoft.com/devicelogin",
        "https://login.microsoftonline.com/common/oauth2/deviceauth",
        "https://example.auth0.com/activate?user_code=ABCD-EFGH",
    ])
    func signInLink(_ address: String) {
        #expect(Address.isSignIn(URL(string: address)!))
    }

    @Test(arguments: [
        "https://example.com/",
        "https://example.com/?client_id=x",
        "https://example.com/?redirect_uri=https%3A%2F%2Fexample.com",
        "https://example.com/?q=client_id%3Dx%26redirect_uri%3Dy",
        "https://example.com/#client_id=x&redirect_uri=y",
        "file:///a?client_id=x&redirect_uri=y",
        "https://example.com/devices",
        "https://example.com/?next=https%3A%2F%2Fexample.com%2Fsettings",
        "https://example.com/?u=file%3A%2F%2F%2Flogin%2Fdevice",
    ])
    func notSignInLink(_ address: String) {
        #expect(!Address.isSignIn(URL(string: address)!))
    }

    @Test func notSecure() {
        let insecure = { (s: String) in Address.isNotSecure(URL(string: s)!) }
        #expect(insecure("http://example.com/"))
        #expect(insecure("HTTP://example.com/"))
        #expect(insecure("http://192.168.1.1/"))
        #expect(insecure("http://printer.local/"))
        #expect(!insecure("https://example.com/"))
        #expect(!insecure("http://localhost:8080/"))
        #expect(!insecure("http://app.localhost/"))
        #expect(!insecure("http://127.0.0.1/"))
        #expect(!insecure("http://[::1]:3000/"))
        #expect(!insecure("about:blank"))
        #expect(!insecure("file:///tmp/a.html"))
    }

    @Test func mayOpenFromPage() {
        let may = { (s: String) in Address.mayOpenFromPage(URL(string: s)!) }
        #expect(may("https://example.com/"))
        #expect(may("data:image/png;base64,iVBORw0KGgo="))
        #expect(may("data:IMAGE/jpeg,abc"))
        #expect(!may("data:text/html,<h1>hi"))
        #expect(!may("data:text/html;base64,PGgxPg=="))
        #expect(!may("data:,hello"))
        #expect(!may("data:image/svg+xml,<svg/>"))
        #expect(!may("DATA:application/xhtml+xml,x"))
    }

    @Test func httpsUpgrade() {
        let up = { (s: String) in Address.httpsUpgrade(URL(string: s)!)?.absoluteString }
        #expect(up("http://example.com/a?b=1#c") == "https://example.com/a?b=1#c")
        #expect(up("HTTP://Example.com") == "https://Example.com")
        #expect(up("https://example.com/") == nil)
        #expect(up("http://example.com:8080/") == nil)
        #expect(up("http://localhost/") == nil)
        #expect(up("http://192.168.1.1/") == nil)
        #expect(up("http://[::1]/") == nil)
        #expect(up("http://nas/") == nil)
        #expect(up("http://printer.local/") == nil)
        #expect(up("about:blank") == nil)
    }

    @Test(arguments: [
        ("abc.sharats.me", "https://abc.sharats.me", "abc.sharats.me"),
        ("  abc.sharats.me\n", "https://abc.sharats.me", "abc.sharats.me"),
        ("`abc.sharats.me`", "https://abc.sharats.me", "abc.sharats.me"),
        ("(abc.sharats.me)", "https://abc.sharats.me", "abc.sharats.me"),
        ("abc.sharats.me.", "https://abc.sharats.me", "abc.sharats.me"),
        ("abc.sharats.me,", "https://abc.sharats.me", "abc.sharats.me"),
        ("abc.sharats.me/docs/page?a=1#top", "https://abc.sharats.me/docs/page?a=1#top", "abc.sharats.me/docs/page?a=1#top"),
        ("https://abc.sharats.me/a", "https://abc.sharats.me/a", "https://abc.sharats.me/a"),
        ("http://abc.sharats.me", "http://abc.sharats.me", "http://abc.sharats.me"),
        ("<https://abc.sharats.me>", "https://abc.sharats.me", "https://abc.sharats.me"),
        ("https://en.wikipedia.org/wiki/Swift_(language)", "https://en.wikipedia.org/wiki/Swift_(language)", "https://en.wikipedia.org/wiki/Swift_(language)"),
        ("localhost:3000", "http://localhost:3000", "localhost:3000"),
        ("localhost:3000/api", "http://localhost:3000/api", "localhost:3000/api"),
        ("localhost", "http://localhost", "localhost"),
        ("127.0.0.1:8080/health", "http://127.0.0.1:8080/health", "127.0.0.1:8080/health"),
        ("[::1]:8080", "http://[::1]:8080", "[::1]:8080"),
        ("myserver:8080", "http://myserver:8080", "myserver:8080"),
        ("printer.local", "http://printer.local", "printer.local"),
        ("github.com/@sharats", "https://github.com/@sharats", "github.com/@sharats"),
        ("http://go/links", "http://go/links", "http://go/links"),
    ])
    func selectedURLMatches(input: String, expectedURL: String, expectedLabel: String) {
        let result = Address.selectedURL(input)
        #expect(result?.url.absoluteString == expectedURL)
        #expect(result?.label == expectedLabel)
    }

    @Test(arguments: [
        "",
        "   ",
        "hello world",
        "swift",
        "1.5",
        "v2.0",
        "12:30",
        "16:9",
        "alice@example.com",
        "mailto:alice@example.com",
        "about:blank",
        "file:///etc/hosts",
        "data:text/html,hi",
        "javascript:alert(1)",
        "ftp://files.example.com",
        "s3://bucket/key",
        "https://",
        "https://...",
        "http://[not-ip]",
        "[not-ip]",
        "foo.bar:99999",
        "foo.bar:0",
        "-bad.com",
        "bad-.com",
        "a..b.com",
        "foo_bar.com",
    ])
    func selectedURLRejects(input: String) {
        #expect(Address.selectedURL(input) == nil)
    }

    @Test func selectedURLTruncatesLongLabel() {
        let long = "https://abc.sharats.me/a/very/long/path/that/should/be/truncated/in/the/menu"
        let result = Address.selectedURL(long)
        #expect(result?.url.absoluteString == long)
        #expect(result?.label.count == 50)
        #expect(result?.label.hasSuffix("…") == true)
    }

    @Test func selectedSearchNormalizesWhitespaceAndEncodes() {
        #expect(Address.selectedSearch("hello world")?.absoluteString == "https://duckduckgo.com/?q=hello+world")
        #expect(Address.selectedSearch("  hello\n\t  world  ")?.absoluteString == "https://duckduckgo.com/?q=hello+world")
        #expect(Address.selectedSearch("2+2 & 3=5?")?.absoluteString == "https://duckduckgo.com/?q=2%2B2+%26+3%3D5%3F")
        #expect(Address.selectedSearch("   \n\t  ") == nil)
        #expect(Address.selectedSearch("") == nil)
    }
}

@Suite struct WindowTitleTests {
    @Test func titleAndHost() {
        let title = WindowTitle.make(title: "Sign in", url: URL(string: "https://accounts.example.com/login"))
        #expect(title == "Sign in (accounts.example.com)")
    }

    @Test func noPageTitleUsesHost() {
        let title = WindowTitle.make(title: " ", url: URL(string: "https://example.com"))
        #expect(title == "example.com (example.com)")
    }

    @Test func blankTab() {
        #expect(WindowTitle.make(title: "", url: nil) == "Twinkle")
        #expect(WindowTitle.make(title: "  About  ", url: URL(string: "about:blank")) == "About")
    }
}

@Suite struct SessionTests {
    @Test func roundTripsMultipleWindows() throws {
        let sessions = WindowSessions(windows: [
            Session(tabs: [], selected: 0),
            Session(tabs: [SavedTab(url: "https://example.com", title: "", container: nil)], selected: 0),
        ], selected: 1)
        let decoded = try JSONDecoder().decode(WindowSessions.self, from: JSONEncoder().encode(sessions))
        #expect(decoded == sessions)
    }
}

@Suite struct SettingsTests {
    @Test func partialFileKeepsDefaults() throws {
        let s = try JSONDecoder().decode(Settings.self, from: Data(#"{"unloadTabsAfterMinutes": 5}"#.utf8))
        #expect(s.unloadTabsAfterMinutes == 5)
        #expect(s.filterLists == Settings().filterLists)
    }

    @Test func ignoresRemovedSettingsKeys() throws {
        let json = #"{"searchURL": "https://example.com/?q=%s", "search": {"": "https://kagi.com/search?q=%s"}, "windowTitleFormat": "{title}", "adBlocking": false, "adBlockingOffFor": ["example.com"], "historyDays": 90, "filterListRefreshDays": 2, "globalPrivacyControl": false, "unloadTabsAfterMinutes": 5}"#
        let s = try JSONDecoder().decode(Settings.self, from: Data(json.utf8))
        #expect(s.unloadTabsAfterMinutes == 5)
        var expected = Settings()
        expected.unloadTabsAfterMinutes = 5
        #expect(s == expected)
    }

    @Test func containersLiveInTheSameFile() throws {
        let json = ##"{"unloadTabsAfterMinutes": 5, "containers": {"Work": {"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF"}}}"##
        let file = try SettingsFile.decode(Data(json.utf8))
        #expect(file.settings.unloadTabsAfterMinutes == 5)
        #expect(file.containers.map(\.name) == ["Work"])

        let again = try SettingsFile.decode(file.encoded())
        #expect(again == file)
        let keys = try JSONSerialization.jsonObject(with: file.encoded()) as! [String: Any]
        #expect(keys["containers"] != nil && keys["search"] == nil && keys["searchURL"] == nil)
        #expect((keys["containers"] as? [String: [String: Any]])?["Work"]?["name"] == nil)
    }

    @Test func noContainersIsAnError() {
        #expect(throws: DecodingError.self) { try SettingsFile.decode(Data(#"{"unloadTabsAfterMinutes": 5}"#.utf8)) }
        #expect(throws: DecodingError.self) { try SettingsFile.decode(Data(#"{"containers": {}}"#.utf8)) }
        #expect(throws: EncodingError.self) { try SettingsFile(containers: []).encoded() }
        let twice = [Container(name: "A", color: "#000000"), Container(name: "A", color: "#000000")]
        #expect(throws: EncodingError.self) { try SettingsFile(containers: twice).encoded() }
    }

    @Test func containersKeepTheFilesOrder() throws {
        let json = ##"""
        {"domains": {"a.com": {"container": "x"}}, "containers": {
          "Zeta": {"id": "6F9619FF-8B86-D011-B42D-00C04FC964F1", "color": "#F97316"},
          "B \"quoted\" {,}": {"id": "6F9619FF-8B86-D011-B42D-00C04FC964F2"},
          "Alpha": {"id": "6F9619FF-8B86-D011-B42D-00C04FC964F3", "appleScriptEnabled": true}
        }, "unknown": ["x", {"a": [1, 2]}]}
        """##
        let file = try SettingsFile.decode(Data(json.utf8))
        #expect(file.containers.map(\.name) == ["Zeta", #"B "quoted" {,}"#, "Alpha"])
        #expect(file.containers.first?.color == "#F97316")
        #expect(file.containers.last?.appleScriptEnabled == true)

        var more = file
        more.containers.append(Container(name: "Banking", color: "#22C55E"))
        let written = try more.encoded()
        #expect(try SettingsFile.decode(written) == more)
        let text = String(decoding: written, as: UTF8.self)
        #expect(text.hasPrefix("{\n  \"containers\" : {\n    \"Zeta\" : {\n      \"appleScriptEnabled\" : false,"))
        #expect(try JSONSerialization.jsonObject(with: written) is [String: Any])
    }
}

@Suite struct FilterConverterTests {
    func rules(_ text: String) -> [ContentRule] { FilterConverter.convert(text).rules }

    /// WebKit's url-filter is a subset of ICU regex and case-insensitive by
    /// default, so NSRegularExpression is a faithful stand-in.
    func matches(_ filter: String, _ url: String) -> Bool {
        let regex = try! NSRegularExpression(pattern: filter, options: [.caseInsensitive])
        return regex.firstMatch(in: url, range: NSRange(url.startIndex..., in: url)) != nil
    }

    @Test func domainAnchor() throws {
        let r = try #require(rules("||ads.example.com^").first)
        #expect(r.action == .block)
        let f = r.trigger.urlFilter
        #expect(matches(f, "https://ads.example.com/banner.js"))
        #expect(matches(f, "https://cdn.ads.example.com/x"))
        #expect(matches(f, "http://ads.example.com/"))
        #expect(matches(f, "https://ads.example.com:8443/"))
        #expect(!matches(f, "https://ads.example.community/"))
        #expect(!matches(f, "https://notads.example.com/"))
        #expect(!matches(f, "https://example.org/?u=ads.example.com.evil"))
    }

    @Test func domainAnchorIsOneRule() {
        #expect(rules("||ads.example.com^").count == 1)
        #expect(rules("||ads.example.com/path^").count == 2)
    }

    @Test func trailingSeparatorAlsoMatchesEndOfURL() {
        let filters = rules("/ads.js^").map(\.trigger.urlFilter)
        #expect(filters.count == 2)
        #expect(filters.contains { matches($0, "https://x.com/ads.js?v=1") })
        #expect(filters.contains { matches($0, "https://x.com/ads.js") })
        #expect(!filters.contains { matches($0, "https://x.com/ads.json") })
    }

    @Test func pathsAndWildcards() throws {
        let f = try #require(rules("/banner/*/ad.gif").first).trigger.urlFilter
        #expect(matches(f, "https://x.com/banner/123/ad.gif"))
        #expect(!matches(f, "https://x.com/banner/ad.png"))
        let start = try #require(rules("|https://tracker.").first).trigger.urlFilter
        #expect(matches(start, "https://tracker.io/p"))
        #expect(!matches(start, "https://site.com/?r=https://tracker.io"))
    }

    @Test func options() throws {
        let r = try #require(rules("||cdn.example^$third-party,script,domain=a.com|b.org").first)
        #expect(r.trigger.loadType == ["third-party"])
        #expect(r.trigger.resourceType == ["script"])
        #expect(r.trigger.ifDomain == ["*a.com", "*b.org"])
    }

    @Test func negatedTypes() throws {
        let r = try #require(rules("||x.com^$~script,~image").first)
        let types = try #require(r.trigger.resourceType)
        #expect(!types.contains("script") && !types.contains("image") && types.contains("style-sheet"))
    }

    @Test func subdocumentIsChildFrameOnly() throws {
        let r = try #require(rules("||ads.net^$subdocument").first)
        #expect(r.trigger.resourceType == ["document"])
        #expect(r.trigger.loadContext == ["child-frame"])
    }

    @Test func unsupportedOptionsAreSkipped() {
        let result = FilterConverter.convert("||x.com^$redirect=noop.js\n||y.com^$csp=script-src 'none'\n/ads[0-9]+/")
        #expect(result.rules.isEmpty)
        #expect(result.skipped == 3)
    }

    @Test func matchEverythingNeedsADomain() {
        #expect(rules("*").isEmpty)
        #expect(rules("*$script,domain=example.com").count == 1)
    }

    @Test func elementHiding() throws {
        let all = rules("##.ad-banner\n##.sponsored\nnews.com,blog.news.com##.popup\n~safe.com##.annoying")
        let generic = try #require(all.first { $0.trigger.ifDomain == nil && $0.trigger.unlessDomain == nil })
        #expect(generic.action == .hide(".ad-banner, .sponsored"))
        let scoped = try #require(all.first { $0.trigger.ifDomain != nil })
        #expect(scoped.trigger.ifDomain == ["*blog.news.com", "*news.com"])
        let unless = try #require(all.first { $0.trigger.unlessDomain != nil })
        #expect(unless.trigger.unlessDomain == ["*safe.com"])
    }

    @Test func proceduralCosmeticsAreSkipped() {
        let result = FilterConverter.convert("##div:has-text(Sponsored)\nexample.com##+js(nobab)\nexample.com#@#.ad:has-text(x)\nexample.com#?#.x:-abp-has(.y)")
        #expect(result.rules.isEmpty)
        #expect(result.skipped == 4)
    }

    @Test func elementHidingExceptions() throws {
        let all = rules("""
        ##.ad
        ##.cookie-bar
        ##.popup
        ##.gone
        news.com##.gone
        a.com,b.com#@#.cookie-bar
        b.com#@#.popup
        a.com#@#.popup
        #@#.gone
        ~c.com#@#.ad
        """)
        #expect(all.count == 2)
        let everywhere = try #require(all.first { $0.trigger.unlessDomain == nil })
        #expect(everywhere.action == .hide(".ad"))
        let excepted = try #require(all.first { $0.trigger.unlessDomain != nil })
        #expect(excepted.trigger.unlessDomain == ["*a.com", "*b.com"])
        #expect(excepted.action == .hide(".cookie-bar, .popup"))
    }

    @Test func exceptionsComeAfterBlocksAndPageExceptionsLast() {
        let all = rules("@@||good.com^$document\n##.ad\n@@||cdn.com/ok.js\n||cdn.com^")
        #expect(all.map(\.action.type) == ["block", "ignore-previous-rules", "css-display-none", "ignore-previous-rules"])
        #expect(all.last?.trigger.ifDomain == ["*good.com"])
    }

    @Test func hostsFiles() {
        let all = rules("# comment\n127.0.0.1 localhost\n0.0.0.0 tracker.example.net # inline\n0.0.0.0 0.0.0.0")
        #expect(all.count == 1)
        #expect(matches(all[0].trigger.urlFilter, "https://tracker.example.net/pixel"))
    }

    @Test func encodesWebKitKeys() throws {
        let json = String(decoding: try JSONEncoder().encode(rules("||a.com^$third-party")), as: UTF8.self)
        #expect(json.contains(#""url-filter""#))
        #expect(json.contains(#""load-type":["third-party"]"#))
        #expect(!json.contains("if-domain"))
    }

    @Test func builtinListConverts() {
        let result = FilterConverter.convert(BuiltinFilters.text)
        #expect(result.skipped == 0)
        #expect(result.rules.count > 30)
    }
}

@Suite struct ContainerSiteTests {
    let personal = Container(name: "Personal", color: "#3B82F6")
    let work = Container(name: "Work", color: "#F97316")
    var containers: [Container] { [personal, work] }

    @Test func subdomainsAndMostSpecificWins() {
        let domains = Domains([
            "example.com": DomainSettings(container: "Personal"),
            "mail.example.com": DomainSettings(container: "Work"),
            "corp.io": DomainSettings(container: "work"),
        ])
        #expect(domains.assignment(forHost: "example.com", in: containers)?.container.name == "Personal")
        #expect(domains.assignment(forHost: "www.example.com", in: containers)?.container.name == "Personal")
        #expect(domains.assignment(forHost: "mail.example.com", in: containers)?.container.name == "Work")
        #expect(domains.assignment(forHost: "a.mail.example.com", in: containers)?.container.name == "Work")
        #expect(domains.assignment(forHost: "WWW.CORP.IO.", in: containers)?.container.name == "Work")
        #expect(domains.assignment(forHost: "notexample.com", in: containers) == nil)
        #expect(domains.assignment(forHost: nil, in: containers) == nil)
    }

    @Test func assignMovesTheSiteAndSupportsWildcard() {
        var domains = Domains([
            "example.com": DomainSettings(container: "Personal"),
            "mail.example.com": DomainSettings(container: "Work"),
            "corp.io": DomainSettings(container: "Work"),
        ])
        #expect(domains.setContainer("Personal", forHost: "www.corp.io") == "corp.io")
        #expect(domains.entries["corp.io"]?.container == "Personal")
        #expect(domains.assignment(forHost: "corp.io", in: containers)?.container.name == "Personal")

        // Clearing removes the entry when there is no inherited default.
        #expect(domains.setContainer(nil, forHost: "corp.io") == "corp.io")
        #expect(domains.entries["corp.io"] == nil)
        #expect(domains.assignment(forHost: "corp.io", in: containers) == nil)

        // Assigning a subdomain preserves its parent's container, and clearing it overrides to none.
        domains.setContainer("Work", forHost: "docs.example.com")
        #expect(domains.assignment(forHost: "docs.example.com", in: containers)?.container.name == "Work")
        #expect(domains.assignment(forHost: "example.com", in: containers)?.container.name == "Personal")
        domains.setContainer(nil, forHost: "docs.example.com")
        #expect(domains.entries["docs.example.com"]?.container == "")
        #expect(domains.assignment(forHost: "docs.example.com", in: containers) == nil)
        domains.setContainer("Personal", forHost: "docs.example.com")
        #expect(domains.entries["docs.example.com"] == nil)

        // Wildcard container default.
        var withDefault = Domains(["*": DomainSettings(container: "Personal")])
        #expect(withDefault.assignment(forHost: "any.example", in: containers)?.container.name == "Personal")
        withDefault.setContainer(nil, forHost: "plain.example")
        #expect(withDefault.assignment(forHost: "plain.example", in: containers) == nil)
        withDefault.setContainer("Personal", forHost: "plain.example")
        #expect(withDefault.entries["plain.example"] == nil)
    }
}

@Suite struct BookmarkContainerTests {
    let personal = Container(name: "Personal", color: "#3B82F6")

    @Test func findsTheNamedContainer() throws {
        #expect(Bookmark(title: "", url: "https://a.com/").target(in: [personal]) == nil)
        #expect(Bookmark(title: "", url: "https://a.com/", container: "Personal").target(in: [personal]) == personal)
        #expect(Bookmark(title: "", url: "https://a.com/", container: "personal").target(in: [personal]) == personal)
        #expect(Bookmark(title: "", url: "https://a.com/", container: "None").target(in: [personal]) == nil)
        #expect(Bookmark(title: "", url: "https://a.com/", container: "Work").target(in: [personal]) == nil)
        #expect(Bookmark(title: "", url: "https://a.com/", container: "").target(in: [personal]) == nil)
    }

    @Test func readsAndWritesTheField() throws {
        let json = #"[{"title": "A", "url": "https://a.com/", "container": "Personal"}, {"title": "B", "url": "https://b.com/"}]"#
        let bookmarks = try JSONDecoder().decode([Bookmark].self, from: Data(json.utf8))
        #expect(bookmarks == [Bookmark(title: "A", url: "https://a.com/", container: "Personal"), Bookmark(title: "B", url: "https://b.com/")])
        let written = String(decoding: try JSONEncoder().encode([bookmarks[1]]), as: UTF8.self)
        #expect(!written.contains("container"))
    }
}

@Suite struct ZoomTests {
    @Test func steps() {
        #expect(Zoom.step(from: 1, in: true) == 1.1)
        #expect(Zoom.step(from: 1, in: false) == 0.9)
        #expect(Zoom.step(from: 1.2, in: true) == 1.25)
        #expect(Zoom.step(from: 3, in: true) == 3)
        #expect(Zoom.step(from: 0.5, in: false) == 0.5)
    }

    @Test func perDomain() throws {
        var d = Domains()
        #expect(d.setZoom(1.25, forHost: "www.example.com") == "example.com")
        #expect(d.zoom(forHost: "example.com") == 1.25)
        #expect(d.zoom(forHost: "docs.example.com") == 1.25)
        #expect(d.zoom(forHost: "other.com") == 1)
        d.setZoom(1.5, forHost: "docs.example.com")
        #expect(d.entries == ["example.com": DomainSettings(zoom: 1.5)])
        d.setZoom(1, forHost: "example.com")
        #expect(d.entries.isEmpty)

        // An entry without a zoom doesn't hide a broader one's.
        d.entries = ["example.com": DomainSettings(zoom: 0.8), "docs.example.com": DomainSettings()]
        #expect(d.zoom(forHost: "docs.example.com") == 0.8)

        let file = try SettingsFile.decode(Data(##"{"domains": {"a.com": {"zoom": 0.8}}, "containers": {"A": {"id": "6F9619FF-8B86-D011-B42D-00C04FC964F1"}}}"##.utf8))
        #expect(file.domains.zoom(forHost: "a.com") == 0.8)
        let none = try SettingsFile.decode(Data(##"{"containers": {"A": {"id": "6F9619FF-8B86-D011-B42D-00C04FC964F1"}}}"##.utf8))
        #expect(none.domains.entries.isEmpty)
    }

    @Test func wildcardZoomDefaultAndOverride() {
        var d = Domains([Domains.wildcard: DomainSettings(zoom: 1.25)])
        #expect(d.zoom(forHost: nil) == 1.25)
        #expect(d.zoom(forHost: "") == 1.25)
        #expect(d.zoom(forHost: "example.com") == 1.25)

        // Overriding "*" back to 1.0 stores an entry for the domain and leaves "*" intact.
        #expect(d.setZoom(1.0, forHost: "www.example.com") == "example.com")
        #expect(d.zoom(forHost: "example.com") == 1.0)
        #expect(d.zoom(forHost: "sub.example.com") == 1.0)
        #expect(d.zoom(forHost: "other.com") == 1.25)
        #expect(d.entries["*"] == DomainSettings(zoom: 1.25))
        #expect(d.entries["example.com"] == DomainSettings(zoom: 1.0))

        // Setting back to the wildcard default removes the domain override.
        #expect(d.setZoom(1.25, forHost: "sub.example.com") == "example.com")
        #expect(d.entries == ["*": DomainSettings(zoom: 1.25)])
    }

    @Test func adBlockingPerDomainAndWildcard() {
        var d = Domains()
        #expect(d.blocks(on: nil))
        #expect(d.blocks(on: "www.example.com"))
        #expect(d.setAdBlockingOff(true, forHost: "www.example.com") == "example.com")
        #expect(!d.blocks(on: "www.example.com"))
        #expect(!d.blocks(on: "example.com"))
        #expect(d.blocks(on: "notexample.com"))
        #expect(d.setAdBlockingOff(false, forHost: "sub.example.com") == "example.com")
        #expect(d.entries.isEmpty)

        // Wildcard adBlockingOff: true with domain override false and toggling back.
        d = Domains(["*": DomainSettings(adBlockingOff: true)])
        #expect(!d.blocks(on: nil))
        #expect(!d.blocks(on: "example.com"))
        #expect(d.setAdBlockingOff(false, forHost: "www.example.com") == "example.com")
        #expect(d.blocks(on: "www.example.com"))
        #expect(d.blocks(on: "sub.example.com"))
        #expect(!d.blocks(on: "other.com"))
        #expect(d.entries["*"] == DomainSettings(adBlockingOff: true))
        #expect(d.entries["example.com"] == DomainSettings(adBlockingOff: false))

        #expect(d.setAdBlockingOff(true, forHost: "sub.example.com") == "example.com")
        #expect(d.entries == ["*": DomainSettings(adBlockingOff: true)])
        #expect(!d.blocks(on: "sub.example.com"))
    }

    @Test func cameraAndMicrophoneAreAllowedSeparatelyAndNeverByWildcard() throws {
        var d = Domains(["*": DomainSettings(allowCamera: true, allowMicrophone: true)])
        #expect(!d.allows(.camera, on: "example.com"))
        #expect(!d.allows(.camera, on: nil))
        #expect(!d.allows(.camera, on: ""))

        #expect(d.setAllows(.camera, true, forHost: "www.example.com") == "example.com")
        #expect(d.allows(.camera, on: "kyc.example.com"))
        #expect(!d.allows(.microphone, on: "example.com"))
        #expect(!d.allows(.camera, on: "notexample.com"))

        d.setAllows(.microphone, true, forHost: "example.com")
        d.setAllows(.camera, false, forHost: "kyc.example.com")
        #expect(d.entries["example.com"] == DomainSettings(allowMicrophone: true))
        d.setAllows(.microphone, false, forHost: "example.com")
        #expect(d.entries["example.com"] == nil)

        // A subdomain's own no wins over its parent's yes, and goes away
        // when it's allowed again.
        d = Domains(["example.com": DomainSettings(allowCamera: true), "ads.example.com": DomainSettings(allowCamera: false)])
        #expect(!d.allows(.camera, on: "ads.example.com"))
        d.setAllows(.camera, true, forHost: "ads.example.com")
        #expect(d.entries == ["example.com": DomainSettings(allowCamera: true)])

        let json = #"{"meet.example": {"allowCamera": true}}"#
        let decoded = try JSONDecoder().decode(Domains.self, from: Data(json.utf8))
        #expect(decoded.allows(.camera, on: "meet.example") && !decoded.allows(.microphone, on: "meet.example"))
    }

    @Test func allowPopupsPerDomainAndWildcard() throws {
        var d = Domains()
        #expect(!d.allowsPopups(on: nil))
        #expect(!d.allowsPopups(on: "www.example.com"))
        #expect(d.setAllowPopups(true, forHost: "www.example.com") == "example.com")
        #expect(d.allowsPopups(on: "www.example.com"))
        #expect(d.allowsPopups(on: "example.com"))
        #expect(!d.allowsPopups(on: "notexample.com"))
        #expect(d.setAllowPopups(false, forHost: "sub.example.com") == "example.com")
        #expect(d.entries.isEmpty)

        // Wildcard allowPopups: true with domain override false and toggling back.
        d = Domains(["*": DomainSettings(allowPopups: true)])
        #expect(d.allowsPopups(on: nil))
        #expect(d.allowsPopups(on: "example.com"))
        #expect(d.setAllowPopups(false, forHost: "www.example.com") == "example.com")
        #expect(!d.allowsPopups(on: "www.example.com"))
        #expect(!d.allowsPopups(on: "sub.example.com"))
        #expect(d.allowsPopups(on: "other.com"))
        #expect(d.entries["*"] == DomainSettings(allowPopups: true))
        #expect(d.entries["example.com"] == DomainSettings(allowPopups: false))

        let data = try JSONEncoder().encode(d)
        let decoded = try JSONDecoder().decode(Domains.self, from: data)
        #expect(decoded == d)

        #expect(d.setAllowPopups(true, forHost: "sub.example.com") == "example.com")
        #expect(d.entries == ["*": DomainSettings(allowPopups: true)])
        #expect(d.allowsPopups(on: "sub.example.com"))
    }
}

@Suite struct HistoryTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    func store() throws -> History {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("twinkle-\(UUID()).sqlite").path
        return try History(path: path)
    }

    @Test func recordsAndCounts() throws {
        let h = try store()
        try h.recordVisit(url: "https://github.com/", title: "GitHub", at: now)
        try h.recordVisit(url: "https://github.com/", title: "", at: now)
        let all = try h.all()
        #expect(all.count == 1)
        #expect(all[0].visits == 2)
        #expect(all[0].title == "GitHub")
    }

    @Test func forgetOld() throws {
        let h = try store()
        try h.recordVisit(url: "https://old.com/", title: "", at: now.addingTimeInterval(-400 * 86_400))
        try h.recordVisit(url: "https://new.com/", title: "", at: now)
        try h.forget(before: now.addingTimeInterval(-180 * 86_400))
        #expect(try h.all().map(\.url) == ["https://new.com/"])
    }

    func index(_ pages: [(String, String, Int, Double)]) -> HistoryIndex {
        HistoryIndex(pages.map { HistoryEntry(url: $0.0, title: $0.1, visits: $0.2, lastVisit: now.addingTimeInterval(-$0.3 * 86_400)) })
    }

    @Test func fuzzyInOrder() {
        var rows: [Int32] = []
        #expect(Fuzzy.score(Array("ghb".utf8), in: Array("github.com".utf8), rows: &rows) != nil)
        #expect(Fuzzy.score(Array("bhg".utf8), in: Array("github.com".utf8), rows: &rows) == nil)
        // Together and at word starts beats scattered.
        let tight = Fuzzy.score(Array("pull".utf8), in: Array("github.com/a/b/pull/1".utf8), rows: &rows)!
        let loose = Fuzzy.score(Array("pull".utf8), in: Array("example.com/p/u/l/l".utf8), rows: &rows)!
        #expect(tight > loose)
    }

    @Test func everyWordMustMatch() {
        let h = index([("https://news.ycombinator.com/item?id=1", "Swift concurrency explained", 1, 0),
                       ("https://swift.org/", "Swift.org", 1, 0)])
        #expect(h.search("swift concurrency", now: now).map(\.entry.url) == ["https://news.ycombinator.com/item?id=1"])
        #expect(h.search("swift zzz", now: now).isEmpty)
    }

    @Test func typedAddressBeatsMentions() {
        let h = index([("https://news.example.com/github-story", "Why github is down", 20, 0),
                       ("https://github.com/", "GitHub", 1, 3)])
        #expect(h.search("gith", now: now).first?.entry.url == "https://github.com/")
    }

    @Test func abbreviations() {
        let h = index([("https://github.com/apple/swift/pulls", "Pull requests · apple/swift", 2, 1),
                       ("https://developer.apple.com/documentation/swiftui", "SwiftUI | Apple Developer", 2, 1),
                       ("https://example.com/", "Example", 2, 1)])
        #expect(h.search("ghpulls", now: now).first?.entry.url == "https://github.com/apple/swift/pulls")
        #expect(h.search("devswui", now: now).first?.entry.url == "https://developer.apple.com/documentation/swiftui")
    }

    @Test func queryStringsDontMatch() {
        let h = index([("https://accounts.example.com/signin?continue=https://mail.example.com/&flow=GlifWebSignIn", "Sign in", 1, 0)])
        #expect(h.search("glif", now: now).isEmpty)
    }

    @Test func recentBeatsStaleAtEqualVisits() {
        let h = index([("https://a.com/x", "", 5, 90), ("https://a.com/y", "", 5, 0)])
        #expect(h.search("a.com", now: now).first?.entry.url == "https://a.com/y")
    }

    @Test func keepsUpToDate() {
        let h = HistoryIndex()
        h.recordVisit(url: "https://a.com/", title: "", at: now)
        h.setTitle("Alpha", for: "https://a.com/")
        h.recordVisit(url: "https://a.com/", title: "", at: now)
        #expect(h.entry(for: "https://a.com/")?.visits == 2)
        #expect(h.search("alph", now: now).first?.entry.title == "Alpha")
        #expect(HistoryIndex.bare("https://www.GitHub.com/") == "github.com")
        #expect(HistoryIndex.bare("https://github.com/a/") == "github.com/a/")
    }

    @Test func fastOnABigHistory() {
        var pages: [HistoryEntry] = []
        let words = ["swift", "github", "docs", "issue", "pull", "react", "news", "blog", "api", "search"]
        for i in 0..<50_000 {
            let w = words[i % words.count], v = words[(i / 10) % words.count]
            pages.append(HistoryEntry(url: "https://\(w)\(i % 300).example.com/\(v)/\(i)/some-longer-path-here?q=\(i)",
                                      title: "\(v.capitalized) \(w) page number \(i)", visits: 1 + i % 7,
                                      lastVisit: now.addingTimeInterval(-Double(i % 180) * 86_400)))
        }
        let h = HistoryIndex(pages)
        var total = 0.0
        for q in ["s", "sw", "swi", "swif", "swift", "gh is", "docs api 12"] {
            let start = Date()
            _ = h.search(q, now: now)
            let t = Date().timeIntervalSince(start)
            total += t
            print("HistoryIndex: \(q): \(String(format: "%.1f", t * 1000)) ms over 50k pages")
        }
        #expect(total / 7 < 1)   // generous: a debug build is far slower than release
    }

    @Test func sessionsWithoutTabIdsStillLoad() throws {
        let s = try JSONDecoder().decode(Session.self, from: Data(#"{"selected":0,"tabs":[{"url":"https://a.com","title":"A"}]}"#.utf8))
        #expect(s.tabs[0].url == "https://a.com")
    }
}

@Suite struct SafariImportTests {
    /// Builds a Cookies.binarycookies file: big-endian header, one page of
    /// little-endian cookie records.
    func cookieFile(_ cookies: [(domain: String, name: String, path: String, value: String, expires: Double, flags: UInt32)]) -> Data {
        func le(_ v: UInt32) -> [UInt8] { (0..<4).map { UInt8((v >> (8 * $0)) & 0xff) } }
        func be(_ v: UInt32) -> [UInt8] { le(v).reversed() }
        var records: [[UInt8]] = []
        for c in cookies {
            let strings = [c.domain, c.name, c.path, c.value].map { Array($0.utf8) + [0] }
            var offsets: [UInt32] = []
            var at: UInt32 = 56
            for s in strings { offsets.append(at); at += UInt32(s.count) }
            var r = le(at) + le(0) + le(c.flags) + le(0)
            for o in offsets { r += le(o) }
            r += [UInt8](repeating: 0, count: 8)
            r += withUnsafeBytes(of: c.expires.bitPattern.littleEndian, Array.init)
            r += withUnsafeBytes(of: Double(0).bitPattern.littleEndian, Array.init)
            for s in strings { r += s }
            records.append(r)
        }
        var page = [0, 0, 1, 0] + le(UInt32(records.count))
        var offset = UInt32(8 + 4 * records.count + 4)
        for r in records { page += le(offset); offset += UInt32(r.count) }
        page += [0, 0, 0, 0]
        for r in records { page += r }
        return Data(Array("cook".utf8) + be(1) + be(UInt32(page.count)) + page + [UInt8](repeating: 0, count: 8))
    }

    @Test func readsBinaryCookies() throws {
        let year2030 = Date(timeIntervalSince1970: 1_900_000_000).timeIntervalSinceReferenceDate
        let data = cookieFile([(".github.com", "logged_in", "/", "yes", year2030, 1 | 4),
                               ("example.com", "id", "/app", "42", year2030, 0)])
        let cookies = try Safari.cookies(binary: data)
        #expect(cookies.count == 2)
        #expect(cookies[0] == BrowserCookie(domain: ".github.com", name: "logged_in", path: "/", value: "yes",
                                           expires: Date(timeIntervalSince1970: 1_900_000_000), secure: true, httpOnly: true))
        #expect(cookies[0].host == "github.com")
        #expect(cookies[1].path == "/app" && !cookies[1].secure && !cookies[1].httpOnly)
        #expect(throws: Safari.Failure.self) { try Safari.cookies(binary: Data("nope".utf8)) }
    }

    @Test func readsBookmarks() throws {
        let plist: [String: Any] = [
            "WebBookmarkType": "WebBookmarkTypeList", "Children": [
                ["WebBookmarkType": "WebBookmarkTypeProxy", "Title": "History"],
                ["WebBookmarkType": "WebBookmarkTypeList", "Title": "BookmarksBar", "Children": [
                    ["WebBookmarkType": "WebBookmarkTypeLeaf", "URLString": "https://github.com/", "URIDictionary": ["title": "GitHub"]],
                    ["WebBookmarkType": "WebBookmarkTypeList", "Title": "Work", "Children": [
                        ["WebBookmarkType": "WebBookmarkTypeLeaf", "URLString": "https://linear.app/", "URIDictionary": ["title": "Linear"]],
                        ["WebBookmarkType": "WebBookmarkTypeLeaf", "URLString": "javascript:alert(1)", "URIDictionary": ["title": "Bookmarklet"]],
                    ]],
                ]],
                ["WebBookmarkType": "WebBookmarkTypeList", "Title": "com.apple.ReadingList", "Children": [
                    ["WebBookmarkType": "WebBookmarkTypeLeaf", "URLString": "https://example.com/post", "URIDictionary": ["title": "A post"]],
                ]],
            ]]
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .binary, options: 0)
        #expect(try Safari.bookmarks(plist: data) == [
            Bookmark(title: "GitHub", url: "https://github.com/"),
            Bookmark(title: "Linear", url: "https://linear.app/"),
            Bookmark(title: "A post", url: "https://example.com/post"),
        ])
    }

    @Test func readsHistoryAndMerges() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("twinkle-\(UUID())")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let safari = dir.appendingPathComponent("History.db")
        // Safari's layout, cut down.
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3")
        p.arguments = [safari.path, """
            CREATE TABLE history_items (id INTEGER PRIMARY KEY, url TEXT, visit_count INTEGER);
            CREATE TABLE history_visits (id INTEGER PRIMARY KEY, history_item INTEGER, visit_time REAL, title TEXT);
            INSERT INTO history_items VALUES (1, 'https://github.com/', 7), (2, 'file:///etc/hosts', 1);
            INSERT INTO history_visits VALUES (1, 1, 700000000, 'Old title'), (2, 1, 800000000, 'GitHub'), (3, 2, 800000000, 'hosts');
            """]
        try p.run()
        p.waitUntilExit()
        let pages = try Safari.history(from: safari)
        #expect(pages == [HistoryEntry(url: "https://github.com/", title: "GitHub", visits: 7,
                                       lastVisit: Date(timeIntervalSinceReferenceDate: 800000000))])

        let mine = try History(path: dir.appendingPathComponent("twinkle.sqlite").path)
        try mine.recordVisit(url: "https://github.com/", title: "Mine", at: Date(timeIntervalSinceReferenceDate: 750000000))
        try mine.importPages(pages)
        try mine.importPages(pages + [HistoryEntry(url: "https://new.example/", title: "", visits: 2, lastVisit: .now)])
        let all = try mine.all()
        let gh = all.first { $0.url == "https://github.com/" }!
        #expect(gh.visits == 15 && gh.title == "Mine" && gh.lastVisit == Date(timeIntervalSinceReferenceDate: 800000000))
        #expect(all.count == 2)
    }
}

@Suite struct HTTPStatusTests {
    @Test func text() {
        #expect(HTTPStatus.text(200) == "200 OK")
        #expect(HTTPStatus.text(404) == "404 Not Found")
        #expect(HTTPStatus.text(599) == "599")
    }
}

@Suite struct FileStoreTests {
    @Test func prettyPrintedJSONHasNoSpaceBeforeColonAndPreservesStrings() throws {
        struct Payload: Codable, Equatable {
            var plain: String
            var escaped: String
            var dict: [String: String]
        }

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("twinkle-\(UUID())")
        let store = try FileStore(directory: dir)
        let payload = Payload(
            plain: "hello : world",
            escaped: #"foo" : bar and "a" : b"#,
            dict: [#"key" : inside"#: #"val\" : ☕️"#]
        )
        try store.save(payload, to: "test.json")

        let text = try String(contentsOf: store.url("test.json"), encoding: .utf8)
        #expect(text.contains(#""plain": "hello : world""#))
        #expect(text.contains(#""escaped": "foo\" : bar and \"a\" : b""#))
        #expect(text.contains(#""key\" : inside": "val\\\" : ☕️""#))
        #expect(!text.contains(#""plain" :"#))
        #expect(!text.contains(#""dict" :"#))
        #expect(try store.load(Payload.self, from: "test.json") == payload)
    }
}

@Suite struct MarkdownTests {
    @Test func link() {
        let u = { (s: String) in URL(string: s)! }
        #expect(Markdown.link(title: "Example Domain", url: u("https://example.com/")) == "[Example Domain](https://example.com/)")
        #expect(Markdown.link(title: "a [b] \\c", url: u("https://example.com/")) == #"[a \[b\] \\c](https://example.com/)"#)
        #expect(Markdown.link(title: "  ", url: u("https://example.com/x")) == "[example.com](https://example.com/x)")
        #expect(Markdown.link(title: "Wiki", url: u("https://en.wikipedia.org/wiki/Swift_(language)"))
                == "[Wiki](https://en.wikipedia.org/wiki/Swift_%28language%29)")
    }
}

@Suite struct TrackingParameterTests {
    func clean(_ s: String) -> String? { TrackingParameters.clean(URL(string: s)!)?.absoluteString }

    @Test func removesTrackingKeepsTheRest() {
        #expect(clean("https://example.com/a?id=5&utm_source=x&utm_medium=y&fbclid=Z#top") == "https://example.com/a?id=5#top")
        #expect(clean("https://example.com/?utm_campaign=x") == "https://example.com/")
        #expect(clean("https://example.com/?q=a%20b&gclid=1&x=%26") == "https://example.com/?q=a%20b&x=%26")
    }

    @Test func leavesCleanAddressesAlone() {
        #expect(clean("https://example.com/?id=5&utm=1&my_utm_source=2") == nil)
        #expect(clean("https://example.com/") == nil)
        #expect(clean("ftp://example.com/?utm_source=x") == nil)
    }

    @Test func plainNamesOnlyOnTheirSites() {
        #expect(clean("https://www.youtube.com/watch?v=abc&si=xyz") == "https://www.youtube.com/watch?v=abc")
        #expect(clean("https://example.com/?si=xyz") == nil)
        #expect(clean("https://x.com/user/status/1?s=20&t=abc") == "https://x.com/user/status/1")
    }

    @Test func keepTrackingParametersPerDomain() {
        let domains = Domains(["example.com": DomainSettings(keepTrackingParameters: true)])
        #expect(!domains.stripsTrackingParameters(on: "www.example.com"))
        #expect(domains.stripsTrackingParameters(on: "other.com"))
        let off = Domains(["*": DomainSettings(keepTrackingParameters: true), "a.com": DomainSettings(keepTrackingParameters: false)])
        #expect(!off.stripsTrackingParameters(on: "b.com"))
        #expect(off.stripsTrackingParameters(on: "a.com"))
    }
}

@Suite struct ChromeImportTests {
    func sqlite(_ file: URL, _ sql: String) throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3")
        p.arguments = [file.path, sql]
        try p.run()
        p.waitUntilExit()
    }

    func tempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("twinkle-\(UUID())")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// Microseconds since 1601, as Chrome counts.
    func chromeTime(_ d: Date) -> Int64 { Int64((d.timeIntervalSince1970 + 11_644_473_600) * 1_000_000) }

    @Test func readsProfiles() throws {
        let state = #"{"profile": {"last_used": "Profile 2", "info_cache": {"Default": {"name": "Personal"}, "Profile 2": {"name": "Work"}}}}"#
        let root = URL(fileURLWithPath: "/chrome")
        #expect(Chrome.profiles(localState: Data(state.utf8), in: root) == [
            Chrome.Profile(folder: root.appendingPathComponent("Profile 2"), name: "Work"),
            Chrome.Profile(folder: root.appendingPathComponent("Default"), name: "Personal"),
        ])
        #expect(Chrome.profiles(localState: Data("{}".utf8), in: root).map(\.name) == ["Default"])
    }

    @Test func readsBookmarks() throws {
        let json = """
        {"roots": {
          "bookmark_bar": {"type": "folder", "children": [
            {"type": "url", "name": "GitHub", "url": "https://github.com/"},
            {"type": "folder", "name": "Work", "children": [
              {"type": "url", "name": "Linear", "url": "https://linear.app/"},
              {"type": "url", "name": "Bookmarklet", "url": "javascript:alert(1)"}]}]},
          "other": {"type": "folder", "children": [{"type": "url", "name": "Other", "url": "http://example.com/"}]},
          "synced": {"type": "folder", "children": []}}}
        """
        #expect(try Chrome.bookmarks(json: Data(json.utf8)) == [
            Bookmark(title: "GitHub", url: "https://github.com/"),
            Bookmark(title: "Linear", url: "https://linear.app/"),
            Bookmark(title: "Other", url: "http://example.com/"),
        ])
        #expect(throws: Chrome.Failure.self) { try Chrome.bookmarks(json: Data("[]".utf8)) }
    }

    @Test func readsHistory() throws {
        let dir = try tempDir()
        let file = dir.appendingPathComponent("History")
        let when = Date(timeIntervalSince1970: 1_800_000_000)
        try sqlite(file, """
            CREATE TABLE urls (id INTEGER PRIMARY KEY, url TEXT, title TEXT, visit_count INTEGER, last_visit_time INTEGER);
            INSERT INTO urls VALUES (1, 'https://github.com/', 'GitHub', 7, \(chromeTime(when))),
                                    (2, 'chrome://settings/', 'Settings', 3, \(chromeTime(when))),
                                    (3, 'https://never.example/', '', 0, 0);
            """)
        let pages = try Chrome.history(from: file)
        #expect(pages.count == 1)
        #expect(pages[0].url == "https://github.com/" && pages[0].title == "GitHub" && pages[0].visits == 7)
        #expect(abs(pages[0].lastVisit.timeIntervalSince(when)) < 0.001)
        #expect(throws: Chrome.Failure.self) { try Chrome.history(from: dir.appendingPathComponent("missing")) }
    }

    /// What Chrome writes: "v10", then AES-128-CBC (IV of spaces) of the
    /// value, with the host's SHA-256 before it in newer versions.
    func encrypt(_ value: String, host: String?, password: String) -> Data {
        let key = Chrome.encryptionKey(password: Data(password.utf8))!
        var plain = Data(value.utf8)
        if let host { plain = Chrome.sha256(host) + plain }
        var out = Data(count: plain.count + kCCBlockSizeAES128)
        var length = 0
        let capacity = out.count
        let iv = [UInt8](repeating: 0x20, count: 16)
        _ = out.withUnsafeMutableBytes { o in
            plain.withUnsafeBytes { i in
                key.withUnsafeBytes { k in
                    CCCrypt(CCOperation(kCCEncrypt), CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionPKCS7Padding),
                            k.baseAddress, key.count, iv, i.baseAddress, plain.count, o.baseAddress, capacity, &length)
                }
            }
        }
        return Data("v10".utf8) + out.prefix(length)
    }

    @Test func readsAndDecryptsCookies() throws {
        let dir = try tempDir()
        let file = dir.appendingPathComponent("Cookies")
        let later = Date(timeIntervalSince1970: 1_900_000_000)
        let hex = { (d: Data) in d.map { String(format: "%02x", $0) }.joined() }
        try sqlite(file, """
            CREATE TABLE cookies (host_key TEXT, name TEXT, value TEXT, encrypted_value BLOB, path TEXT,
                                  expires_utc INTEGER, is_secure INTEGER, is_httponly INTEGER);
            INSERT INTO cookies VALUES
              ('.github.com', 'logged_in', '', X'\(hex(encrypt("yes", host: ".github.com", password: "secret")))', '/', \(chromeTime(later)), 1, 1),
              ('example.com', 'old', '', X'\(hex(encrypt("before-hash", host: nil, password: "secret")))', '/app', \(chromeTime(later)), 0, 0),
              ('plain.example', 'p', 'clear', X'', '/', \(chromeTime(later)), 0, 0),
              ('session.example', 's', 'gone', X'', '/', 0, 0, 0);
            """)
        let (cookies, undecrypted) = try Chrome.cookies(from: file, password: Data("secret".utf8))
        #expect(undecrypted == 0)
        #expect(cookies.map(\.value) == ["yes", "before-hash", "clear"])
        #expect(cookies[0].domain == ".github.com" && cookies[0].host == "github.com" && cookies[0].secure && cookies[0].httpOnly)
        #expect(cookies[1].path == "/app" && !cookies[1].secure)
        #expect(abs(cookies[0].expires.timeIntervalSince(later)) < 0.001)
        #expect(try Chrome.hasEncryptedCookies(file))

        let (withoutKey, missing) = try Chrome.cookies(from: file, password: nil)
        #expect(withoutKey.map(\.value) == ["clear"] && missing == 2)
        let (wrongKey, wrong) = try Chrome.cookies(from: file, password: Data("nope".utf8))
        #expect(wrongKey.map(\.value) == ["clear"] && wrong == 2)
    }
}

@Suite struct BookmarksHTMLTests {
    @Test func parsesExports() {
        let html = """
        <!DOCTYPE NETSCAPE-Bookmark-file-1>
        <DL><p>
            <DT><H3 ADD_DATE="1">Bookmarks bar</H3>
            <DL><p>
                <DT><A HREF="https://github.com/" ADD_DATE="1" ICON="data:image/png;base64,AAAA">GitHub</A>
                <DT><H3>Work</H3>
                <DL><p>
                    <DT><a href="https://example.com/?a=1&amp;b=2">Tom &amp; Jerry&#39;s &#x2605; <b>page</b></a>
                    <DT><A HREF="javascript:alert(1)">Bookmarklet</A>
                    <DT><A HREF='http://single.example/'>Single</A>
                </DL><p>
            </DL><p>
        </DL><p>
        """
        #expect(BookmarksHTML.parse(html) == [
            Bookmark(title: "GitHub", url: "https://github.com/"),
            Bookmark(title: "Tom & Jerry's ★ page", url: "https://example.com/?a=1&b=2"),
            Bookmark(title: "Single", url: "http://single.example/"),
        ])
        #expect(BookmarksHTML.decode("a &bogus; & b &#65;") == "a &bogus; & b A")
    }

    @Test func roundTrips() {
        let bookmarks = [Bookmark(title: "A <b> & \"quoted\"", url: "https://example.com/?a=1&b=\"2\""),
                         Bookmark(title: "", url: "https://untitled.example/")]
        let html = BookmarksHTML.render(bookmarks)
        #expect(html.hasPrefix("<!DOCTYPE NETSCAPE-Bookmark-file-1>"))
        #expect(BookmarksHTML.parse(html) == [bookmarks[0], Bookmark(title: "https://untitled.example/", url: "https://untitled.example/")])
    }
}

@Suite struct RecordingTests {
    private func store() -> RecordingStore {
        RecordingStore(directory: FileManager.default.temporaryDirectory.appendingPathComponent("recordings-\(UUID().uuidString)"))
    }

    @Test func stepsReadBack() throws {
        let store = store()
        defer { try? FileManager.default.removeItem(at: store.directory) }
        let recording = Recording(id: Recording.newID(Date()), started: Date(), container: "Agent")
        try store.create(recording)
        var first = RecordedStep(number: 1, kind: .script, at: Date(), title: "Ran a script")
        try store.append(first, to: recording.id)
        try store.append(RecordedStep(number: 2, kind: .note, at: Date(), title: "Why"), to: recording.id)
        first.acts = [.init(text: "Clicked [1] link \"A\"", box: [0, 0.5, 0.1, 0.1])]
        try store.append(first, to: recording.id)
        // Cut short by a crash.
        let file = store.folder(recording.id).appendingPathComponent("steps.jsonl")
        try (Data(contentsOf: file) + Data("{\"number\":3,\"ki".utf8)).write(to: file)

        let loaded = try #require(store.load(recording.id))
        #expect(loaded.0 == recording)
        #expect(loaded.1.map(\.number) == [1, 2])
        #expect(loaded.1[0].summary == "Clicked [1] link \"A\"")
        #expect(store.ids() == [recording.id])
    }

    @Test func oldOnesGo() throws {
        let store = store()
        defer { try? FileManager.default.removeItem(at: store.directory) }
        let ids = (1...3).map { Recording.newID(Date(timeIntervalSince1970: Double($0) * 1000)) }
        for id in ids { try store.create(Recording(id: id, started: Date(), container: "")) }
        store.prune(now: Date(), keeping: [])
        #expect(store.ids().count == 3)
        // Over the size: the newest goes over it too, but is being made.
        store.prune(now: Date(), keeping: [ids[2]], maxBytes: 1)
        #expect(store.ids() == [ids[2]])
        store.prune(now: Date().addingTimeInterval(15 * 86_400), keeping: [])
        #expect(store.ids().isEmpty)
    }

    @Test func passwordsMasked() {
        var secrets = Secrets()
        secrets.add("it's \"so\" \\ secret")
        secrets.add("7")
        #expect(secrets.mask(#"fill(17, 'it\'s "so" \\ secret'); fill(2, "7")"#) == #"fill(17, '•••'); fill(2, "•••")"#)
        #expect(secrets.mask(#"{"a":"it's \"so\" \\ secret"}"#) == #"{"a":"•••"}"#)
    }

    @Test(arguments: ["../../settings.json", "..", "20260101-000000-abcdef01x"])
    func onlyRecordings(id: String) {
        #expect(store().image("1.jpg", in: id) == nil)
        #expect(store().load(id) == nil)
        #expect(store().image(id, in: "20260101-000000-abcdef01") == nil)
    }

    @Test func requests() {
        #expect(RecordingPages.Request(RecordingPages.home) == .list)
        #expect(RecordingPages.Request(URL(string: "twinkle://recordings/a/1.jpg")!) == .image("1.jpg", in: "a"))
        #expect(RecordingPages.Request(URL(string: "twinkle://elsewhere/")!) == nil)
    }

    @Test func pagesEscape() {
        let bad = "<script>alert(1)</script>\"'"
        var step = RecordedStep(number: 1, kind: .script, at: Date(), title: bad)
        step.acts = [.init(text: bad, box: [0, 0, 1, 1]), .init(text: bad)]
        (step.script, step.result, step.error, step.url, step.before) = (bad, bad, bad, bad, bad)
        let recording = Recording(id: "x", started: Date(), container: bad)
        for html in [RecordingPages.recording(recording, [step]), RecordingPages.list([(recording, [step])])] {
            #expect(!html.contains("<script>alert"))
            #expect(html.contains("&lt;script&gt;alert"))
        }
    }
}
