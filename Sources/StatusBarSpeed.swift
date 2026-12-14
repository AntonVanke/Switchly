import Foundation

struct StatusBarSpeed: Equatable {
    let title: String
    let description: String
    let sampleInterval: Duration

    init(_ report: GenerationSpeed?, now: Date = .now) {
        guard let report, let rate = report.latestRate(now: now) else {
            title = "– t/s"
            description = "暂无生成速度"
            sampleInterval = if let report, report.indexing { report.sampleInterval } else { .seconds(1) }
            return
        }
        let estimated = report.mostRecent?.estimating == true
        let value = String(format: "%.1f", rate)
        let compact: String
        switch rate {
        case 999_950...: compact = String(format: "%.1fM", rate / 1_000_000)
        case 999.95...: compact = String(format: "%.1fk", rate / 1_000)
        default: compact = value
        }
        title = (estimated ? "≈" : "") + compact + " t/s"
        description = (estimated ? "正文流速约 " : "生成速度 ") + value + " Token/s"
        sampleInterval = report.sampleInterval
    }
}
