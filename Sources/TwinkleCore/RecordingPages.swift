import Foundation

/// The pages Tools › Agent Recordings shows. Everything in a recording comes
/// from web pages and agents, so all of it is escaped, and the pages' policy
/// allows only their own script, style and screenshots.
public enum RecordingPages {
    public static let scheme = "twinkle"
    public static let home = URL(string: "twinkle://recordings/")!

    /// What an address under `home` asks for.
    public enum Request: Equatable {
        case list
        case recording(String)
        case image(String, in: String)

        public init?(_ url: URL) {
            guard url.scheme?.lowercased() == RecordingPages.scheme, url.host()?.lowercased() == "recordings" else { return nil }
            let parts = url.path().split(separator: "/").map(String.init)
            switch parts.count {
            case 0: self = .list
            case 1: self = .recording(parts[0])
            case 2: self = .image(parts[1], in: parts[0])
            default: return nil
            }
        }
    }

    // MARK: The list

    public static func list(_ recordings: [(Recording, [RecordedStep])], now: Date = Date()) -> String {
        let calendar = Calendar.current
        var body = "<main class=list><h1>Agent recordings</h1>"
        if recordings.isEmpty {
            body += "<p class=dim>Nothing yet. When an agent or script drives a tab with AppleScript, what it did is recorded here.</p>"
        }
        var day: Date?
        for (recording, steps) in recordings {
            let start = calendar.startOfDay(for: recording.started)
            if start != day {
                if day != nil { body += "</ul>" }
                let name = calendar.isDate(start, inSameDayAs: now) ? "Today"
                    : calendar.isDate(start, inSameDayAs: now.addingTimeInterval(-86_400)) ? "Yesterday"
                    : start.formatted(.dateTime.weekday(.wide).day().month(.wide))
                body += "<h2>\(escape(name))</h2><ul>"
                day = start
            }
            let failed = steps.filter { $0.error != nil }.count
            let note = steps.first { $0.kind == .note }?.title
            body += """
            <li><a href="/\(escape(recording.id))/"><time>\(time(recording.started))</time>\
            <span><b>\(escape(site(steps)))</b>\(note.map { "<br>" + escape($0) } ?? "")</span>\
            <span class=dim>\(escape(recording.container))</span>\
            <span class=dim>\(facts(recording, steps, failed: failed))</span></a></li>
            """
        }
        if day != nil { body += "</ul>" }
        body += "<p class=dim>Kept for \(RecordingStore.days) days, only on this Mac.</p></main>"
        return page(title: "Agent Recordings", body: body)
    }

    /// The site it was on first, and how many others.
    static func site(_ steps: [RecordedStep]) -> String {
        var hosts: [String] = []
        for step in steps {
            if let host = step.url.flatMap(URL.init(string:))?.host(percentEncoded: false).map(Hosts.siteKey), !hosts.contains(host) { hosts.append(host) }
        }
        guard let first = hosts.first else { return "No page" }
        return hosts.count > 1 ? "\(first) and \(hosts.count - 1) more" : first
    }

    private static func facts(_ recording: Recording, _ steps: [RecordedStep], failed: Int) -> String {
        let seconds = Int(max(0, (steps.last?.at ?? recording.started).timeIntervalSince(recording.started)))
        let length = seconds < 60 ? "\(seconds) s" : seconds < 3600 ? "\(seconds / 60) min" : "\(seconds / 3600) h \(seconds % 3600 / 60) min"
        return "\(steps.count) step\(steps.count == 1 ? "" : "s"), \(length)" + (failed > 0 ? ", <em>\(failed) failed</em>" : "")
    }

    // MARK: One recording

    public static func recording(_ recording: Recording, _ steps: [RecordedStep]) -> String {
        let failed = steps.filter { $0.error != nil }.count
        var rows = "", panes = ""
        // A step without screenshots of its own shows the page as it was.
        var last: String?
        for step in steps {
            let number = step.number
            rows += """
            <li id="s\(number)" class="\(step.kind.rawValue)\(step.error == nil ? "" : " failed")" data-n="\(number)" role=option aria-selected=false>\
            <time>\(time(step.at, seconds: true))</time><span>\(escape(step.summary))</span></li>
            """
            panes += pane(step, last: last)
            last = step.after ?? step.before ?? last
        }
        let body = """
        <div class=trace><nav><header><a href="/">All recordings</a><h1>\(escape(site(steps)))</h1>\
        <p class=dim>\(escape(recording.container)), \(escape(recording.started.formatted(date: .abbreviated, time: .shortened)))<br>\
        \(facts(recording, steps, failed: failed))</p></header>\
        <ol role=listbox aria-label=Steps tabindex=0>\(rows)</ol>\
        <footer class=dim>↑ ↓ steps, ← → before and after</footer></nav><section>\(panes)</section></div>
        """
        return page(title: "Agent Recording: \(site(steps))", body: body)
    }

