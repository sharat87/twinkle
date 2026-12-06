import Foundation

// twinkle-mcp: minimal zero-dependency stdio MCP server that wraps Twinkle's
// AppleScript dictionary (Resources/Twinkle.sdef). Every action runs through
// /usr/bin/osascript so Twinkle stays AppleScript-only and macOS Privacy &
// Security -> Automation (TCC) continues to gate each calling app.

let appName = ProcessInfo.processInfo.environment["TWINKLE_APP"].flatMap { $0.isEmpty ? nil : $0 } ?? "Twinkle"

struct ToolError: Error {
    let message: String
}

// MARK: - AppleScript runner

func runAppleScript(_ source: String, args: [String] = [], timeoutSeconds: Double = 60) throws -> String {
    let proc = Process()
    proc.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
    proc.arguments = ["-"] + args

    let stdinPipe = Pipe()
    let stdoutPipe = Pipe()
    let stderrPipe = Pipe()
    proc.standardInput = stdinPipe
    proc.standardOutput = stdoutPipe
    proc.standardError = stderrPipe

    try proc.run()

    if let data = source.data(using: .utf8) {
        stdinPipe.fileHandleForWriting.write(data)
    }
    try? stdinPipe.fileHandleForWriting.close()

    let group = DispatchGroup()
    var outData = Data()
    var errData = Data()

    group.enter()
    DispatchQueue.global().async {
        outData = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
        group.leave()
    }
    group.enter()
    DispatchQueue.global().async {
        errData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
        group.leave()
    }

    let deadline = DispatchTime.now() + timeoutSeconds
    let waitGroup = DispatchGroup()
    waitGroup.enter()
    DispatchQueue.global().async {
        proc.waitUntilExit()
        waitGroup.leave()
    }

    if waitGroup.wait(timeout: deadline) == .timedOut {
        proc.terminate()
        throw ToolError(message: "osascript timed out after \(Int(timeoutSeconds))s")
    }
    _ = group.wait(timeout: .now() + 5)

    let stdout = String(decoding: outData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    let stderr = String(decoding: errData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)

    if proc.terminationStatus != 0 {
        let msg = stderr.isEmpty ? (stdout.isEmpty ? "osascript exited with status \(proc.terminationStatus)" : stdout) : stderr
        throw ToolError(message: msg)
    }
    return stdout
}

// MARK: - Tool definitions

let toolDefinitions: [[String: Any]] = [
    [
        "name": "twinkle_agent_guide",
        "description": "Read Twinkle's agent guide first to learn how snapshots, twinkle.click/fill/select helpers, frames, and containers work.",
        "inputSchema": [
            "type": "object",
            "properties": [:] as [String: Any],
            "additionalProperties": false
        ]
    ],
    [
        "name": "twinkle_list_tabs",
        "description": "List every open tab across Twinkle windows with id, title, url, container, loading state, and any open dialog.",
        "inputSchema": [
            "type": "object",
            "properties": [:] as [String: Any],
            "additionalProperties": false
        ]
    ],
    [
        "name": "twinkle_new_tab",
        "description": "Open a new background tab in an AppleScript-enabled container (or a fresh temporary container if container is omitted). Returns tab metadata including tab_id.",
        "inputSchema": [
            "type": "object",
            "properties": [
                "url": ["type": "string", "description": "Full URL to open (e.g. https://example.com)."],
                "container": ["type": "string", "description": "Optional AppleScript-enabled container name (or temporary container name like \"Temporary 1\")."]
            ],
            "required": ["url"],
            "additionalProperties": false
        ]
    ],
    [
        "name": "twinkle_navigate",
        "description": "Navigate an existing AppleScript-enabled tab to a new URL.",
        "inputSchema": [
            "type": "object",
            "properties": [
                "tab_id": ["type": "string", "description": "Tab ID from twinkle_list_tabs or twinkle_new_tab."],
                "url": ["type": "string", "description": "Full URL to load."]
            ],
            "required": ["tab_id", "url"],
            "additionalProperties": false
        ]
    ],
    [
        "name": "twinkle_close_tab",
        "description": "Close an AppleScript-enabled tab by tab_id.",
        "inputSchema": [
            "type": "object",
            "properties": [
                "tab_id": ["type": "string", "description": "Tab ID to close."]
            ],
            "required": ["tab_id"],
            "additionalProperties": false
        ]
    ],
    [
        "name": "twinkle_snapshot",
        "description": "Get a numbered text snapshot of interactive elements and text on a tab (e.g. [12] button \"Add to cart\"). Use those numbers with twinkle_js.",
        "inputSchema": [
            "type": "object",
            "properties": [
                "tab_id": ["type": "string", "description": "Tab ID to snapshot."],
                "frame": ["type": "string", "description": "Optional substring of a frame URL to snapshot instead of the main page."],
                "all": ["type": "boolean", "description": "If true, include the entire page rather than just near the viewport."]
            ],
            "required": ["tab_id"],
            "additionalProperties": false
        ]
    ],
    [
        "name": "twinkle_js",
        "description": "Run async JavaScript inside a tab (in Twinkle's isolated script world with twinkle.click(n), fill(n, text), select(n, option), press(key, n), scroll(where), read(n), el(n)). Always use `return ...` to return a value.",
        "inputSchema": [
            "type": "object",
            "properties": [
                "tab_id": ["type": "string", "description": "Tab ID to run JavaScript in."],
                "script": ["type": "string", "description": "Async function body JavaScript to run."],
                "frame": ["type": "string", "description": "Optional substring of a frame URL."],
                "page_world": ["type": "boolean", "description": "If true, run in the page's own JS world without twinkle helpers."]
            ],
            "required": ["tab_id", "script"],
            "additionalProperties": false
        ]
    ],
    [
        "name": "twinkle_wait",
        "description": "Wait until a tab finishes loading and settles (or shows a dialog). Returns true if settled, false on timeout.",
        "inputSchema": [
            "type": "object",
            "properties": [
                "tab_id": ["type": "string", "description": "Tab ID to wait for."],
                "timeout": ["type": "number", "description": "Timeout in seconds (default 30, max 120)."]
            ],
            "required": ["tab_id"],
            "additionalProperties": false
        ]
    ],
    [
        "name": "twinkle_screenshot",
        "description": "Capture a PNG screenshot of a tab (even in the background). Set marks=true to draw the last snapshot's element numbers on the image.",
        "inputSchema": [
            "type": "object",
            "properties": [
                "tab_id": ["type": "string", "description": "Tab ID to screenshot."],
                "marks": ["type": "boolean", "description": "If true, draw numbered marks from the last snapshot."]
            ],
            "required": ["tab_id"],
            "additionalProperties": false
        ]
    ],
    [
        "name": "twinkle_answer_dialog",
        "description": "Answer an alert, confirm, or prompt dialog currently open in a tab.",
        "inputSchema": [
            "type": "object",
            "properties": [
                "tab_id": ["type": "string", "description": "Tab ID showing the dialog."],
                "accept": ["type": "boolean", "description": "true for OK, false for Cancel (ignored if text is provided)."],
                "text": ["type": "string", "description": "Text to submit for a prompt() dialog."]
            ],
            "required": ["tab_id"],
            "additionalProperties": false
        ]
    ],
    [
        "name": "twinkle_search",
        "description": "Search Twinkle's bookmarks and browsing history.",
        "inputSchema": [
            "type": "object",
            "properties": [
                "query": ["type": "string", "description": "Search query."],
                "limit": ["type": "integer", "description": "Maximum results (default 20, max 100)."]
            ],
            "required": ["query"],
            "additionalProperties": false
        ]
    ]
]

// MARK: - Tool dispatch

func reqString(_ args: [String: Any], _ key: String) throws -> String {
    guard let v = args[key] as? String, !v.isEmpty else {
        throw ToolError(message: "Missing required string parameter '\(key)'")
    }
    return v
}

func optString(_ args: [String: Any], _ key: String) -> String? {
    guard let v = args[key] as? String, !v.isEmpty else { return nil }
    return v
}

func optBool(_ args: [String: Any], _ key: String) -> Bool {
    if let b = args[key] as? Bool { return b }
    if let n = args[key] as? NSNumber { return n.boolValue }
    return false
}

func optDouble(_ args: [String: Any], _ key: String) -> Double? {
    if let d = args[key] as? Double { return d }
    if let i = args[key] as? Int { return Double(i) }
    if let n = args[key] as? NSNumber { return n.doubleValue }
    return nil
}

func optInt(_ args: [String: Any], _ key: String) -> Int? {
    if let i = args[key] as? Int { return i }
    if let n = args[key] as? NSNumber { return n.intValue }
    return nil
}

func appleScriptStringLiteral(_ s: String) -> String {
    let escaped = s.replacingOccurrences(of: "\\", with: "\\\\")
        .replacingOccurrences(of: "\"", with: "\\\"")
    return "\"\(escaped)\""
}

func callTool(name: String, args: [String: Any]) throws -> [[String: Any]] {
    let appLit = appleScriptStringLiteral(appName)

    switch name {
    case "twinkle_agent_guide":
        let script = """
        tell application \(appLit)
            return agent guide
        end tell
        """
        let out = try runAppleScript(script)
        return [["type": "text", "text": out]]

    case "twinkle_list_tabs":
        let sep = "\u{1F}"
        let rowSep = "\u{1E}"
        let script = """
        tell application \(appLit)
            set outRows to {}
            repeat with t in every tab
                set rowText to (id of t as text) & "\(sep)" & (title of t as text) & "\(sep)" & (URL of t as text) & "\(sep)" & (container of t as text) & "\(sep)" & (loading of t as text) & "\(sep)" & (dialog of t as text)
                set end of outRows to rowText
            end repeat
            set AppleScript's text item delimiters to "\(rowSep)"
            return outRows as text
        end tell
        """
        let raw = try runAppleScript(script)
        var tabs: [[String: Any]] = []
        if !raw.isEmpty {
            for row in raw.components(separatedBy: rowSep) where !row.isEmpty {
                let cols = row.components(separatedBy: sep)
                guard cols.count >= 6 else { continue }
                var entry: [String: Any] = [
                    "id": cols[0],
                    "title": cols[1],
                    "url": cols[2],
                    "container": cols[3],
                    "loading": cols[4] == "true"
                ]
                if !cols[5].isEmpty {
                    entry["dialog"] = cols[5]
                }
                tabs.append(entry)
            }
        }
        let jsonData = try JSONSerialization.data(withJSONObject: tabs, options: [.prettyPrinted, .sortedKeys])
        return [["type": "text", "text": String(decoding: jsonData, as: UTF8.self)]]

    case "twinkle_new_tab":
        let url = try reqString(args, "url")
        let container = optString(args, "container")
        let sep = "\u{1F}"
        let script: String
        let argv: [String]
        if let container {
            script = """
            on run argv
                set targetURL to item 1 of argv
                set targetContainer to item 2 of argv
                tell application \(appLit)
                    set t to new tab targetURL in container targetContainer
                    return (id of t as text) & "\(sep)" & (URL of t as text) & "\(sep)" & (title of t as text) & "\(sep)" & (container of t as text)
                end tell
            end run
            """
            argv = [url, container]
        } else {
            script = """
            on run argv
                set targetURL to item 1 of argv
                tell application \(appLit)
                    set t to new tab targetURL
                    return (id of t as text) & "\(sep)" & (URL of t as text) & "\(sep)" & (title of t as text) & "\(sep)" & (container of t as text)
                end tell
            end run
            """
            argv = [url]
        }
        let raw = try runAppleScript(script, args: argv)
        let cols = raw.components(separatedBy: sep)
        let obj: [String: Any] = [
            "tab_id": cols.count > 0 ? cols[0] : "",
            "url": cols.count > 1 ? cols[1] : url,
            "title": cols.count > 2 ? cols[2] : "",
            "container": cols.count > 3 ? cols[3] : (container ?? "")
        ]
        let jsonData = try JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys])
        return [["type": "text", "text": String(decoding: jsonData, as: UTF8.self)]]

    case "twinkle_navigate":
        let tabID = try reqString(args, "tab_id")
        let url = try reqString(args, "url")
        let script = """
        on run argv
            set tid to item 1 of argv
            set targetURL to item 2 of argv
            tell application \(appLit)
                set t to tab id tid
                set URL of t to targetURL
                return URL of t as text
            end tell
        end run
        """
        let out = try runAppleScript(script, args: [tabID, url])
        return [["type": "text", "text": "Navigated tab \(tabID) to \(out)"]]

    case "twinkle_close_tab":
        let tabID = try reqString(args, "tab_id")
        let script = """
        on run argv
            set tid to item 1 of argv
            tell application \(appLit)
                close tab id tid
            end tell
            return "ok"
        end run
        """
        _ = try runAppleScript(script, args: [tabID])
        return [["type": "text", "text": "Closed tab \(tabID)"]]

    case "twinkle_snapshot":
        let tabID = try reqString(args, "tab_id")
        let frame = optString(args, "frame")
        let all = optBool(args, "all")
        let allClause = all ? " with all" : ""
        let script: String
        let argv: [String]
        if let frame {
            script = """
            on run argv
                set tid to item 1 of argv
                set frameSub to item 2 of argv
                tell application \(appLit)
                    return snapshot (tab id tid) in frame frameSub\(allClause)
                end tell
            end run
            """
            argv = [tabID, frame]
        } else {
            script = """
            on run argv
                set tid to item 1 of argv
                tell application \(appLit)
                    return snapshot (tab id tid)\(allClause)
                end tell
            end run
            """
            argv = [tabID]
        }
        let out = try runAppleScript(script, args: argv)
        return [["type": "text", "text": out]]

    case "twinkle_js":
        let tabID = try reqString(args, "tab_id")
        let js = try reqString(args, "script")
        let frame = optString(args, "frame")
        let pageWorld = optBool(args, "page_world")
        let pwClause = pageWorld ? " with page world" : ""
        let script: String
        let argv: [String]
        if let frame {
            script = """
            on run argv
                set tid to item 1 of argv
                set jsCode to item 2 of argv
                set frameSub to item 3 of argv
                tell application \(appLit)
                    set res to do JavaScript jsCode in (tab id tid) in frame frameSub\(pwClause)
                    if res is missing value then return ""
                    return res as text
                end tell
            end run
            """
            argv = [tabID, js, frame]
        } else {
            script = """
            on run argv
                set tid to item 1 of argv
                set jsCode to item 2 of argv
                tell application \(appLit)
                    set res to do JavaScript jsCode in (tab id tid)\(pwClause)
                    if res is missing value then return ""
                    return res as text
                end tell
            end run
            """
            argv = [tabID, js]
        }
        let out = try runAppleScript(script, args: argv)
        return [["type": "text", "text": out.isEmpty ? "(no return value)" : out]]

    case "twinkle_wait":
        let tabID = try reqString(args, "tab_id")
        let timeout = min(max(optDouble(args, "timeout") ?? 30, 1), 120)
        let script = """
        on run argv
            set tid to item 1 of argv
            set tmo to (item 2 of argv) as real
            tell application \(appLit)
                return (wait for (tab id tid) timeout tmo) as text
            end tell
        end run
        """
        let out = try runAppleScript(script, args: [tabID, String(timeout)], timeoutSeconds: timeout + 15)
        return [["type": "text", "text": out]]

    case "twinkle_screenshot":
        let tabID = try reqString(args, "tab_id")
        let marks = optBool(args, "marks")
        let marksClause = marks ? " with marks" : ""
        let script = """
        on run argv
            set tid to item 1 of argv
            tell application \(appLit)
                return screenshot (tab id tid)\(marksClause)
            end tell
        end run
        """
        let b64 = try runAppleScript(script, args: [tabID])
            .replacingOccurrences(of: "\n", with: "")
            .replacingOccurrences(of: "\r", with: "")
        guard !b64.isEmpty else {
            throw ToolError(message: "Empty screenshot returned by Twinkle")
        }
        return [[
            "type": "image",
            "mimeType": "image/png",
            "data": b64
        ]]

    case "twinkle_answer_dialog":
        let tabID = try reqString(args, "tab_id")
        if let text = args["text"] as? String {
            let script = """
            on run argv
                set tid to item 1 of argv
                set ans to item 2 of argv
                tell application \(appLit)
                    answer dialog ans in (tab id tid)
                end tell
                return "ok"
            end run
            """
            _ = try runAppleScript(script, args: [tabID, text])
            return [["type": "text", "text": "Answered dialog with text"]]
        }
        let accept = optBool(args, "accept")
        let boolLit = accept ? "true" : "false"
        let script = """
        on run argv
            set tid to item 1 of argv
            tell application \(appLit)
                answer dialog \(boolLit) in (tab id tid)
            end tell
            return "ok"
        end run
        """
        _ = try runAppleScript(script, args: [tabID])
        return [["type": "text", "text": accept ? "Accepted dialog" : "Dismissed dialog"]]

    case "twinkle_search":
        let query = try reqString(args, "query")
        let limit = min(max(optInt(args, "limit") ?? 20, 1), 100)
        let sep = "\u{1F}"
        let rowSep = "\u{1E}"
        let script = """
        on run argv
            set q to item 1 of argv
            set lim to (item 2 of argv) as integer
            tell application \(appLit)
                set pages to search q limit lim
                set outRows to {}
                repeat with p in pages
                    set rowText to (title of p as text) & "\(sep)" & (URL of p as text) & "\(sep)" & (bookmarked of p as text)
                    set end of outRows to rowText
                end repeat
                set AppleScript's text item delimiters to "\(rowSep)"
                return outRows as text
            end tell
        end run
        """
        let raw = try runAppleScript(script, args: [query, String(limit)])
        var items: [[String: Any]] = []
        if !raw.isEmpty {
            for row in raw.components(separatedBy: rowSep) where !row.isEmpty {
                let cols = row.components(separatedBy: sep)
                guard cols.count >= 3 else { continue }
                items.append([
                    "title": cols[0],
                    "url": cols[1],
                    "bookmarked": cols[2] == "true"
                ])
            }
        }
        let jsonData = try JSONSerialization.data(withJSONObject: items, options: [.prettyPrinted, .sortedKeys])
        return [["type": "text", "text": String(decoding: jsonData, as: UTF8.self)]]

    default:
        throw ToolError(message: "Unknown tool: \(name)")
    }
}

