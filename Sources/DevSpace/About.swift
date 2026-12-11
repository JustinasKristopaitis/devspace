import AppKit
import SwiftUI

enum About {
    static let author = "Justinas Kristopaitis"
    static let repository = URL(string: "https://github.com/JustinasKristopaitis/devspace")!

    /// The standard About panel, with who made it, where the code is and the licenses.
    @MainActor
    static func show() {
        let center = NSMutableParagraphStyle()
        center.alignment = .center
        // Label colour (not HTML/RTF credits) so the text stays readable in dark mode.
        let base: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.labelColor,
                                                   .paragraphStyle: center]
        let credits = NSMutableAttributedString(string: "Made by \(author)\n", attributes: base)
        var link = base
        link[.link] = repository
        credits.append(NSAttributedString(string: "github.com/JustinasKristopaitis/devspace", attributes: link))
        credits.append(NSAttributedString(string: "\n\nFree and open source. Updates by Sparkle.", attributes: base))
        // Empty build number: "Version 1.0.1" instead of "Version 1.0.1 (1.0.1)". The copyright line comes from Info.plist.
        NSApp.orderFrontStandardAboutPanel(options: [.credits: credits, .version: ""])
        NSApp.activate(ignoringOtherApps: true)
    }
}
