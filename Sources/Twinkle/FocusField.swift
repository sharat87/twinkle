import WebKit

/// Focus First Field (⇧⌘I), like Vimium's `gi`: back to the text field you
/// last typed in on this page if it's still there and showing, else the
/// first text field on screen, else the first one on the page (scrolled to).
/// The caret goes to the end of what's in it.
///
/// Runs in Twinkle's own script world, out of the page's sight.
@MainActor
enum FocusField {
    static func install(_ controller: WKUserContentController) {
        controller.addUserScript(WKUserScript(source: trackScript, injectionTime: .atDocumentStart,
                                              forMainFrameOnly: true, in: .defaultClient))
    }

    static func focus(in webView: WKWebView) {
        webView.evaluateJavaScript(focusScript, in: nil, in: .defaultClient) { result in
            if (try? result.get()) as? Bool != true { NSSound.beep() }
        }
    }

    private static let isField = """
    const twinkleIsField = el => {
      if (!el || el.disabled || el.readOnly) return false;
      if (el.isContentEditable || el.tagName === 'TEXTAREA') return true;
      if (el.tagName !== 'INPUT') return false;
      const notText = ['hidden', 'submit', 'button', 'reset', 'checkbox', 'radio', 'file', 'image', 'color', 'range'];
      return !notText.includes((el.type || '').toLowerCase());
    };
    """

    private static let trackScript = """
    (() => {
      \(isField)
      document.addEventListener('focusin', e => {
        const el = e.composedPath()[0];
        if (twinkleIsField(el)) window.__twinkleLastField = new WeakRef(el);
      }, true);
    })();
    """

    private static let focusScript = """
    (() => {
      \(isField)
      const shown = el => el.isConnected && (!el.checkVisibility
        || el.checkVisibility({ checkOpacity: true, checkVisibilityCSS: true }))
        && el.getBoundingClientRect().width >= 2 && el.getBoundingClientRect().height >= 2;
      const onScreen = el => {
        const r = el.getBoundingClientRect();
        return r.bottom > 0 && r.right > 0 && r.top < innerHeight && r.left < innerWidth;
      };
      const fields = [];
      const walk = root => {
        for (const el of root.querySelectorAll('input, textarea, [contenteditable]')) {
          if (twinkleIsField(el) && shown(el)) fields.push(el);
        }
        for (const el of root.querySelectorAll('*')) if (el.shadowRoot) walk(el.shadowRoot);
      };
      walk(document);
      const last = window.__twinkleLastField?.deref();
      const el = (last && twinkleIsField(last) && shown(last)) ? last
        : fields.find(onScreen) || fields[0];
      if (!el) return false;
      if (!onScreen(el)) el.scrollIntoView({ block: 'center' });
      el.focus({ preventScroll: true });
      try {
        if (el.isContentEditable) {
          const range = document.createRange();
          range.selectNodeContents(el);
          range.collapse(false);
          const sel = getSelection();
          sel.removeAllRanges();
          sel.addRange(range);
        } else if (typeof el.value === 'string') {
          el.setSelectionRange(el.value.length, el.value.length);
        }
      } catch (e) {}
      return true;
    })()
    """
}
