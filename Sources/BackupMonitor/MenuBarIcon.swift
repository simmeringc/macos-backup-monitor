import AppKit

/// The menu bar icon: the Backblaze flame, plus a colored dot when something needs attention.
/// Healthy is a plain template image, so macOS tints it exactly like other menu bar icons.
@MainActor
enum MenuBarIcon {
    static let mask: NSImage? = Bundle.main.url(forResource: "MenuBarFlame", withExtension: "png")
        .flatMap(NSImage.init(contentsOf:))

    private static var cache: [BackupModel.Health: NSImage] = [:]

    static func image(for health: BackupModel.Health) -> NSImage {
        if let cached = cache[health] { return cached }
        let image = render(dot: dotColor(health))
        cache[health] = image
        return image
    }

    private static func dotColor(_ health: BackupModel.Health) -> NSColor? {
        switch health {
        case .healthy: nil
        case .running: .systemBlue
        case .warning, .late: .systemOrange
        case .failing: .systemRed
        case .unknown: .systemGray
        }
    }

    private static func render(dot: NSColor?) -> NSImage {
        // The mask is cropped to the flame, so the icon is exactly as wide as the flame (plus the
        // dot's overhang when one is shown). Height matches standard menu bar glyphs.
        let height: CGFloat = 16
        let aspect = mask.map { $0.size.width / $0.size.height } ?? 0.6
        let flameWidth = (height * aspect).rounded(.up)
        let dotRadius: CGFloat = 3.25, ring: CGFloat = 1.25
        let size = NSSize(width: flameWidth + (dot == nil ? 0 : dotRadius), height: height)
        let image = NSImage(size: size, flipped: false) { _ in
            let flame = NSRect(x: 0, y: 0, width: flameWidth, height: height)
            if let mask {
                mask.draw(in: flame)
            } else {
                NSImage(systemSymbolName: "flame.fill", accessibilityDescription: nil)?.draw(in: flame)
            }
            if dot != nil {
                // Recolor the flame for the current menu bar appearance; the image is not a template.
                NSColor.textColor.set()   // solid, like template icons (labelColor is slightly transparent)
                flame.fill(using: .sourceAtop)
            }
            if let dot {
                let center = NSPoint(x: size.width - dotRadius, y: dotRadius + 0.5)
                // Knock a clear ring out of the flame so the dot stays legible.
                NSGraphicsContext.current?.compositingOperation = .clear
                let outer = dotRadius + ring
                NSBezierPath(ovalIn: NSRect(x: center.x - outer, y: center.y - outer, width: outer * 2, height: outer * 2)).fill()
                NSGraphicsContext.current?.compositingOperation = .sourceOver
                dot.setFill()
                NSBezierPath(ovalIn: NSRect(x: center.x - dotRadius, y: center.y - dotRadius, width: dotRadius * 2, height: dotRadius * 2)).fill()
            }
            return true
        }
        image.isTemplate = (dot == nil)
        return image
    }
}
