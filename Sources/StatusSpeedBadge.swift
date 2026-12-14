import SwiftUI

struct StatusSpeedBadge: View {
    var history = StatusSpeedHistory()
    var alert = false
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast

    var width: CGFloat { alert ? 112 : 95 }

    var body: some View {
        let reading = history.reading
        let digits = reading.number.count + (reading.estimated ? 1 : 0)
        HStack(spacing: 5) {
            if alert {
                Image(systemName: "exclamationmark.circle.fill")
                    .foregroundStyle(.orange).font(.system(size: 12, weight: .semibold))
            }
            if history.rates.isEmpty {
                Image(systemName: "waveform.path").font(.system(size: 15, weight: .medium)).foregroundStyle(.secondary)
            } else {
                bars
            }
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                if reading.estimated {
                    Text("≈").font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
                }
                Text(reading.number)
                    .font(.system(size: digits > 6 ? 10.5 : digits == 6 ? 12 : 13.5, weight: .semibold, design: .rounded).monospacedDigit())
                    .contentTransition(.numericText(value: reading.rate ?? 0))
                Text("t/s").font(.system(size: 10, weight: .medium))
                    .opacity(contrast == .increased ? 1 : 0.78)
            }
            .lineLimit(1)
            .fixedSize()
        }
        .foregroundStyle(.primary)
        .padding(.horizontal, 4)
        .frame(width: width, height: 20)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: history.rates)
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }

    private var bars: some View {
        let values = history.heights
        let dark = scheme == .dark
        return HStack(alignment: .bottom, spacing: 1.5) {
            ForEach(values.indices, id: \.self) { i in
                let t = Double(i) / Double(StatusSpeedHistory.capacity - 1)
                let tint = Color(hue: 0.59 - 0.15 * t, saturation: dark ? 0.66 : 0.96,
                                 brightness: dark ? 1 : 0.74 - 0.26 * t)
                Capsule()
                    .fill(values[i] == 0 ? Color.primary.opacity(0.35) : tint)
                    .frame(width: 2, height: max(2, values[i]))
            }
        }
        .frame(height: 14, alignment: .bottom)
        .fixedSize()
    }
}

final class StatusSpeedView: NSHostingView<StatusSpeedBadge> {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
