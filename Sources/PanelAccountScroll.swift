import AppKit
import SwiftUI

struct PanelAccountScroll<Rows: View>: View {
    let selection: Int?
    let trailingInset: CGFloat
    @ViewBuilder var rows: () -> Rows

    var body: some View {
        GeometryReader { pane in
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 2, content: rows)
                        .frame(width: pane.size.width)
                        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                        .background(AccountScrollStyle().frame(width: 0, height: 0))
                }
                // Give the scroller the panel margin without widening the account columns.
                .padding(.trailing, -trailingInset)
                .onChange(of: selection, initial: true) { _, id in
                    if let id { proxy.scrollTo(id) }
                }
            }
        }
    }
}

/// Keep the system's overlay behavior and slim down the always-visible mouse scroller.
private struct AccountScrollStyle: NSViewRepresentable {
    final class Marker: NSView {
        private var styleChange: NSKeyValueObservation?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            styleChange = nil
            guard window != nil else { return }
            styleChange = enclosingScrollView?.observe(\.scrollerStyle) { [weak self] _, _ in
                Task { @MainActor in self?.apply() }
            }
            apply()
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        func apply() {
            guard let scroll = enclosingScrollView, let bar = scroll.verticalScroller else { return }
            if scroll.scrollerStyle == .legacy, !(bar is AccountScroller) {
                let scroller = AccountScroller(frame: bar.frame)
                scroller.controlSize = .small
                scroll.verticalScroller = scroller
                scroll.reflectScrolledClipView(scroll.contentView)
            } else if bar.controlSize != .small {
                bar.controlSize = .small
            }
        }
    }

    func makeNSView(context: Context) -> Marker { Marker() }
    func updateNSView(_ marker: Marker, context: Context) { marker.apply() }
}

private final class AccountScroller: NSScroller {
    override class var isCompatibleWithOverlayScrollers: Bool { true }

    override func drawKnobSlot(in slotRect: NSRect, highlight flag: Bool) {
        if scrollerStyle == .overlay { super.drawKnobSlot(in: slotRect, highlight: flag) }
    }

    override func drawKnob() {
        guard scrollerStyle == .legacy else { return super.drawKnob() }
        let knob = rect(for: .knob)
        let width: CGFloat = isHighlighted ? 6 : 4
        let box = NSRect(x: (knob.midX - width / 2).rounded(), y: knob.minY, width: width, height: knob.height)
        let strong = isHighlighted || NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        NSColor.labelColor.withAlphaComponent(strong ? 0.55 : 0.28).setFill()
        NSBezierPath(roundedRect: box, xRadius: width / 2, yRadius: width / 2).fill()
    }
}
