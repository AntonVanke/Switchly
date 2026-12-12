import AppKit

extension WebAvatarBadge {
    @MainActor
    func image(size: CGFloat = 28) -> NSImage {
        let hex = UInt32(color.dropFirst(), radix: 16)!
        let r = CGFloat((hex >> 16) & 255) / 255
        let g = CGFloat((hex >> 8) & 255) / 255
        let b = CGFloat(hex & 255) / 255
        let background = NSColor(srgbRed: r, green: g, blue: b, alpha: 1)
        let foreground: NSColor = 0.299 * r + 0.587 * g + 0.114 * b > 0.74 ? .black : .white
        let text = initials as NSString
        return NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
            background.setFill()
            NSBezierPath(ovalIn: rect).fill()
            let fontSize = rect.height * 0.45
            var attributes: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: fontSize, weight: .medium),
                .foregroundColor: foreground
            ]
            let measured = text.size(withAttributes: attributes)
            let width = rect.width * 0.82
            if measured.width > width {
                attributes[.font] = NSFont.systemFont(ofSize: fontSize * width / measured.width, weight: .medium)
            }
            let bounds = text.size(withAttributes: attributes)
            text.draw(at: NSPoint(x: rect.midX - bounds.width / 2, y: rect.midY - bounds.height / 2),
                      withAttributes: attributes)
            return true
        }
    }
}
