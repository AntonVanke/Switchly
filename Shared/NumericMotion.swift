import SwiftUI

// Animate the rendered value, so a refresh with identical digits costs no animation.
private struct NumberChange<Value: Equatable>: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let value: Value
    let isText: Bool

    func body(content: Content) -> some View {
        content
            .contentTransition(isText && !reduceMotion ? .numericText() : .identity)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.34), value: value)
    }
}

extension View {
    func changingNumber<Value: Equatable>(_ value: Value) -> some View {
        monospacedDigit().modifier(NumberChange(value: value, isText: true))
    }

    func changingBar<Value: Equatable>(_ value: Value) -> some View {
        modifier(NumberChange(value: value, isText: false))
    }
}

struct TokenAmount: View {
    let count: Int64?
    var unit = false

    init(_ count: Int64?, unit: Bool = false) {
        self.count = count
        self.unit = unit
    }

    var body: some View {
        let digits = tokenCount(count)
        let precise = count.map { $0.formatted() + " Token" } ?? "-"
        Text(digits + (unit && count != nil ? " Token" : ""))
            .changingNumber(digits)
            .lineLimit(1)
            .help(precise)
            .accessibilityLabel(precise)
    }
}
