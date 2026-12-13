/// What agents get: `twinkle`, the helpers in Twinkle's own script world
/// (ScriptFrames.world) that every `do JavaScript` there starts with, and
/// the `agent guide` text. The page shares its DOM with that world but
/// none of its JavaScript, so it can't see the helpers or the numbers they
/// give elements, nor change the built-ins they use.
enum AgentHelpers {
    /// Defines `twinkle` once per page (or frame); every `do JavaScript` in
    /// Twinkle's world starts with it.
    static let prelude = #"""
    globalThis.twinkle ??= (() => {
      const refs = new Map(), ids = new WeakMap(), seen = new WeakSet();
      let next = 1, snapshots = 0, shown = [], said = new Set();
      const ROLES = new Set(['button', 'link', 'checkbox', 'radio', 'tab', 'menuitem', 'menuitemcheckbox', 'menuitemradio',
        'option', 'switch', 'combobox', 'textbox', 'searchbox', 'slider', 'spinbutton', 'treeitem', 'listbox']);
      const SKIP = new Set(['script', 'style', 'noscript', 'template', 'head', 'meta', 'link', 'svg', 'canvas', 'video', 'audio']);
      const FIELDS = new Set(['textbox', 'searchbox', 'combobox', 'listbox', 'slider', 'spinbutton']);
      const clean = s => (s || '').replace(/\s+/g, ' ').trim();
      const cut = (s, n) => s.length > n ? s.slice(0, n - 1) + '…' : s;
      const visible = el => el.checkVisibility({ checkOpacity: true, checkVisibilityCSS: true, opacityProperty: true, visibilityProperty: true });
      // What the page hides from screen readers: as in the accessibility
      // tree, left out. Pages mark decoration so, like a price split into
      // styled pieces whose readable copy is only for screen readers.
      const ariaHidden = el => el.getAttribute('aria-hidden') === 'true';
      // In the accessibility tree: screen readers read text that's
      // transparent or squeezed to nothing (a price's readable copy), but
      // not what isn't displayed or is hidden.
      const present = el => el.checkVisibility({ checkVisibilityCSS: true, visibilityProperty: true });
      // The element's text as a screen reader has it: what shows, and what's
      // there only for screen readers, without what's hidden from them.
      const shownText = root => {
        let out = '';
        const walk = node => {
          for (const kid of node.shadowRoot ? node.shadowRoot.childNodes : node.childNodes) {
            if (kid.nodeType === 3) out += kid.data;
            else if (kid.nodeType === 1 && !SKIP.has(kid.localName) && !ariaHidden(kid) && present(kid)) {
              const block = !getComputedStyle(kid).display.startsWith('inline');
              if (block) out += ' ';
              walk(kid);
              if (block) out += ' ';
            }
          }
        };
        walk(root);
        return clean(out);
      };

      const role = el => {
        const r = el.getAttribute('role');
        if (r && ROLES.has(r)) return r;
        switch (el.localName) {
          case 'a': return el.hasAttribute('href') ? 'link' : null;
          case 'button': case 'summary': return 'button';
          case 'select': return el.multiple ? 'listbox' : 'combobox';
          case 'textarea': return 'textbox';
          case 'input': {
            const t = (el.type || 'text').toLowerCase();
            if (t === 'hidden') return null;
            if (['button', 'submit', 'reset', 'image'].includes(t)) return 'button';
            if (t === 'checkbox' || t === 'radio' || t === 'file') return t;
            if (t === 'range') return 'slider';
            if (t === 'search') return 'searchbox';
            return 'textbox';
          }
        }
        if (el.isContentEditable && !el.parentElement?.isContentEditable) return 'textbox';
        if (el.hasAttribute('onclick') || el.getAttribute('tabindex') >= 0 && el.hasAttribute('tabindex')) return 'clickable';
        return null;
      };

      const byIDs = (el, attr) => clean((el.getAttribute(attr) || '').split(/\s+/)
        .map(id => id && el.getRootNode().getElementById?.(id)?.textContent).filter(Boolean).join(' '));

      const name = (el, r) => {
        let n = byIDs(el, 'aria-labelledby') || clean(el.getAttribute('aria-label'));
        if (n) return n;
        if (el.labels?.length) n = clean([...el.labels].map(l => l.innerText).join(' '));
        if (n) return n;
        const tag = el.localName, type = (el.type || '').toLowerCase();
        if (tag === 'input' && ['button', 'submit', 'reset'].includes(type)) return clean(el.value);
        if (tag === 'input' && type === 'image') return clean(el.alt);
        if (!FIELDS.has(r)) {
          n = shownText(el);
          if (!n) n = clean([...el.querySelectorAll('img[alt], svg[aria-label]')].map(i => i.alt || i.getAttribute('aria-label')).join(' '));
        }
        return n || clean(el.getAttribute('title') || el.getAttribute('placeholder') || '');
      };

      const state = (el, r) => {
        const s = [];
        if (el.localName === 'select') {
          s.push('value=' + JSON.stringify(cut(clean([...el.selectedOptions].map(o => o.text).join(', ')), 60)), `${el.options.length} options`);
        } else if (FIELDS.has(r)) {
          const v = el.isContentEditable ? el.innerText : el.value;
          if (v) s.push(el.type === 'password' ? 'value=•••' : 'value=' + JSON.stringify(cut(clean(v), 80)));
        }
        if (el.checked || el.getAttribute('aria-checked') === 'true') s.push('checked');
        if (el.disabled || el.getAttribute('aria-disabled') === 'true') s.push('disabled');
        const ex = el.getAttribute('aria-expanded');
        if (ex) s.push(ex === 'true' ? 'expanded' : 'collapsed');
        if (el.getAttribute('aria-selected') === 'true') s.push('selected');
        if (document.activeElement === el) s.push('focused');
        if (el.localName === 'a' && el.target && el.target !== '_self') s.push('new tab');
        return s;
      };

      const ref = el => {
        let n = ids.get(el);
        if (!n) { n = next++; ids.set(el, n); refs.set(n, new WeakRef(el)); }
        return n;
      };

      function snapshot({ all = false } = {}) {
        const lines = [], vh = innerHeight, now = [];
        let text = '', below = 0;
        // Where each link address was listed, to list it once per stretch.
        const links = new Map();
        // Text, unless it just said the same (a row of cards' "FREE delivery").
        // A `*` before text that wasn't in the last snapshot, like "1 in cart".
        const words = new Set();
        const say = t => {
          if (!t || lines.slice(-4).some(l => l === t || l === '* ' + t)) return;
          words.add(t);
          lines.push(snapshots > 0 && !said.has(t) ? '* ' + t : t);
        };
        const flush = () => { say(cut(clean(text), 300)); text = ''; };
        // Near the screen: half a screen above to half below, and not far
        // off to the side (a carousel's hidden cards).
        const near = rect => (all || rect.bottom > -vh * 0.5 && rect.top < vh * 1.5)
          && rect.right > -innerWidth * 0.5 && rect.left < innerWidth * 1.5;

        const CONTROLS = 'a[href], button, input:not([type=hidden]), select, textarea, summary, [role=button], [role=link], [role=checkbox], [role=radio], [role=tab], [role=menuitem], [role=option], [role=switch], [role=combobox], [role=textbox]';
        const children = (node, withText, inside = false) => {
          const kids = node.localName === 'slot' ? node.assignedNodes({ flatten: true })
            : node.shadowRoot ? node.shadowRoot.childNodes : node.childNodes;
          for (const kid of kids) {
            if (kid.nodeType === 3) { if (withText) text += kid.data; }
            else if (kid.nodeType === 1) visit(kid, withText, inside);
          }
        };

        // `inside`: within something already listed, so a wrapper that only
        // looks clickable isn't listed again.
        function visit(el, withText, inside = false) {
          if (SKIP.has(el.localName) || ariaHidden(el) || !present(el)) return;
          const style = getComputedStyle(el);
          const block = style.display !== 'contents' && !style.display.startsWith('inline');
          if (block) flush();
          let r = role(el);
          if (!r && !inside && style.cursor === 'pointer' && el.parentElement && getComputedStyle(el.parentElement).cursor !== 'pointer') r = 'clickable';
          if (r === 'clickable' && (inside || el.querySelector(CONTROLS))) r = null;
          const rect = el.getBoundingClientRect();
          if (r && rect.width > 0 && rect.height > 0 && visible(el)) {
            if (!near(rect)) { below++; return; }
            flush();
            let nm = cut(name(el, r), 120);
            // A product card links to its page from the picture, the title
            // and the price: list it once, by its best name, and keep the
            // rest's text.
            // role="link" on a span or div has no href.
            const href = r === 'link' && typeof el.href === 'string' && el.href.split('#')[0];
            const earlier = href && (links.get(href) || links.get('name:' + nm));
            if (earlier && lines.length - earlier.line <= 12) {
              if (!earlier.named && nm) {
                now.splice(now.indexOf(earlier.n), 1);
                lines[earlier.line] = '';
              } else {
                const t = shownText(el);
                if (t && t !== earlier.name) say(cut(t, 300));
                return;
              }
            }
            const n = ref(el);
            now.push(n);
            const fresh = snapshots > 0 && !seen.has(el) ? '*' : '';
            const named = !!nm;
            if (!nm && href) { const u = new URL(el.href, location.href); nm = cut((u.host === location.host ? '' : u.host) + u.pathname, 60); }
            if (href) {
              const at = { line: lines.length, n, named, name: nm };
              links.set(href, at);
              if (named) links.set('name:' + nm, at);
            }
            lines.push(`[${n}]${fresh} ${r}${nm ? ' ' + JSON.stringify(nm) : ''}${state(el, r).map(s => ' ' + s).join('')}`);
            children(el, false, true);
            return;
          }
          const level = /^h([1-6])$/.exec(el.localName)?.[1] || (el.getAttribute('role') === 'heading' && (el.getAttribute('aria-level') || 2));
          if (level && !inside) {
            if (!near(rect)) return;
            flush();
            const t = clean(el.innerText);
            if (t) lines.push('#'.repeat(+level) + ' ' + cut(t, 200));
            children(el, false, inside);
            return;
          }
          if (el.localName === 'iframe') {
            flush();
            const doc = el.contentDocument;
            if (doc?.body) visit(doc.body, withText, inside);
            else if (rect.width > 0 && near(rect)) lines.push(`(frame from ${el.src || 'another site'}: snapshot … in frame "${new URL(el.src || location.href).host}")`);
            return;
          }
          if (withText && !near(rect) && rect.height > 0 && el.childElementCount === 0) return;
          children(el, withText, inside);
          if (block) flush();
        }

        visit(document.body || document.documentElement, true);
        flush();
        for (const n of now) seen.add(refs.get(n).deref());
        snapshots++;
        shown = now;
        said = words;
        const max = Math.max(0, document.documentElement.scrollHeight - vh);
        const head = [`${document.title} — ${location.href}`,
          `Scrolled ${Math.round(scrollY)} of ${Math.round(max)} px (window ${innerWidth}×${vh}).` +
          (below ? ` ${below} more thing${below === 1 ? '' : 's'} to act on further away: scroll, or snapshot all.` : '')];
        return head.concat('', lines.filter(Boolean)).join('\n');
      }

      const el = n => {
        const e = refs.get(+n)?.deref();
        if (!e || !e.isConnected) throw new Error(`[${n}] isn't on the page${e ? ' any more' : ''}: take a new snapshot.`);
        return e;
      };
      const label = (n, e) => `[${n}] ${role(e) || e.localName} ${JSON.stringify(cut(name(e, role(e)), 60))}`;

      // Tells Twinkle what's being done, for the recording: where the element
      // is now, before it's scrolled to, and what's typed into a password
      // field, to keep that out.
      const isSecret = e => e.type === 'password' || getComputedStyle(e).webkitTextSecurity?.match(/disc|circle|square/)
        || /password|one-time-code|cc-number|cc-csc/.test(e.autocomplete || '');
      const tell = (text, e, secret) => {
        try {
          let box;
          if (e && window === window.top) {
            const r = e.getBoundingClientRect();
            const l = Math.max(0, r.left), t = Math.max(0, r.top), w = Math.min(innerWidth, r.right) - l, h = Math.min(innerHeight, r.bottom) - t;
            if (w > 0 && h > 0) box = [l / innerWidth, t / innerHeight, w / innerWidth, h / innerHeight];
          }
          webkit.messageHandlers.twinkleActs.postMessage({ text, ...(box && { box }), ...(secret && { secret }) });
        } catch (e) {}
      };

      function click(n) {
        const e = el(n);
        tell(`Clicked ${label(n, e)}`, e);
        e.scrollIntoView({ block: 'center', inline: 'center' });
        const r = e.getBoundingClientRect();
        const at = { bubbles: true, cancelable: true, composed: true, view: window, button: 0,
          clientX: r.left + r.width / 2, clientY: r.top + r.height / 2 };
        // After returning, so a click that loads another page doesn't take
        // this script's result with it.
        setTimeout(() => {
          for (const type of ['pointerover', 'pointerenter', 'mouseover', 'pointerdown', 'mousedown']) {
            e.dispatchEvent(type.startsWith('pointer') ? new PointerEvent(type, { ...at, buttons: 1, isPrimary: true })
              : new MouseEvent(type, { ...at, buttons: 1 }));
          }
          if (e.matches(':is(a, button, input, select, textarea, summary, [tabindex], [contenteditable])')) e.focus({ preventScroll: true });
          e.dispatchEvent(new PointerEvent('pointerup', { ...at, isPrimary: true }));
          e.dispatchEvent(new MouseEvent('mouseup', at));
          e.click();
        });
        return `clicked ${label(n, e)}`;
      }

      function fill(n, value) {
        const e = el(n);
        value = String(value ?? '');
        if (e.localName === 'select') return select(n, value);
        tell(isSecret(e) ? `Typed ••• in ${label(n, e)}` : `Typed ${JSON.stringify(cut(value, 200))} in ${label(n, e)}`, e, isSecret(e) && value);
        e.scrollIntoView({ block: 'center' });
        e.focus({ preventScroll: true });
        // Typing as the editor does (beforeinput, input), which every
        // framework listens to; else the setter, with input and change.
        if (e.isContentEditable) {
          getSelection().selectAllChildren(e);
        } else {
          e.select?.();
        }
        const typed = value ? document.execCommand('insertText', false, value) : document.execCommand('delete');
        const now = e.isContentEditable ? e.innerText : e.value;
        if (!typed || clean(now) !== clean(value)) {
          if (e.isContentEditable) e.textContent = value;
          else Object.getOwnPropertyDescriptor(Object.getPrototypeOf(e), 'value').set.call(e, value);
          e.dispatchEvent(new InputEvent('input', { bubbles: true, composed: true, inputType: 'insertText', data: value }));
        }
        e.dispatchEvent(new Event('change', { bubbles: true }));
        return `filled ${label(n, e)}`;
      }

      function select(n, choice) {
        const e = el(n);
        if (e.localName !== 'select') throw new Error(`[${n}] isn't a select: click it, then click the option.`);
        const want = String(choice).toLowerCase();
        const options = [...e.options];
        const o = options.find(o => o.text.trim().toLowerCase() === want || o.value.toLowerCase() === want)
          || options.find(o => o.text.toLowerCase().includes(want));
        if (!o) throw new Error(`[${n}] has no option like ${choice}. Its options: ${options.map(o => clean(o.text)).join(', ')}`);
        tell(`Chose ${JSON.stringify(clean(o.text))} in ${label(n, e)}`, e);
        e.value = o.value;
        e.dispatchEvent(new Event('input', { bubbles: true }));
        e.dispatchEvent(new Event('change', { bubbles: true }));
        return `selected ${JSON.stringify(clean(o.text))} in ${label(n, e)}`;
      }

      function press(key, n) {
        const e = n == null ? (document.activeElement || document.body) : el(n);
        if (n != null) e.focus({ preventScroll: true });
        tell(`Pressed ${key.length === 1 && isSecret(e) ? 'a key' : key}${n == null ? '' : ' in ' + label(n, e)}`, n == null ? null : e);
        const codes = { Enter: 'Enter', Escape: 'Escape', Tab: 'Tab', ArrowDown: 'ArrowDown', ArrowUp: 'ArrowUp',
          ArrowLeft: 'ArrowLeft', ArrowRight: 'ArrowRight', Backspace: 'Backspace', ' ': 'Space' };
        const init = { key, code: codes[key] || (key.length === 1 ? 'Key' + key.toUpperCase() : key),
          keyCode: { Enter: 13, Escape: 27, Tab: 9, ArrowDown: 40, ArrowUp: 38, Backspace: 8 }[key] || 0,
          bubbles: true, cancelable: true, composed: true };
        const go = e.dispatchEvent(new KeyboardEvent('keydown', init));
        if (key === 'Enter' && go && e.form && e.matches('input')) setTimeout(() => e.form.requestSubmit());
        e.dispatchEvent(new KeyboardEvent('keyup', init));
        return `pressed ${key}${n == null ? '' : ' in ' + label(n, e)}`;
      }

      function scroll(where = 'down') {
        if (typeof where === 'number') el(where).scrollIntoView({ block: 'center' });
        else if (where === 'down' || where === 'up') scrollBy(0, (where === 'down' ? 0.8 : -0.8) * innerHeight);
        else if (where === 'top') scrollTo(0, 0);
        else if (where === 'bottom') scrollTo(0, document.documentElement.scrollHeight);
        else throw new Error('scroll(n), or "down", "up", "top", "bottom"');
        tell(typeof where === 'number' ? `Scrolled to ${label(where, el(where))}` : where === 'top' || where === 'bottom' ? `Scrolled to the ${where}` : `Scrolled ${where}`);
        return `scrolled to ${Math.round(scrollY)}`;
      }

      const read = n => n == null ? document.body.innerText : el(n).innerText;

      /// Where the last snapshot's elements are on screen, for screenshot … with marks.
      function marks() {
        const out = [];
        for (const n of shown) {
          const e = refs.get(n)?.deref();
          if (!e?.isConnected) continue;
          const r = e.getBoundingClientRect();
          if (r.width > 0 && r.height > 0 && r.bottom > 0 && r.right > 0 && r.top < innerHeight && r.left < innerWidth) {
            out.push([n, r.left, r.top, r.width, r.height]);
          }
        }
        return { width: innerWidth, marks: out };
      }

      return Object.freeze({ snapshot, el, click, fill, select, press, scroll, read, marks });
    })();

