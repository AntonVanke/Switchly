import AppKit

/// Menu extras can shift when another application quits or launches. The
/// button's bounds stay the same while its anchor moves on screen.
@MainActor
final class StatusPopoverAnchor {
    private weak var panel: NSPopover?
    private let source: () -> NSView?
    private var screenRect: NSRect?
    private weak var sourceWindow: NSWindow?
    private var timer: Timer?

    init(panel: NSPopover, source: @escaping () -> NSView?) {
        self.panel = panel
        self.source = source
    }

    func show() {
        guard let panel, let view = source(), let window = view.window else { return }
        screenRect = window.convertToScreen(view.convert(view.bounds, to: nil))
        sourceWindow = window
        panel.show(relativeTo: .zero, of: view, preferredEdge: .minY)
        guard panel.isShown, timer == nil else { return }
        // Status-item hosts do not consistently send NSWindow.didMove when the
        // system reorders them. Sample only while the popover is on screen.
        let timer = Timer(timeInterval: 0.15, repeats: true) { [weak self] timer in
            guard let self else { timer.invalidate(); return }
            MainActor.assumeIsolated {
                guard self.panel?.isShown == true else { self.stop(); return }
                self.follow()
            }
        }
        self.timer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func follow() {
        guard let panel, let view = source(), let window = view.window else { return }
        let rect = window.convertToScreen(view.convert(view.bounds, to: nil))
        guard rect != screenRect || sourceWindow !== window else { return }
        screenRect = rect
        sourceWindow = window
        panel.show(relativeTo: .zero, of: view, preferredEdge: .minY)
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        screenRect = nil
        sourceWindow = nil
    }
}
