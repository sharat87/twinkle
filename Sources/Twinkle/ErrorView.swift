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

    init(heading: String, detail: String, url: URL?, recovery: Recovery? = nil) {
        self.heading = heading
        self.url = url
        self.recovery = recovery
        let address = url?.absoluteString ?? ""
        text = [heading, detail, address].filter { !$0.isEmpty }.joined(separator: "\n")
        super.init(frame: .zero)

        let scroll = NSScrollView()
        scroll.contentView = TopAlignedClip()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.backgroundColor = .textBackgroundColor
        scroll.translatesAutoresizingMaskIntoConstraints = false
        addSubview(scroll)

        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 24, left: 24, bottom: 24, right: 24)
        stack.translatesAutoresizingMaskIntoConstraints = false
        scroll.documentView = stack
        let clip = scroll.contentView
        // Limit the text column without imposing its maximum width on the window.
        let padding = stack.edgeInsets.left + stack.edgeInsets.right
        let columnWidth = stack.widthAnchor.constraint(equalTo: clip.widthAnchor)
        columnWidth.priority = .defaultLow
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: topAnchor),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: clip.topAnchor),
            stack.leadingAnchor.constraint(equalTo: clip.leadingAnchor),
            stack.widthAnchor.constraint(lessThanOrEqualTo: clip.widthAnchor),
            stack.widthAnchor.constraint(lessThanOrEqualToConstant: 560 + padding),
            columnWidth,
        ])

        for (index, line) in [heading, detail, address].enumerated() where !line.isEmpty {
            let label = NSTextField(wrappingLabelWithString: line)
            label.isSelectable = true
            label.lineBreakMode = .byWordWrapping
            label.font = index == 0 ? .boldSystemFont(ofSize: 20) : .systemFont(ofSize: 14)
            label.textColor = index == 0 ? .labelColor : .secondaryLabelColor
            label.setContentCompressionResistancePriority(.required, for: .vertical)
            stack.addArrangedSubview(label)
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            label.setContentHuggingPriority(.init(200), for: .horizontal)
            label.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -padding).isActive = true
        }

        let buttons = NSStackView()
        if let recovery {
            buttons.addArrangedSubview(NSButton(title: recovery.title, target: self, action: #selector(recover)))
        }
        buttons.addArrangedSubview(NSButton(title: "Copy", target: self, action: #selector(copyError(_:))))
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
