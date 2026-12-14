import AppKit
import WebKit

/// Draws coloured tick marks over the trailing edge of the page (the scrollbar
/// track) showing where find-in-page matches sit vertically in the document,
/// with a distinct mark for the current match.
///
/// The page is scanned in Twinkle's isolated script world (`.defaultClient`),
/// out of the page's sight; the marks are a click-through native overlay so
/// dragging or hovering the scrollbar works untouched.
@MainActor
enum FindMarkers {
    struct Result {
        /// Normalized vertical positions in `0...1` (top to bottom of document).
        let matches: [CGFloat]
        /// Normalized vertical position of the currently selected match, if any.
        let active: CGFloat?
    }

    static func collect(query: String, in webView: WKWebView, completion: @escaping (Result) -> Void) {
        guard !query.isEmpty else {
            completion(Result(matches: [], active: nil))
            return
        }
        webView.callAsyncJavaScript(
            collectScript,
            arguments: ["query": query],
            in: nil,
            in: .defaultClient
        ) { result in
            guard let dict = (try? result.get()) as? [String: Any] else {
                completion(Result(matches: [], active: nil))
                return
            }
            let rawMatches = (dict["matches"] as? [Double]) ?? []
            let matches = rawMatches.map { CGFloat(min(1, max(0, $0))) }
            let active = (dict["active"] as? Double).map { CGFloat(min(1, max(0, $0))) }
            completion(Result(matches: matches, active: active))
        }
    }

    /// Scans visible text nodes (including open shadow roots and same-origin
    /// frames) for case-insensitive matches of `query`, returning their vertical
    /// fractions in the document plus the active selection's fraction.
    private static let collectScript = """
    if (!query) return { matches: [], active: null };
    const docEl = document.documentElement;
    const body = document.body;
    const docHeight = Math.max(
      docEl ? docEl.scrollHeight : 0,
      body ? body.scrollHeight : 0,
      window.innerHeight || 1
    );
    const scrollY = window.scrollY || (docEl ? docEl.scrollTop : 0) || 0;
    const toFraction = (viewportY, offsetY) =>
      Math.min(1, Math.max(0, (viewportY + offsetY) / docHeight));

    const findActive = (win, offsetY) => {
      try {
        const sel = win.getSelection();
        if (sel && sel.rangeCount > 0 && !sel.isCollapsed) {
          const r = sel.getRangeAt(0).getBoundingClientRect();
          if (r.width > 0 || r.height > 0) {
            return toFraction(r.top + r.height / 2, offsetY);
          }
        }
      } catch (e) {}
      return null;
    };

    const escaped = query.replace(/[.*+?^${}()|[\\]\\\\]/g, '\\\\$&').replace(/\\s+/g, '\\\\s+');
    const re = new RegExp(escaped, 'gi');
    const skipTags = new Set(['SCRIPT', 'STYLE', 'NOSCRIPT', 'TEMPLATE', 'HEAD', 'TITLE']);
    const MAX = 1500;
    const matches = [];
    let active = findActive(window, scrollY);

    const walkDoc = (doc, offsetY) => {
      if (!doc || !doc.body) return;
      const range = doc.createRange();
      const walkRoot = (root) => {
        const walker = doc.createTreeWalker(root, NodeFilter.SHOW_TEXT);
        let node;
        while ((node = walker.nextNode())) {
          if (matches.length >= MAX) return;
          const parent = node.parentElement;
          if (!parent || skipTags.has(parent.tagName)) continue;
          const text = node.nodeValue;
          if (!text) continue;
          re.lastIndex = 0;
          let m;
          let checkedVis = false;
          while ((m = re.exec(text)) !== null) {
            if (matches.length >= MAX) return;
            if (!checkedVis) {
              checkedVis = true;
              if (parent.checkVisibility && !parent.checkVisibility({ checkVisibilityCSS: true })) break;
            }
            if (m[0].length === 0) { re.lastIndex++; continue; }
            range.setStart(node, m.index);
            range.setEnd(node, m.index + m[0].length);
            const r = range.getBoundingClientRect();
            if (r.width === 0 && r.height === 0) continue;
            matches.push(toFraction(r.top + r.height / 2, offsetY));
          }
        }
        for (const el of root.querySelectorAll('*')) {
          if (matches.length >= MAX) return;
          if (el.shadowRoot) walkRoot(el.shadowRoot);
          if (el.tagName === 'IFRAME' || el.tagName === 'FRAME') {
            let frameDoc = null;
            try { frameDoc = el.contentDocument; } catch (e) {}
            if (!frameDoc) continue;
            const fr = el.getBoundingClientRect();
            const frameOffsetY = offsetY + fr.top + el.clientTop;
            if (active === null && el.contentWindow) {
              active = findActive(el.contentWindow, frameOffsetY);
            }
            walkDoc(frameDoc, frameOffsetY);
          }
        }
      };
      walkRoot(doc.body);
    };

    walkDoc(document, scrollY);
    matches.sort((a, b) => a - b);
    return { matches, active };
    """
}

/// Transparent click-through overlay pinned to the trailing edge of the page
/// area, rendering horizontal tick bars for find matches on top of the
/// scrollbar track.
final class FindMarkersView: NSView {
    static let trackWidth: CGFloat = NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy)

    private var matches: [CGFloat] = []
    private var active: CGFloat?

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func update(matches: [CGFloat], active: CGFloat?) {
        self.matches = matches
        self.active = active
        isHidden = matches.isEmpty && active == nil
        needsDisplay = true
    }

    func clear() {
        guard !matches.isEmpty || active != nil || !isHidden else { return }
        matches = []
        active = nil
        isHidden = true
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let inset: CGFloat = 3
        let trackHeight = bounds.height - inset * 2
        guard trackHeight > 0 else { return }

        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let matchFill = isDark
            ? NSColor(srgbRed: 0.98, green: 0.77, blue: 0.18, alpha: 0.92)
            : NSColor(srgbRed: 0.94, green: 0.67, blue: 0.05, alpha: 0.92)
        let activeFill = isDark
            ? NSColor(srgbRed: 1.0, green: 0.45, blue: 0.15, alpha: 1.0)
            : NSColor(srgbRed: 0.92, green: 0.32, blue: 0.06, alpha: 1.0)

        let tickHeight: CGFloat = 2.5
        let tickInsetX: CGFloat = 2
        let tickWidth = max(4, bounds.width - tickInsetX * 2)

        matchFill.setFill()
        var lastY: CGFloat = -.greatestFiniteMagnitude
        for fraction in matches {
            let y = (inset + fraction * trackHeight - tickHeight / 2).rounded(.toNearestOrAwayFromZero)
            if y - lastY < 1.5 { continue }
            lastY = y
            let rect = NSRect(x: tickInsetX, y: y, width: tickWidth, height: tickHeight)
            NSBezierPath(roundedRect: rect, xRadius: 0.75, yRadius: 0.75).fill()
        }

        if let active {
            let activeHeight: CGFloat = 3.5
            let activeInsetX: CGFloat = 1
            let activeWidth = max(6, bounds.width - activeInsetX * 2)
            let y = (inset + active * trackHeight - activeHeight / 2).rounded(.toNearestOrAwayFromZero)
            let rect = NSRect(x: activeInsetX, y: y, width: activeWidth, height: activeHeight)
            activeFill.setFill()
            NSBezierPath(roundedRect: rect, xRadius: 1, yRadius: 1).fill()
        }
    }
}
