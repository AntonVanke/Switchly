import AppKit

// Keep a local, selectable copy if the desktop changes conversations or receives
// another edit during submission. Closing this window releases the copy.
@MainActor
final class DesktopDraftRecovery: NSObject, NSWindowDelegate {
    private static let shared = DesktopDraftRecovery()
    private var windows = [NSWindow]()

    static func show(_ text: String) {
        let frame = NSRect(x:0, y:0, width:480, height:230)
        let window = NSWindow(contentRect:frame, styleMask:[.titled,.closable,.resizable],
                              backing:.buffered, defer:false)
        window.title = "Mac 输入框已变化，原草稿可在此复制"
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.delegate = shared
        shared.windows.append(window)
        let scroll = NSTextView.scrollableTextView()
        let field = scroll.documentView as! NSTextView
        field.isEditable = false
        field.isSelectable = true
        field.textContainerInset = NSSize(width:12,height:12)
        field.font = .systemFont(ofSize:NSFont.systemFontSize)
        field.string = text
        window.contentView = scroll
        window.center()
        window.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        windows.removeAll { $0 === window }
    }
}
