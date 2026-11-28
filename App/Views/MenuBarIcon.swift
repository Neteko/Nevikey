import AppKit

/// Menu bar icon: "V" or "E" in a rounded square (filled when active, outlined when excluded),
/// with a warning exclamation mark next to it if Secure Input is actively blocking input.
@MainActor
enum MenuBarIcon {
    private static var cache: [Int: NSImage] = [:]

    static func image(vietnamese: Bool, excluded: Bool = false, blocked: Bool = false) -> NSImage {
        let key = (vietnamese ? 1 : 0) | (excluded ? 2 : 0) | (blocked ? 4 : 0)
        if let cached = cache[key] { return cached }

        let size = NSSize(width: blocked ? 24 : 18, height: 16)
        let image = NSImage(size: size, flipped: false) { _ in
            let box = NSRect(x: 1, y: 0.75, width: 16, height: 14.5)
            let path = NSBezierPath(roundedRect: box, xRadius: 3.5, yRadius: 3.5)
            let letter = vietnamese ? "V" : "E"
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 11.5, weight: .bold),
                .foregroundColor: NSColor.black,
            ]
            let text = NSAttributedString(string: letter, attributes: attrs)
            let ts = text.size()
            let origin = NSPoint(x: box.midX - ts.width / 2, y: box.midY - ts.height / 2)

            if excluded {
                NSColor.black.setStroke()
                path.lineWidth = 1.25
                path.stroke()
                text.draw(at: origin)
            } else {
                NSColor.black.setFill()
                path.fill()
                NSGraphicsContext.current?.compositingOperation = .destinationOut
                text.draw(at: origin)
            }

            if blocked {
                NSGraphicsContext.current?.compositingOperation = .sourceOver
                let warnAttrs: [NSAttributedString.Key: Any] = [
                    .font: NSFont.systemFont(ofSize: 11.5, weight: .heavy),
                    .foregroundColor: NSColor.black,
                ]
                let bang = NSAttributedString(string: "!", attributes: warnAttrs)
                let bs = bang.size()
                bang.draw(at: NSPoint(x: 19, y: (16 - bs.height) / 2))
            }
            return true
        }
        image.isTemplate = true
        cache[key] = image
        return image
    }
}
