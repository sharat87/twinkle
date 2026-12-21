import AppKit

/// AppKit catches exceptions thrown while it handles an event, logs them and
/// carries on, sometimes with something quietly broken until a restart. This
/// hears about each one, so the tab list can say so.
final class TwinkleApplication: NSApplication {
    override func reportException(_ exception: NSException) {
        super.reportException(exception)
        // Later, not now: whatever threw may be half way through its work.
        DispatchQueue.main.async { Exceptions.record(exception) }
    }
}

extension Notification.Name {
    static let exceptionsChanged = Notification.Name("TwinkleExceptionsChanged")
}

/// Exceptions caught since you last looked: "Error in Twinkle" at the bottom
/// of the tab list, which opens a report to copy.
@MainActor
enum Exceptions {
    private struct Caught {
        let exception: NSException
        let first: Date
        var last: Date
        var count = 1
    }

    /// One thrown on every redraw is a single entry with a count.
    private static var unseen: [Caught] = []
    private static let limit = 10

    static var hasUnseen: Bool { !unseen.isEmpty }

    static func record(_ exception: NSException) {
        // Not by reason: that often has an object's address in it.
        if let i = unseen.firstIndex(where: {
            $0.exception.name == exception.name
                && $0.exception.callStackReturnAddresses == exception.callStackReturnAddresses
        }) {
            unseen[i].count += 1
            unseen[i].last = Date()
            return
        }
        // The first ones are likelier to be the cause of the rest.
        guard unseen.count < limit else { return }
        unseen.append(Caught(exception: exception, first: Date(), last: Date()))
        NotificationCenter.default.post(name: .exceptionsChanged, object: nil)
    }

    static func show(in window: NSWindow?) {
        guard hasUnseen else { return }
        let text = report()
        unseen = []
        NotificationCenter.default.post(name: .exceptionsChanged, object: nil)
        Dialogs.showReport(text, title: "Something went wrong in Twinkle",
                           message: "Twinkle kept running, but part of it may not work until you restart it.", in: window)
    }

    private static func report() -> String {
        let info = Bundle.main.infoDictionary ?? [:]
        var lines = [
            "Twinkle caught an unexpected exception and kept running.",
            "",
            "Twinkle: \(info["CFBundleShortVersionString"] ?? "?"), commit \(info["TwinkleCommit"] ?? "unknown")",
            "macOS: \(ProcessInfo.processInfo.operatingSystemVersionString)",
        ]
        for caught in unseen {
            let exception = caught.exception
            var when = caught.first.formatted(.iso8601)
            if caught.count > 1 { when += ", \(caught.count) times until \(caught.last.formatted(.iso8601))" }
            lines += ["", "\(exception.name.rawValue): \(exception.reason ?? "no reason given")", "At: \(when)", ""]
            lines += exception.callStackSymbols.map {
                demangled($0.replacingOccurrences(of: " +", with: " ", options: .regularExpression))
            }
        }
        return lines.joined(separator: "\n")
    }

    /// `$s7Twinkle12TabTableViewC…` as `Twinkle.TabTableView.…`.
    private static func demangled(_ frame: String) -> String {
        typealias Demangle = @convention(c) (UnsafePointer<CChar>?, Int, UnsafeMutablePointer<CChar>?,
                                             UnsafeMutablePointer<Int>?, UInt32) -> UnsafeMutablePointer<CChar>?
        guard let range = frame.range(of: #"\$s\S+"#, options: .regularExpression),
              let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "swift_demangle") else { return frame }
        let name = String(frame[range])
        guard let result = unsafeBitCast(symbol, to: Demangle.self)(name, name.utf8.count, nil, nil, 0) else { return frame }
        defer { free(result) }
        return frame.replacingCharacters(in: range, with: String(cString: result))
    }
}
