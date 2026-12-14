import SwiftUI

struct StatusInfoBadge: View {
    enum Content {
        case account(NSImage, Int?)
        case activity(ActivityIndicator)
    }

    let content: Content
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var width: CGFloat {
        switch content {
        case .account: 70
        case .activity: 96
        }
    }

    var body: some View {
        HStack(spacing: 4) {
            switch content {
            case .account(let image, let remaining):
                Image(nsImage: image)
                Text(remaining.map { "\($0)%" } ?? "–")
                    .font(.system(size: 13, weight: .semibold, design: .rounded).monospacedDigit())
                    .contentTransition(.numericText(value: Double(remaining ?? 0)))
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: remaining)
            case .activity(let status):
                Image(systemName: status.kind.symbol)
                    .foregroundStyle(status.kind.tint)
                    .font(.system(size: 13, weight: .semibold))
                Text(status.title).font(.system(size: 12, weight: .medium))
                if status.count > 1 || status.kind == .waiting || status.running > 0 {
                    Text(status.count > 99 ? "99+" : "\(status.count)")
                        .font(.system(size: 12, weight: .bold, design: .rounded).monospacedDigit())
                        .contentTransition(.numericText(value: Double(status.count)))
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: status.count)
                }
            }
        }
        .foregroundStyle(.primary)
        .lineLimit(1).minimumScaleFactor(0.83)
        .frame(width: width - 6, height: 20)
        .frame(width: width)
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }
}

final class StatusInfoView: NSHostingView<StatusInfoBadge> {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
