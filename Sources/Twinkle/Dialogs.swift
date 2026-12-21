import AppKit

/// The page's alert/confirm/prompt and HTTP sign-in, over its own tab only,
/// and the sheet for naming things.
@MainActor
enum Dialogs {
    static func alert(_ message: String, from host: String?, done: @escaping () -> Void) -> PageDialog {
        let dialog = PageDialog(title: host.map { "\($0) says" } ?? "The page says", message: message, cancel: nil) { _ in done() }
        dialog.fromScript = message
        return dialog
    }

    static func confirm(_ message: String, from host: String?, done: @escaping (Bool) -> Void) -> PageDialog {
        let dialog = PageDialog(title: host.map { "\($0) says" } ?? "The page says", message: message, done: done)
        dialog.fromScript = message
        return dialog
    }

    static func prompt(_ message: String, defaultText: String?, from host: String?,
                       done: @escaping (String?) -> Void) -> PageDialog {
        let field = NSTextField(string: defaultText ?? "")
        let dialog = PageDialog(title: host.map { "\($0) asks" } ?? "The page asks", message: message,
                                fields: [field]) { done($0 ? field.stringValue : nil) }
        dialog.fromScript = message
        return dialog
    }

    static func leavePage(from host: String?, done: @escaping (Bool) -> Void) -> PageDialog {
        let site = host.flatMap { $0.isEmpty ? nil : $0 }
        let message = "Changes you made may not be saved."
        let dialog = PageDialog(title: "Leave \(site ?? "this page")?", message: message,
                                ok: "Leave", cancel: "Stay", done: done)
        dialog.fromScript = message
        dialog.isBeforeUnload = true
        return dialog
    }

    /// HTTP Basic/Digest sign-in. Plain fields, so password managers'
    /// auto-type works on them.
    static func credentials(host: String, realm: String?,
                            done: @escaping ((user: String, password: String)?) -> Void) -> PageDialog {
        let user = NSTextField()
        user.placeholderString = "User name"
        let password = NSSecureTextField()
        password.placeholderString = "Password"
        return PageDialog(title: "Sign in to \(host)", message: realm?.isEmpty == false ? realm : nil,
                          fields: [user, password], ok: "Sign In") { ok in
            done(ok ? (user.stringValue, password.stringValue) : nil)
        }
    }

    static func askForName(title: String, placeholder: String, in window: NSWindow?, done: @escaping (String?) -> Void) {
        let alert = NSAlert()
        alert.messageText = title
        let field = NSTextField()
        field.placeholderString = placeholder
        field.frame = NSRect(x: 0, y: 0, width: 240, height: 24)
        alert.accessoryView = field
        alert.addButton(withTitle: "Create")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        present(alert, in: window) { response in
            let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            done(response == .alertFirstButtonReturn && !name.isEmpty ? name : nil)
        }
    }

    /// Every site, scrolling when there are many: it's for checking that
    /// nothing unexpected is there, so none may be cut off.
    static func showSites(_ sites: [(site: String, hasCookies: Bool)], container: String, in window: NSWindow?) {
        let alert = NSAlert()
        alert.addButton(withTitle: "OK")
        if sites.isEmpty {
            alert.messageText = "No sites have cookies or data in \(container)"
        } else {
            alert.messageText = "\(sites.count) site\(sites.count == 1 ? " has" : "s have") cookies or data in \(container)"
            let scroll = NSTextView.scrollableTextView()
            scroll.frame = NSRect(x: 0, y: 0, width: 300, height: min(CGFloat(sites.count) * 18 + 12, 320))
            scroll.borderType = .bezelBorder
            if let text = scroll.documentView as? NSTextView {
                text.isEditable = false
                text.font = .monospacedSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
                text.textContainerInset = NSSize(width: 2, height: 4)
                text.string = sites.map { $0.hasCookies ? $0.site : "\($0.site) (no cookies)" }.joined(separator: "\n")
            }
            alert.accessoryView = scroll
        }
        present(alert, in: window) { _ in }
    }

    /// A long report to read or copy.
    static func showReport(_ report: String, title: String, message: String, in window: NSWindow?) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: "Copy")
        alert.addButton(withTitle: "Close").keyEquivalent = "\u{1b}"
        let scroll = NSTextView.scrollableTextView()
        scroll.frame = NSRect(x: 0, y: 0, width: 640, height: 320)
        scroll.borderType = .bezelBorder
        if let text = scroll.documentView as? NSTextView {
            text.isEditable = false
            // Until it's open: AppKit scrolls selectable text part way down
            // as the sheet lays itself out.
            text.isSelectable = false
            text.font = .monospacedSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
            text.textContainerInset = NSSize(width: 2, height: 4)
            text.string = report
        }
        alert.accessoryView = scroll
        present(alert, in: window) { response in
            guard response == .alertFirstButtonReturn else { return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(report, forType: .string)
        }
        (scroll.documentView as? NSTextView)?.isSelectable = true
    }

    private static func present(_ alert: NSAlert, in window: NSWindow?, done: @escaping (NSApplication.ModalResponse) -> Void) {
        if let window {
            alert.beginSheetModal(for: window, completionHandler: done)
        } else {
            done(alert.runModal())
        }
    }
}

/// A page's alert, confirm, prompt or sign-in, laid over that tab's page:
/// the page waits for an answer, but the other tabs and the rest of the
/// window carry on, and it's still there when you come back to the tab.
@MainActor
final class PageDialog: NSView, NSTextFieldDelegate {
    private var done: ((Bool) -> Void)?
    /// Called once it's answered, before the page hears the answer.
    var onFinish: (() -> Void)?
    /// What takes the keyboard while it's up: the first field or the
    /// choices, else itself.
    let focus: NSView?
    let title: String
    /// Asking to open an app, so a page can't stack up more of them.
    var isAppPrompt = false
    /// Asking to open a blocked pop-up, so a page can't stack up more of them.
    var isPopupPrompt = false
    /// `beforeunload` confirmation; closing the tab again while it's up closes it.
    var isBeforeUnload = false
    /// The message of the page's own alert, confirm or prompt, which
    /// AppleScript may read and answer; nil for Twinkle's dialogs and sign-ins.
    var fromScript: String?
    private let fields: [NSTextField]