    private static func pane(_ step: RecordedStep, last: String?) -> String {
        var html = "<article data-n=\"\(step.number)\"><p class=address>\(escape(step.url ?? " "))\(step.status.map { " <b>\($0)</b>" } ?? "")</p>"
        let boxes = step.acts.compactMap(\.box).filter { $0.count == 4 && $0.allSatisfy(\.isFinite) }
        if let before = step.before, let after = step.after, before != after {
            // Opens on what it acted on, marked; the next step shows how it
            // went anyway.
            html += "<div class=tabs><button data-view=before\(boxes.isEmpty ? "" : " class=on")>Before</button>"
                + "<button data-view=after\(boxes.isEmpty ? " class=on" : "")>After</button></div>"
            html += figure(before, view: "before", boxes: boxes, on: !boxes.isEmpty)
            html += figure(after, view: "after", boxes: [], on: boxes.isEmpty)
        } else if let only = step.before ?? step.after {
            html += figure(only, view: "before", boxes: step.before == nil ? [] : boxes, on: true)
        } else if let last {
            html += figure(last, view: "before", boxes: [], on: true)
        }
        html += "<div class=details>"
        if let error = step.error { html += "<h3>Failed</h3><pre class=failed>\(escape(error))</pre>" }
        if step.acts.count > 1 {
            html += "<h3>Did</h3><ol>" + step.acts.map { "<li>\(escape($0.text))</li>" }.joined() + "</ol>"
        }
        if let script = step.script { html += "<h3>Script</h3><pre>\(escape(script))</pre>" }
        if let result = step.result, !result.isEmpty {
            html += "<h3>\(step.kind == .read ? "What it read" : "Result")</h3><pre>\(escape(result))</pre>"
        }
        return html + "</div></article>"
    }

    private static func figure(_ image: String, view: String, boxes: [[Double]], on: Bool) -> String {
        let marks = boxes.map { box in
            let percent = box.map { String(format: "%.2f%%", locale: Locale(identifier: "en_US_POSIX"), $0 * 100) }
            return "<i style=\"left:\(percent[0]);top:\(percent[1]);width:\(percent[2]);height:\(percent[3])\"></i>"
        }.joined()
        return "<figure data-view=\(view)\(on ? " class=on" : "")><img loading=lazy src=\"\(escape(image))\" alt=\"The page \(view == "after" ? "after" : "at") this step\">\(marks)</figure>"
    }

    // MARK: Around them

    public static func notFound() -> String {
        page(title: "No such recording", body: "<main class=list><h1>No such recording</h1><p>Recordings are kept for \(RecordingStore.days) days. <a href=\"/\">All recordings</a></p></main>")
    }

