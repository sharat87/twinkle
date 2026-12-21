import AppKit

MainActor.assumeIsolated {
    // First, so that NSApp is one of these.
    let app = TwinkleApplication.shared
    // WebKit leaves continuous spell checking off in WKWebView unless
    // WebContinuousSpellCheckingEnabled is set (Safari registers it true).
    // Typing ' or " in a page's text field shouldn't turn it into a curly
    // quote; grammar, autocorrect and text replacements keep following the
    // system (and can be toggled from Edit › Spelling and Grammar).
    UserDefaults.standard.register(defaults: [
        "WebContinuousSpellCheckingEnabled": true,
        "WebAutomaticQuoteSubstitutionEnabled": false,
    ])
    Integrity.enforce()
    _ = Relaunch.handoff
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.regular)
    app.run()
}
