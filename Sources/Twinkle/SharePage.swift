import AppKit
import CoreImage.CIFilterBuiltins

/// File › Share… (macOS's share sheet: AirDrop, Messages, Notes…) and
/// File › Show QR Code, to open the page on a phone with its camera. Both
/// hang off the address field.
extension BrowserWindowController {
    @objc func sharePage(_ sender: Any?) {
        guard let url = current?.url else { return }
        let picker = NSSharingServicePicker(items: [url])
        picker.show(relativeTo: addressField.bounds, of: addressField, preferredEdge: .minY)
    }

    @objc func showQRCode(_ sender: Any?) {
        guard let url = current?.url, let image = QRCode.image(for: url.absoluteString, size: 260) else {
            return NSSound.beep()
        }
        let imageView = NSImageView(image: image)
        imageView.imageScaling = .scaleNone
        let label = NSTextField(wrappingLabelWithString: url.absoluteString)
        label.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        label.textColor = .secondaryLabelColor
        label.alignment = .center
        label.maximumNumberOfLines = 3
        label.lineBreakMode = .byTruncatingMiddle
        label.preferredMaxLayoutWidth = image.size.width
        let stack = NSStackView(views: [imageView, label])
        stack.orientation = .vertical
        stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 16, left: 16, bottom: 14, right: 16)
        let content = NSViewController()
        content.view = stack
        let popover = NSPopover()
        popover.behavior = .transient   // any click elsewhere, or Escape, puts it away
        popover.contentViewController = content
        popover.show(relativeTo: addressField.bounds, of: addressField, preferredEdge: .minY)
    }
}

enum QRCode {
    /// Black on white whatever the appearance (phone cameras want that), with
    /// sharp modules scaled up to about `size` points.
    static func image(for text: String, size: CGFloat) -> NSImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        // The filter's own quiet zone is a module wide; phones like more.
        let modules = output.extent.width
        let scale = max(1, (size / (modules + 4)).rounded(.down))
        let scaled = output.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let margin = 2 * scale
        let side = scaled.extent.width + 2 * margin
        let padded = scaled.transformed(by: CGAffineTransform(translationX: margin, y: margin))
            .composited(over: CIImage(color: .white).cropped(to: CGRect(x: 0, y: 0, width: side, height: side)))
        guard let cg = CIContext().createCGImage(padded, from: CGRect(x: 0, y: 0, width: side, height: side)) else {
            return nil
        }
        return NSImage(cgImage: cg, size: NSSize(width: side, height: side))
    }
}