    init(title: String, message: String?, fields: [NSTextField] = [], choices: ChoiceList? = nil,
         ok: String = "OK", cancel: String? = "Cancel", done: @escaping (Bool) -> Void) {
        self.done = done
        self.title = title
        self.focus = fields.first ?? choices
        self.fields = fields
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.withAlphaComponent(0.15).cgColor

        // With choices it's Twinkle asking, not the page, and looks it.
        let big = choices != nil
        if big {
            let background = NSBox(frame: bounds)
            background.boxType = .custom
            background.borderWidth = 0
            background.fillColor = .windowBackgroundColor
            background.autoresizingMask = [.width, .height]
            addSubview(background)
        }

        let panel = NSVisualEffectView()
        panel.material = .popover
        panel.blendingMode = .withinWindow
        panel.state = .active
        panel.wantsLayer = true
        panel.layer?.cornerRadius = 12
        panel.layer?.borderWidth = 1
        panel.layer?.borderColor = NSColor.separatorColor.cgColor

        let heading = big ? NSTextField(wrappingLabelWithString: title) : NSTextField(labelWithString: title)
        heading.font = .boldSystemFont(ofSize: NSFont.systemFontSize * (big ? 3 : 1))
        heading.isSelectable = false
        if !big { heading.lineBreakMode = .byTruncatingMiddle }
        var rows: [NSView] = [heading]
        if let message, !message.isEmpty {
            let text = NSTextField(wrappingLabelWithString: message)
            text.isSelectable = !big
            text.maximumNumberOfLines = 20
            if big {
                text.font = UI.font
            } else {
                text.lineBreakMode = .byTruncatingTail
                text.cell?.truncatesLastVisibleLine = true
            }
            rows.append(text)
        }
        for (i, field) in fields.enumerated() {
            // Return answers through the delegate, not the field's action,
            // which also fires when the field loses focus to another tab.
            field.delegate = self
            if i + 1 < fields.count { field.nextKeyView = fields[i + 1] }
            rows.append(field)
        }

        if let choices {
            choices.onPick = { [weak self] in self?.finish(true) }
            rows.append(choices.scrolling())
        }

        func button(_ title: String, _ action: Selector) -> NSButton {
            let button = NSButton(title: title, target: self, action: action)
            if big {
                button.controlSize = .large
                button.font = UI.font
            }
            return button
        }
        let okButton = button(ok, #selector(okPressed))
        okButton.keyEquivalent = "\r"
        var buttons: [NSView] = [NSView()]
        if let cancel {
            let cancelButton = button(cancel, #selector(cancelPressed))
            cancelButton.keyEquivalent = "\u{1b}"
            buttons.append(cancelButton)
        }
        buttons.append(okButton)
        let buttonRow = NSStackView(views: buttons)
        buttonRow.orientation = .horizontal
        rows.append(buttonRow)

        let stack = NSStackView(views: rows)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = big ? 16 : 10
        stack.setCustomSpacing(big ? 24 : 16, after: rows[rows.count - 2])
        for row in rows.dropFirst() where row !== buttonRow {
            row.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        buttonRow.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        heading.widthAnchor.constraint(lessThanOrEqualTo: stack.widthAnchor).isActive = true

        stack.translatesAutoresizingMaskIntoConstraints = false
        panel.translatesAutoresizingMaskIntoConstraints = false
        panel.addSubview(stack)
        addSubview(panel)
        let width = panel.widthAnchor.constraint(equalToConstant: big ? 640 : 380)
        width.priority = .defaultHigh
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: panel.topAnchor, constant: 18),
            stack.bottomAnchor.constraint(equalTo: panel.bottomAnchor, constant: -16),
            stack.leadingAnchor.constraint(equalTo: panel.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: panel.trailingAnchor, constant: -20),
            width,
            panel.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, constant: -32),
            panel.centerXAnchor.constraint(equalTo: centerXAnchor),
            panel.topAnchor.constraint(equalTo: topAnchor, constant: 48),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    /// Answers it as Cancel (OK for a plain alert): for a tab that closes
    /// or unloads with it still up.
    func dismiss() { finish(false) }

    /// AppleScript's answer: OK or Cancel, and the text for a prompt.
    func answer(_ ok: Bool, text: String?) {
        if let text, let field = fields.first { field.stringValue = text }
        finish(ok)
    }

    @objc private func okPressed() { finish(true) }
    @objc private func cancelPressed() { finish(false) }

    private func finish(_ ok: Bool) {
        guard let done else { return }
        self.done = nil
        onFinish?()
        done(ok)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)): finish(true)
        case #selector(NSResponder.cancelOperation(_:)): finish(false)
        default: return false
        }
        return true
    }

    // It covers the page: clicks, scrolls and keys stop here.
    override var acceptsFirstResponder: Bool { true }
    override func mouseDown(with event: NSEvent) { window?.makeFirstResponder(focus ?? self) }
    override func rightMouseDown(with event: NSEvent) {}
    override func otherMouseDown(with event: NSEvent) {}
    override func scrollWheel(with event: NSEvent) {}
    override func cancelOperation(_ sender: Any?) { finish(false) }
    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 36, 76: finish(true)  // Return, Enter
        case 53: finish(false)     // Escape
        default: super.keyDown(with: event)
        }
    }
}
