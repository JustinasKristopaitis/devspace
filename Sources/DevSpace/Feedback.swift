import AppKit
import Darwin

/// Help → Send Feedback…: a new email with a few short questions and the details that help to answer it
/// (version, macOS, Mac, disk). Nothing is sent by DevSpace itself: the person's mail app opens a draft.
enum Feedback {
    static let address = "justinas.kristopaitis@gmail.com"

    /// Short and open, each answerable in one line: who uses it, what broke (did / expected / happened),
    /// the one risk of a cleaner (it removed something needed), what it misses, what comes first,
    /// and the "how would you feel without it" question (Sean Ellis) instead of an NPS score.
    static let questions = [
        "What do you use DevSpace for? (iOS, Android, web, backend, DevOps, design, other)",
        "What went wrong or was confusing? What did you do, what did you expect, what happened instead?",
        "Did a clean remove something you needed, or did something stop working afterwards (a build, a simulator, an app)?",
        "What takes space on your Mac that DevSpace didn't find?",
        "What would you change or add first?",
        "How would you feel if you could no longer use DevSpace? (very disappointed / somewhat disappointed / not disappointed)",
    ]

    static func subject(version: String) -> String { "DevSpace feedback (\(version))" }

    static func body(details: [String]) -> String {
        var lines = ["Answer only what you want: one line is enough.", ""]
        for (n, question) in questions.enumerated() {
            lines += ["\(n + 1). \(question)", "", ""]
        }
        lines += ["--"] + details
        lines.append("If something went wrong, attach the cleanup log (Help → Show Cleanup Log).")
        return lines.joined(separator: "\r\n")
    }

    /// mailto: with every character outside RFC 3986's unreserved set percent-encoded, so `&`, `?`, `+`,
    /// `#` and line breaks in the text survive every mail app.
    static func url(subject: String, body: String) -> URL? {
        let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        func encode(_ text: String) -> String { text.addingPercentEncoding(withAllowedCharacters: unreserved) ?? "" }
        return URL(string: "mailto:\(address)?subject=\(encode(subject))&body=\(encode(body))")
    }

    @MainActor
    static func details() -> [String] {
        let store = Store.shared
        let os = ProcessInfo.processInfo.operatingSystemVersion
        let macOS = "\(os.majorVersion).\(os.minorVersion)" + (os.patchVersion > 0 ? ".\(os.patchVersion)" : "")
        let mac = [sysctl("machdep.cpu.brand_string"), sysctl("hw.model").map { "(\($0))" }].compactMap { $0 }.joined(separator: " ")
        return [
            "DevSpace \(Updates.shared.version) · macOS \(macOS) · \(mac)",
            "\(store.disk.free.formattedBytes) free of \(store.disk.total.formattedBytes) · Smart Clean \(store.total(store.recommendedItems).formattedBytes)"
                + " · freed \(store.totalFreed.formattedBytes) so far",
        ]
    }

    @MainActor
    static func send() {
        let subject = subject(version: Updates.shared.version)
        let body = body(details: details())
        if let url = url(subject: subject, body: body), NSWorkspace.shared.open(url) { return }
        // No app opens mailto: links. Copy the email so it can go any other way.
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString("To: \(address)\nSubject: \(subject)\n\n"
            + body.replacingOccurrences(of: "\r\n", with: "\n"), forType: .string)
        let alert = NSAlert()
        alert.messageText = "No mail app is set up"
        alert.informativeText = "The feedback email is copied. Paste it into a message to \(address)."
        alert.runModal()
    }

    private static func sysctl(_ name: String) -> String? {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctlbyname(name, &buffer, &size, nil, 0) == 0 else { return nil }
        let text = String(decoding: buffer.prefix { $0 != 0 }, as: UTF8.self).trimmingCharacters(in: .whitespaces)
        return text.isEmpty ? nil : text
    }
}
