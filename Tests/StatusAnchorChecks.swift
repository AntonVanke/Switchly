import AppKit

@main enum StatusAnchorChecks {
    struct CheckFailure: Error { let message: String }

    @MainActor static func main() throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        guard let screen = NSScreen.main, screen.visibleFrame.width >= 600 else {
            print("Status anchor geometry check skipped: no suitable active display.")
            return
        }
        let center = NSPoint(x: screen.visibleFrame.midX, y: screen.visibleFrame.maxY - 72)
        func host(at x: CGFloat) -> NSWindow {
            let rect = NSRect(x: x, y: center.y, width: 26, height: 25)
            let window = NSWindow(contentRect: rect, styleMask: .borderless, backing: .buffered, defer: false)
            window.contentView = NSButton(frame: NSRect(origin: .zero, size: rect.size))
            window.alphaValue = 0
            window.orderBack(nil)
            return window
        }
        let first = host(at: center.x - 40)
        let replacement = host(at: center.x - 80)
        var source = first
        let popover = NSPopover()
        popover.animates = false
        let content = NSViewController()
        content.view = NSView(frame: NSRect(x: 0, y: 0, width: 270, height: 180))
        content.preferredContentSize = content.view.frame.size
        popover.contentViewController = content
        let anchor = StatusPopoverAnchor(panel: popover) { source.contentView }
        defer {
            anchor.stop()
            popover.close()
            first.orderOut(nil)
            replacement.orderOut(nil)
        }
        anchor.show()
        guard let panelWindow = content.view.window else { throw CheckFailure(message: "Popover did not open") }
        panelWindow.alphaValue = 0
        // Keep both hosts well inside the visible frame: the native arrow is
        // centered there. A screen edge may legitimately offset the arrow.
        func checkAlignment(_ label: String) throws {
            let timeout = Date().addingTimeInterval(2)
            repeat {
                guard popover.isShown, content.view.window === panelWindow else {
                    throw CheckFailure(message: "Popover closed or was replaced during " + label)
                }
                let button = source.contentView!
                let onScreen = source.convertToScreen(button.convert(button.bounds, to: nil))
                if abs(panelWindow.frame.midX - onScreen.midX) <= 1 { return }
                RunLoop.main.run(until: Date().addingTimeInterval(0.02))
            } while Date() < timeout
            throw CheckFailure(message: "Popover no longer tracks button after " + label)
        }
        try checkAlignment("first presentation")
        first.setFrameOrigin(NSPoint(x: center.x + 66, y: center.y))
        try checkAlignment("moving the menu extra")
        (first.contentView as? NSButton)?.image = NSImage(systemSymbolName: "person.crop.circle", accessibilityDescription: nil)
        content.preferredContentSize = NSSize(width: 330, height: 260)
        popover.contentSize = content.preferredContentSize
        try checkAlignment("image and panel size changes")
        source = replacement
        try checkAlignment("replacement of the status item host")
        print("Status anchor checks passed: movement, image change, content resize and host replacement.")
    }
}
