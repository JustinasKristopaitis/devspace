// Renders the DevSpace app icon into an .iconset folder: swift Scripts/make-icon.swift <out.iconset>
import AppKit

let out = URL(fileURLWithPath: CommandLine.arguments[1])
try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)

func render(_ size: CGFloat) -> Data {
    let image = NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
        let inset = rect.insetBy(dx: size * 0.08, dy: size * 0.08)
        let shape = NSBezierPath(roundedRect: inset, xRadius: size * 0.2, yRadius: size * 0.2)
        NSGradient(colors: [NSColor(red: 0.10, green: 0.13, blue: 0.20, alpha: 1), NSColor(red: 0.05, green: 0.07, blue: 0.11, alpha: 1)])!
            .draw(in: shape, angle: -90)

        // Disk gauge: a ring that is mostly used, with a green "freed" arc.
        let center = NSPoint(x: rect.midX, y: rect.midY)
        let radius = size * 0.26
        let width = size * 0.085
        func arc(from: CGFloat, to: CGFloat, color: NSColor) {
            let path = NSBezierPath()
            path.appendArc(withCenter: center, radius: radius, startAngle: from, endAngle: to, clockwise: true)
            path.lineWidth = width
            path.lineCapStyle = .round
            color.setStroke()
            path.stroke()
        }
        arc(from: 90, to: -270, color: NSColor.white.withAlphaComponent(0.12))
        arc(from: 90, to: -150, color: NSColor(red: 0.98, green: 0.62, blue: 0.22, alpha: 1))
        arc(from: -170, to: -255, color: NSColor(red: 0.30, green: 0.85, blue: 0.48, alpha: 1))

        let config = NSImage.SymbolConfiguration(pointSize: size * 0.2, weight: .bold)
        if let symbol = NSImage(systemSymbolName: "sparkles", accessibilityDescription: nil)?.withSymbolConfiguration(config) {
            let tinted = NSImage(size: symbol.size, flipped: false) { r in
                symbol.draw(in: r)
                NSColor.white.set()
                r.fill(using: .sourceAtop)
                return true
            }
            tinted.draw(in: NSRect(x: center.x - symbol.size.width / 2, y: center.y - symbol.size.height / 2,
                                   width: symbol.size.width, height: symbol.size.height))
        }
        return true
    }
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size), pixelsHigh: Int(size), bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    image.draw(in: NSRect(x: 0, y: 0, width: size, height: size))
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

for base in [16, 32, 128, 256, 512] {
    try! render(CGFloat(base)).write(to: out.appendingPathComponent("icon_\(base)x\(base).png"))
    try! render(CGFloat(base * 2)).write(to: out.appendingPathComponent("icon_\(base)x\(base)@2x.png"))
}
