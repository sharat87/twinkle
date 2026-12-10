import AppKit

/// A short list to pick one row from, for a `PageDialog`, all from the
/// keyboard: ↑/↓ or Tab/⇧Tab moves, typing a name finds it, Return picks,
/// and 0–9 pick the first ten straight away. A double-click picks too.
@MainActor
final class ChoiceList: NSTableView, NSTableViewDataSource, NSTableViewDelegate {
    struct Choice {
        let title: String
        let image: NSImage?
        var badge: NSImage? = nil
        var badgeToolTip: String? = nil
    }

    private var choices: [Choice]
    /// The selected row was picked.
    var onPick: (() -> Void)?

    init(_ choices: [Choice]) {
        self.choices = choices
        super.init(frame: .zero)
        let column = NSTableColumn(identifier: .init("choice"))
        column.resizingMask = .autoresizingMask
        addTableColumn(column)
        headerView = nil
        style = .fullWidth
        backgroundColor = .clear
        rowHeight = 38
        intercellSpacing = .zero
        allowsEmptySelection = false
        dataSource = self
        delegate = self
        target = self
        doubleAction = #selector(doubleClicked)
        reloadData()
        selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
    }

    required init?(coder: NSCoder) { fatalError() }

    /// Updates a row's trailing badge without disturbing selection or focus.
    func setBadge(_ image: NSImage?, toolTip: String? = nil, at row: Int) {
        guard choices.indices.contains(row) else { return }
        choices[row].badge = image
        choices[row].badgeToolTip = toolTip
        reloadData(forRowIndexes: IndexSet(integer: row), columnIndexes: IndexSet(integer: 0))
    }

    /// Itself in a scroll view as tall as its rows, ten at most.
    func scrolling() -> NSScrollView {
        let scroll = NSScrollView()
        scroll.documentView = self
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = choices.count > 10
        scroll.automaticallyAdjustsContentInsets = false
        scroll.heightAnchor.constraint(equalToConstant: CGFloat(min(choices.count, 10)) * rowHeight).isActive = true
        return scroll
    }

    @objc private func doubleClicked() {
        if clickedRow >= 0 { onPick?() }
    }

    private func move(by step: Int) {
        show((selectedRow + step + choices.count) % choices.count)
    }

    private func show(_ row: Int) {
        selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        scrollRowToVisible(row)
    }

    override func keyDown(with event: NSEvent) {
        let plain = event.modifierFlags.isDisjoint(with: [.command, .control, .option])
        switch event.keyCode {
        case 48 where plain: move(by: event.modifierFlags.contains(.shift) ? -1 : 1)
        case 125 where plain, 126 where plain: super.keyDown(with: event)  // ↓ ↑
        // A key still held from the app that opened this answers nothing.
        case _ where event.isARepeat: break
        default:
            if plain, let digit = event.characters.flatMap(Int.init), choices.indices.contains(digit), digit < 10 {
                show(digit)
                onPick?()
            } else {
                super.keyDown(with: event)
            }
        }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { choices.count }

    func tableView(_ tableView: NSTableView, typeSelectStringFor tableColumn: NSTableColumn?, row: Int) -> String? {
        choices[row].title
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { ChoiceRowView() }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let choice = choices[row]
        let cell = ChoiceCellView()
        let image = NSImageView()
        image.image = choice.image
        let title = NSTextField(labelWithString: choice.title)
        title.font = UI.font
        title.lineBreakMode = .byTruncatingTail
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let key = NSTextField(labelWithString: row < 10 ? String(row) : "")
        key.textColor = .secondaryLabelColor
        key.font = .monospacedDigitSystemFont(ofSize: UI.textSize, weight: .regular)
        key.setContentHuggingPriority(.required, for: .horizontal)
        key.setContentCompressionResistancePriority(.required, for: .horizontal)
        for view in [image, title, key] {
            view.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(view)
            view.centerYAnchor.constraint(equalTo: cell.centerYAnchor).isActive = true
        }
        cell.textField = title
        cell.imageView = image
        NSLayoutConstraint.activate([
            image.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 8),
            image.widthAnchor.constraint(equalToConstant: 14),
            title.leadingAnchor.constraint(equalTo: image.trailingAnchor, constant: 8),
            key.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -8),
        ])
        if let badgeImage = choice.badge {
            let badge = NSImageView()
            badge.image = badgeImage
            badge.toolTip = choice.badgeToolTip
            badge.translatesAutoresizingMaskIntoConstraints = false
            badge.setContentHuggingPriority(.required, for: .horizontal)
            badge.setContentCompressionResistancePriority(.required, for: .horizontal)
            cell.addSubview(badge)
            cell.badgeView = badge
            NSLayoutConstraint.activate([
                badge.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                badge.leadingAnchor.constraint(greaterThanOrEqualTo: title.trailingAnchor, constant: 8),
                key.leadingAnchor.constraint(equalTo: badge.trailingAnchor, constant: 10),
            ])
        } else {
            key.leadingAnchor.constraint(greaterThanOrEqualTo: title.trailingAnchor, constant: 8).isActive = true
        }
        return cell
    }
}

/// Adapts the subtle badge tint when the row is highlighted.
private final class ChoiceCellView: NSTableCellView {
    weak var badgeView: NSImageView? {
        didSet { updateBadgeTint() }
    }

    override var backgroundStyle: NSView.BackgroundStyle {
        didSet { updateBadgeTint() }
    }

    private func updateBadgeTint() {
        badgeView?.contentTintColor = backgroundStyle == .emphasized
            ? .alternateSelectedControlTextColor.withAlphaComponent(0.8)
            : .secondaryLabelColor
    }
}

/// Keeps the selection in the accent colour while the window is inactive,
/// like the tab list.
private final class ChoiceRowView: NSTableRowView {
    override var isEmphasized: Bool {
        get { true }
        set {}
    }
}
