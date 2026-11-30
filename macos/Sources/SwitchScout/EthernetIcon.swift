import AppKit

/// A front-on RJ45 jack, drawn as a template image so it matches the menu bar's tint.
enum EthernetIcon {
    private static var cache: [Bool: NSImage] = [:]

    static func image(active: Bool) -> NSImage {
        if let img = cache[active] { return img }
        let img = NSImage(size: NSSize(width: 18, height: 16), flipped: true) { _ in
            NSColor.black.set()
            drawGlyph(active: active)
            return true
        }
        img.isTemplate = true
        img.accessibilityDescription = active ? "Ethernet link up" : "No Ethernet link"
        cache[active] = img
        return img
    }

    /// Draws the jack in the current colour, in an 18×16 top-left-origin space.
    /// Shared with scripts/make-icon.swift so the app icon matches the menu bar icon.
    static func drawGlyph(active: Bool) {
        // Jack opening with the latch-key slot at the bottom.
        let outline = NSBezierPath()
        outline.move(to: NSPoint(x: 1.75, y: 2))
        outline.line(to: NSPoint(x: 16.25, y: 2))
        outline.line(to: NSPoint(x: 16.25, y: 11.5))
        outline.line(to: NSPoint(x: 12, y: 11.5))
        outline.line(to: NSPoint(x: 12, y: 14.5))
        outline.line(to: NSPoint(x: 6, y: 14.5))
        outline.line(to: NSPoint(x: 6, y: 11.5))
        outline.line(to: NSPoint(x: 1.75, y: 11.5))
        outline.close()
        outline.lineWidth = 1.5
        outline.lineJoinStyle = .round
        outline.stroke()

        // The eight contact pins along the top.
        for i in 0..<8 {
            let x = 4.0 + Double(i) * 1.43
            NSRect(x: x - 0.4, y: 3.5, width: 0.8, height: 3).fill()
        }

        if !active {
            // Slash through the port, with a knock-out gap so it reads clearly at small sizes.
            let slash = NSBezierPath()
            slash.move(to: NSPoint(x: 2, y: 15))
            slash.line(to: NSPoint(x: 16, y: 1))
            slash.lineCapStyle = .round
            NSGraphicsContext.current?.compositingOperation = .clear
            slash.lineWidth = 3.5
            slash.stroke()
            NSGraphicsContext.current?.compositingOperation = .sourceOver
            slash.lineWidth = 1.5
            slash.stroke()
        }
    }
}