    """#

    static let guide = """
    # Driving Twinkle (for agents)

    Twinkle is a web browser you drive with AppleScript, from a shell: `osascript -e 'tell application "Twinkle" to …'` \
    (a script file is easier for several lines). macOS asks the user once before your app may script Twinkle.

    You may read any tab's URL and title. Everything else works only in containers with "appleScriptEnabled": true in the \
    user's settings.json, where they've signed in to sites themselves, and in temporary containers a script made (fresh, \
    signed out). You can't touch their other containers.

    ## The loop

    ```applescript
    tell application "Twinkle"
      set t to new tab "https://www.example.com/search?q=lamp" in container "Agent" -- leave out `in container` for a temporary one
      wait for t                                  -- loaded, and quiet for half a second
      snapshot t                                  -- read the page
      do JavaScript "return twinkle.click(12)" in t
      wait for t
      snapshot t                                  -- and again
    end tell
    ```

    Each osascript run is separate: keep `id of t`, and find the tab again with `set t to tab id "…"`. Tabs open in the \
    background; the user can watch.

    ## Snapshots

    `snapshot t` gives the page as text: a line `[12] button "Add to cart"` (role, name, state) for each thing you can act on, \
    plain lines for text, `#` lines for headings. A `*` marks what's new since your last snapshot of this page, after the \
    number (`[45]* menuitem …`) or before text (`* 1 in cart`): read those first after acting, say for a panel or menu \
    that opened. Numbers stay with their elements while the page is open. It covers what's near the \
    screen: scroll, or `snapshot t with all` for the whole page.

