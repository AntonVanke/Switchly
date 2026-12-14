import Foundation

struct StatusBarSpeed: Equatable {
    var title: String { (estimated ? "≈" : "") + number + " t/s" }
    let number: String
    let estimated: Bool
    let rate: Double?
    let stamp: Int64?
    let modelID: String?
    let description: String
    let sampleInterval: Duration

    init(_ report: GenerationSpeed?, now: Date = .now) {
        guard let report, let rate = report.latestRate(now: now), rate.isFinite, rate >= 0 else {
            number = "–"
            estimated = false
            self.rate = nil
            stamp = nil
            modelID = nil
            description = "暂无生成速度"
            sampleInterval = if let report, report.indexing { report.sampleInterval } else { .seconds(1) }
            return
        }
        self.rate = rate
        modelID = report.mostRecent?.id
        stamp = report.mostRecent?.lastAt
        estimated = report.mostRecent?.estimating == true
        let value = String(format: "%.1f", rate)
        let compact: String
        switch rate {
        case 999_950...: compact = String(format: "%.1fM", rate / 1_000_000)
        case 999.95...: compact = String(format: "%.1fk", rate / 1_000)
        default: compact = value
        }
        number = compact
        description = (estimated ? "正文流速约 " : "生成速度 ") + value + " Token/s"
        sampleInterval = report.sampleInterval
    }
}

struct StatusSpeedHistory: Equatable {
    static let capacity = 7
    private(set) var reading = StatusBarSpeed(nil)
    private(set) var rates: [Double] = []

    mutating func accept(_ next: StatusBarSpeed) {
        defer { reading = next }
        guard let rate = next.rate, let stamp = next.stamp else { rates.removeAll(); return }
        if let previous = reading.stamp, reading.modelID == next.modelID,
           stamp >= previous, stamp - previous <= 12_000 {
            if stamp == previous {
                rates[rates.count - 1] = rate
                return
            }
        } else {
            rates.removeAll(keepingCapacity: true)
        }
        rates.append(rate)
        if rates.count > Self.capacity { rates.removeFirst() }
    }

    var heights: [Double] {
        let high = max(1, rates.max() ?? 1)
        let low = (rates.min() ?? 0) * 0.8
        let pad = Array(repeating: 0.0, count: Self.capacity - rates.count)
        return pad + rates.map { 3 + 11 * ($0 - low) / (high - low) }
    }
}