// MARK: - JSON-RPC 2.0 stdio loop

func writeMessage(_ obj: [String: Any]) {
    guard let data = try? JSONSerialization.data(withJSONObject: obj, options: [.withoutEscapingSlashes]) else { return }
    var line = data
    line.append(0x0A)
    FileHandle.standardOutput.write(line)
}

func makeError(id: Any, code: Int, message: String) -> [String: Any] {
    [
        "jsonrpc": "2.0",
        "id": id,
        "error": ["code": code, "message": message]
    ]
}

while let line = readLine(strippingNewline: true) {
    let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
    if trimmed.isEmpty { continue }
    guard let data = trimmed.data(using: .utf8),
          let req = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
          let method = req["method"] as? String else {
        continue
    }

    let id = req["id"]
    let params = req["params"] as? [String: Any] ?? [:]

    // Notifications have no "id" and expect no response.
    guard let reqID = id else {
        continue
    }

    switch method {
    case "initialize":
        let clientProto = (params["protocolVersion"] as? String) ?? "2024-11-05"
        writeMessage([
            "jsonrpc": "2.0",
            "id": reqID,
            "result": [
                "protocolVersion": clientProto,
                "capabilities": [
                    "tools": [:] as [String: Any]
                ],
                "serverInfo": [
                    "name": "twinkle-mcp",
                    "version": "1.0.0"
                ],
                "instructions": "Drive Twinkle via these MCP tools. Call twinkle_agent_guide first if unsure how Twinkle snapshots and twinkle.* JS helpers work."
            ]
        ])

    case "ping":
        writeMessage(["jsonrpc": "2.0", "id": reqID, "result": [:] as [String: Any]])

    case "tools/list":
        writeMessage([
            "jsonrpc": "2.0",
            "id": reqID,
            "result": ["tools": toolDefinitions]
        ])

    case "tools/call":
        guard let toolName = params["name"] as? String else {
            writeMessage(makeError(id: reqID, code: -32602, message: "Missing tool name"))
            continue
        }
        let toolArgs = params["arguments"] as? [String: Any] ?? [:]
        do {
            let content = try callTool(name: toolName, args: toolArgs)
            writeMessage([
                "jsonrpc": "2.0",
                "id": reqID,
                "result": [
                    "content": content,
                    "isError": false
                ]
            ])
        } catch let err as ToolError {
            writeMessage([
                "jsonrpc": "2.0",
                "id": reqID,
                "result": [
                    "content": [["type": "text", "text": err.message]],
                    "isError": true
                ]
            ])
        } catch {
            writeMessage([
                "jsonrpc": "2.0",
                "id": reqID,
                "result": [
                    "content": [["type": "text", "text": error.localizedDescription]],
                    "isError": true
                ]
            ])
        }

    default:
        writeMessage(makeError(id: reqID, code: -32601, message: "Method not found: \(method)"))
    }
}
