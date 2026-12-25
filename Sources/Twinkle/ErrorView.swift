import AppKit

/// Tab-owned content. Recovery actions never come from a web document.
@MainActor
final class ErrorView: NSView {
    private final class TopAlignedClip: NSClipView {
        override var isFlipped: Bool { true }
    }

    enum Recovery {
        case grantFolder, openOnce, proceed, loadHTTP(URL)

        var title: String {
            switch self {
            case .grantFolder: "Grant explicit access to folder"
            case .openOnce: "Open Once"
            case .proceed: "Proceed anyway"
            case .loadHTTP: "Load over HTTP"
            }
        }
    }

    let heading: String
    let url: URL?
    let recovery: Recovery?
    let text: String
    var onRecover: (() -> Void)?
    override var acceptsFirstResponder: Bool { true }

    private let scroll = NSScrollView()

    override func draw(_ dirtyRect: NSRect) {
        NSColor.textBackgroundColor.setFill()
        // AppKit's dirty rect can extend above the page into the address bar.
        dirtyRect.intersection(bounds).fill()
    }

    override func resizeSubviews(withOldSize oldSize: NSSize) {
        // Start near the URL so a small screenshot captures both it and
        // the error. Keep this margin out of the window's size constraints.
        let inset = min(172, (bounds.width * 0.17).rounded())
        scroll.frame = NSRect(x: inset, y: 0, width: bounds.width - inset, height: bounds.height)
    }

    init(heading: String, detail: String, url: URL?, recovery: Recovery? = nil) {
        self.heading = heading
        self.url = url
        self.recovery = recovery
        let address = url?.absoluteString ?? ""
        text = [heading, detail, address].filter { !$0.isEmpty }.joined(separator: "\n")
        super.init(frame: .zero)

        scroll.contentView = TopAlignedClip()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.backgroundColor = .textBackgroundColor
        addSubview(scroll)

        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 10, left: 0, bottom: 16, right: 16)
        stack.translatesAutoresizingMaskIntoConstraints = false
        scroll.documentView = stack
        let clip = scroll.contentView
        let bodyFont = NSFont.systemFont(ofSize: 18)
        // Limit the text column without imposing its maximum width on the window.
        let padding = stack.edgeInsets.left + stack.edgeInsets.right
        let columnWidth = stack.widthAnchor.constraint(equalTo: clip.widthAnchor)
        columnWidth.priority = .defaultLow
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: clip.topAnchor),
            stack.leadingAnchor.constraint(equalTo: clip.leadingAnchor),
            stack.widthAnchor.constraint(lessThanOrEqualTo: clip.widthAnchor),
            stack.widthAnchor.constraint(lessThanOrEqualToConstant: 34 * bodyFont.pointSize + padding),
            columnWidth,
        ])

        let paragraph = NSMutableParagraphStyle()
        paragraph.minimumLineHeight = 1.5 * bodyFont.pointSize
        for (index, line) in [heading, detail, address].enumerated() where !line.isEmpty {
            let label = NSTextField(wrappingLabelWithString: line)
            label.isSelectable = true
            // Match the field editor's background so selection doesn't change text contrast.
            label.drawsBackground = true
            label.backgroundColor = .textBackgroundColor
            label.lineBreakMode = .byWordWrapping
            if index == 0 {
                label.font = .systemFont(ofSize: 24, weight: .semibold)
            } else {
                // Selection uses AppKit's field editor. Keep the attributed
                // font and line height there too, or the text reflows on click.
                label.allowsEditingTextAttributes = true
                label.attributedStringValue = NSAttributedString(string: line, attributes: [
                    .font: bodyFont,
                    // Resolved as it's drawn: withAlphaComponent on its own
                    // fixes the colour of the appearance when it's made, so
                    // the text stayed black when the Mac turned dark.
                    .foregroundColor: NSColor(name: nil) { _ in NSColor.textColor.withAlphaComponent(0.7) },
                    .paragraphStyle: paragraph,
                ])
            }
            label.setContentCompressionResistancePriority(.required, for: .vertical)
            stack.addArrangedSubview(label)
            if index == 1 { stack.setCustomSpacing(4, after: label) }
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            label.setContentHuggingPriority(.init(200), for: .horizontal)
            label.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -padding).isActive = true
        }

        if let last = stack.arrangedSubviews.last { stack.setCustomSpacing(14, after: last) }
        let buttons = NSStackView()
        func addButton(_ title: String, action: Selector) {
            let button = NSButton(title: title, target: self, action: action)
            button.controlSize = .large
            button.font = bodyFont
            buttons.addArrangedSubview(button)
        }
        if let recovery {
            addButton(recovery.title, action: #selector(recover))
        }
        addButton("Copy", action: #selector(copyError(_:)))
        stack.addArrangedSubview(buttons)
    }

    required init?(coder: NSCoder) { fatalError() }

    @objc private func recover() { onRecover?() }

    @objc private func copyError(_ sender: NSButton) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        sender.title = "Copied"
    }

    static func failed(error: NSError, url: URL?, allowProceed: Bool = false) -> ErrorView {
        if error.domain == "WebKitErrorDomain", error.code == 104 {
            return ErrorView(heading: "Blocked by the ad blocker",
                             detail: "This address is on one of your filter lists. Tools › Turn Off Ad Blocking for This Site always lets it through.",
                             url: url, recovery: url == nil ? nil : .openOnce)
        }
        return ErrorView(heading: "Can't open this page", detail: error.localizedDescription,
                         url: url, recovery: allowProceed ? .proceed : nil)
    }

    static func fileUnavailable(url: URL, canGrant: Bool, scriptable: Bool) -> ErrorView {
        let reason = scriptable
            ? "Containers open to AppleScript can't open local files."
            : "Twinkle needs permission to read files outside its sandbox."
        return ErrorView(heading: "Can't open this file",
                         detail: reason + " Serve this page with a small static server, then open its http://localhost address in Twinkle.",
                         url: url, recovery: canGrant ? .grantFolder : nil)
    }
}
