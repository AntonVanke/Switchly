import AppKit
import SwiftUI

@main @MainActor
enum PanelAccountScrollChecks {
    struct Sample: View {
        var selection: Int?
        var count = 21

        var body: some View {
            PanelAccountScroll(selection: selection, trailingInset: 13) {
                ForEach(1...count, id: \.self) { id in
                    Color.primary.frame(height: id == selection ? 130 : 45)
                }
            }
            .padding(13)
            .frame(width: 486, height: 391)
        }
    }

    private static func findScroll(_ view: NSView) -> NSScrollView? {
        if let scroll = view as? NSScrollView { return scroll }
        for child in view.subviews {
            if let scroll = findScroll(child) { return scroll }
        }
        return nil
    }

    static func main() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        guard NSScreen.main != nil else {
            print("Account scroll checks skipped: no active display.")
            return
        }
        let view = NSHostingView(rootView: Sample(selection: 21))
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: view.fittingSize),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = view
        window.alphaValue = 0
        window.orderBack(nil)
        defer { window.orderOut(nil) }
        try await Task.sleep(for: .milliseconds(200))
        guard let scroll = findScroll(view), let document = scroll.documentView else {
            fatalError("Missing account scroll view")
        }
        precondition(scroll.scrollerStyle == NSScroller.preferredScrollerStyle)
        precondition(abs(scroll.contentView.bounds.maxY - document.bounds.maxY) < 1, "Last account clipped")
        let initial = scroll.scrollerStyle
        for style in [initial, initial == .overlay ? .legacy : .overlay, initial] {
            scroll.scrollerStyle = style
            scroll.flashScrollers()
            try await Task.sleep(for: .milliseconds(150))
            guard let bar = scroll.verticalScroller else { fatalError("Missing scroll indicator") }
            let knob = bar.convert(bar.rect(for: .knob), to: view)
            precondition(!bar.isHidden && bar.controlSize == .small)
            precondition(knob.minX >= view.bounds.width - 13 && knob.maxX <= view.bounds.width,
                         "Scroll indicator overlaps account rows or leaves the panel")
            precondition(bar.testPart(view.convert(NSPoint(x: knob.midX, y: knob.midY), to: nil)) == .knob,
                         "Thumb does not accept native drag input")
        }
        view.rootView.selection = 1
        try await Task.sleep(for: .milliseconds(200))
        precondition(abs(scroll.contentView.bounds.minY) < 1, "First account clipped")
        view.rootView = Sample(selection: nil, count: 7)
        try await Task.sleep(for: .milliseconds(200))
        precondition(document.bounds.height <= scroll.contentView.bounds.height)
        precondition(scroll.verticalScroller?.isHidden != false, "No indicator needed when all rows fit")
        print("Account list selection, scroll indicator placement, hit testing and style changes passed.")
    }
}
