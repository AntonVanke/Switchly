import SwiftUI

struct CurrentAccountBadge: View {
    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
            Text("当前登录")
        }
        .font(.caption.weight(.semibold))
        .padding(.horizontal, 5).padding(.vertical, 1)
        .background(.green.opacity(0.15), in: Capsule())
        .fixedSize()
        .accessibilityElement(children: .combine)
    }
}
