import SwiftUI

struct UpdateProgressView: View {
    let update: UpdateState

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(update.message ?? "正在准备更新…").fontWeight(.medium)
                Spacer(minLength: 0)
                if let download = update.download {
                    Text(sizeLabel(download)).foregroundStyle(.secondary)
                    if let fraction = download.fraction {
                        Text("\(Int(fraction * 100))%").fontWeight(.medium)
                    }
                }
            }
            .font(.callout)
            .monospacedDigit()
            ProgressView(value: update.download?.fraction)
                .progressViewStyle(.linear)
                .tint(.accentColor)
                .accessibilityLabel(update.message ?? "更新进度")
        }
        .frame(maxWidth: .infinity)
    }

    private func sizeLabel(_ download: UpdateDownloadProgress) -> String {
        let received = ByteCountFormatter.string(fromByteCount: download.received, countStyle: .file)
        guard let total = download.total else { return "已下载 " + received }
        return received + " / " + ByteCountFormatter.string(fromByteCount: total, countStyle: .file)
    }
}