    ## Acting: do JavaScript

    `do JavaScript "…" in t` runs the body of an async function (return a result; await works) in Twinkle's own script \
    world: the page's DOM, out of the page's sight. It returns text, numbers and booleans, JSON text for anything else. \
    In it, `twinkle` has:

    - `twinkle.click(n)`: scrolls to it, and clicks after returning. A link marked `new tab` opens one; to stay in \
    `t`, `set URL of t to (do JavaScript "return twinkle.el(n).href" in t)` instead
    - `twinkle.fill(n, "text")`: replaces what's in a field (or chooses in a select), at once
    - `twinkle.select(n, "option")`: a select's option, by its text or value
    - `twinkle.press("Enter", n)`: a key, in n or the focused element; Enter submits a field's form after returning, so \
    `twinkle.fill(3, "lamp"); return twinkle.press("Enter", 3)` searches
    - `twinkle.scroll("down")`: or "up", "top", "bottom", or a number to bring into view
    - `twinkle.read(n)`: an element's whole text, or the page's with no n
    - `twinkle.el(n)`: the element itself, for anything else

    Plain DOM code works too. Add `with page world` to run in the page's own world instead, to reach its variables; \
    `twinkle` isn't there.

    ## Say why

    What you do in a tab is recorded, with screenshots, for the user to look through later. It shows what you did, not why, \
    so say that: `note "Comparing the two cheapest lamps" in t` before each new stretch of work, and when you decide \
    something or find what you came for. A short sentence each time, not one for every click.