    static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }

    private static func time(_ date: Date, seconds: Bool = false) -> String {
        escape(date.formatted(date: .omitted, time: seconds ? .standard : .shortened))
    }

    private static func page(title: String, body: String) -> String {
        let nonce = UUID().uuidString
        return """
        <!doctype html><html lang=en><meta charset=utf-8>
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; img-src \(scheme):; style-src 'unsafe-inline'; script-src 'nonce-\(nonce)'; base-uri 'none'; form-action 'none'">
        <title>\(escape(title))</title><style>\(style)</style>\(body)<script nonce="\(nonce)">\(script)</script></html>
        """
    }

    private static let style = """
    :root { color-scheme: light dark; --line: color-mix(in srgb, CanvasText 14%, Canvas); --soft: color-mix(in srgb, CanvasText 5%, Canvas);
      --dim: color-mix(in srgb, CanvasText 62%, Canvas); --bad: #b3261e; }
    @media (prefers-color-scheme: dark) { :root { --bad: #ff8a80; } }
    * { box-sizing: border-box; }
    body { margin: 0; font: 14px/1.45 -apple-system, system-ui; }
    h1 { font-size: 20px; margin: 0; overflow-wrap: anywhere; } h2 { font-size: 14px; margin: 24px 0 6px; }
    h3 { font-size: 12px; margin: 16px 0 4px; color: var(--dim); }
    ul, ol { list-style: none; margin: 0; padding: 0; } p { margin: 6px 0; }
    .dim, time { color: var(--dim); } time { font-variant-numeric: tabular-nums; white-space: nowrap; }
    em, .failed, li.failed span { color: var(--bad); font-style: normal; }
    .list { max-width: 900px; margin: 0 auto; padding: 24px; }
    .list li a { display: grid; grid-template-columns: 76px 1fr 130px 190px; gap: 12px; padding: 9px 8px; border-top: 1px solid var(--line);
      color: inherit; text-decoration: none; overflow-wrap: anywhere; }
    .list li a:hover { background: var(--soft); }
    .trace { display: grid; grid-template-columns: minmax(260px, 30%) 1fr; height: 100vh; }
    nav { display: flex; flex-direction: column; min-height: 0; border-right: 1px solid var(--line); }
    nav header { padding: 12px 16px; } nav header h1 { margin-top: 8px; }
    nav ol { flex: 1; overflow-y: auto; outline: none; border-block: 1px solid var(--line); }
    nav ol li { display: grid; grid-template-columns: 78px 1fr; gap: 8px; padding: 6px 16px; overflow-wrap: anywhere; }
    nav ol li time { font-size: 12px; line-height: 20px; }
    nav ol li span { display: -webkit-box; -webkit-line-clamp: 4; -webkit-box-orient: vertical; overflow: hidden; }
    nav ol li:is(.read, .page, .wait, .screenshot) span { color: var(--dim); }
    nav ol li.note { padding-top: 14px; font-weight: 600; }
    nav ol li.on { background: color-mix(in srgb, AccentColor 22%, Canvas); }
    nav footer { padding: 8px 16px; font-size: 12px; }
    section { overflow-y: auto; padding: 12px 20px 32px; min-width: 0; }
    article { display: none; } article.on { display: block; }
    .address { font: 12px ui-monospace, monospace; overflow-wrap: anywhere; min-height: 1.4em; }
    .tabs { margin: 8px 0; } .tabs button { font: inherit; border: 0; border-radius: 6px; padding: 3px 10px; background: transparent; color: var(--dim); }
    .tabs button.on { background: color-mix(in srgb, CanvasText 10%, Canvas); color: CanvasText; }
    figure { display: none; position: relative; margin: 0; border: 1px solid var(--line); overflow: hidden; width: fit-content; }
    figure.on { display: block; } figure img { display: block; max-width: 100%; max-height: 74vh; }
    figure i { position: absolute; border: 2px solid #e5352b; box-shadow: 0 0 0 2px #fff8; }
    pre { margin: 0; padding: 8px 10px; background: var(--soft); white-space: pre-wrap; overflow-wrap: anywhere; font: 12px/1.5 ui-monospace, monospace;
      max-height: 50vh; overflow-y: auto; }
    .details ol { list-style: decimal; padding-left: 24px; }
    """

    private static let script = """
    (() => {
      const list = document.querySelector('.trace ol');
      if (!list) return;
      const rows = [...list.children], panes = [...document.querySelectorAll('article')];
      let at = -1;
      const show = i => {
        if (!rows[i]) return;
        for (const [k, el] of rows.entries()) {
          el.classList.toggle('on', k === i);
          el.setAttribute('aria-selected', k === i);
          panes[k].classList.toggle('on', k === i);
        }
        at = i;
        rows[i].scrollIntoView({ block: 'nearest' });
        document.querySelector('section').scrollTop = 0;
        history.replaceState(null, '', '#' + rows[i].dataset.n);
      };
      const view = which => {
        if (!panes[at]?.querySelector('.tabs')) return;
        for (const el of panes[at].querySelectorAll('[data-view]')) el.classList.toggle('on', el.dataset.view === which);
      };
      list.addEventListener('click', e => { const li = e.target.closest('li'); if (li) show(rows.indexOf(li)); });
      document.addEventListener('click', e => { if (e.target.matches('.tabs button')) view(e.target.dataset.view); });
      document.addEventListener('keydown', e => {
        if (e.metaKey || e.ctrlKey || e.altKey) return;
        if (e.key === 'ArrowDown') show(Math.min(at + 1, rows.length - 1));
        else if (e.key === 'ArrowUp') show(Math.max(at - 1, 0));
        else if (e.key === 'Home') show(0);
        else if (e.key === 'End') show(rows.length - 1);
        else if (e.key === 'ArrowLeft') view('before');
        else if (e.key === 'ArrowRight') view('after');
        else return;
        e.preventDefault();
      });
      show(Math.max(0, rows.findIndex(r => '#' + r.dataset.n === location.hash)));
      list.focus({ preventScroll: true });
    })();
    """
}