    ## Things to know

    - Wait after acting: `wait for t` returns true once the page has loaded and no load has started for half a second \
    (false after `timeout`, default 30 seconds). Then take a new snapshot.
    - If the page goes elsewhere while a script is still running, the script fails. The helpers return first, so use \
    them; for your own clicks, click in a `setTimeout` and return.
    - The page sees script events (isTrusted false). Most sites don't mind; if one ignores a click, try another element.
    - A page's alert, confirm or prompt stops everything: `dialog of t` is its message, `answer dialog true in t` \
    (false for Cancel, or text for a prompt).
    - Camera and microphone are always refused in the containers you can drive, with no prompt, even on sites the user \
    allows them on. If a page needs one (a video call, an ID check), stop and tell the user: they can open it in a \
    container of their own.
    - Frames from other sites: `frames of t` lists them; `snapshot t in frame "pay.example"` and \
    `do JavaScript "…" in t in frame "pay.example"` work in one.
    - `screenshot t` is a base64 PNG of what's on screen (`osascript … | base64 -d > page.png`); `screenshot t with marks` \
    draws the last snapshot's numbers on it, to match what you see with what you can click.
    - `set URL of t to "https://…"` goes to an address; `close t` when you're done.
    - `search "…"` finds pages in the user's bookmarks and history.

    ## Ask first

    Don't buy, pay, send, post, delete or change settings in the user's accounts without asking them first, \
    with what exactly you'll do. Stop at the last step and say what's there; let them press the button, or say yes.
    """
}
