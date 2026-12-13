import Foundation

struct GenerationSpeed: Codable, Equatable, Sendable {
    enum Source: String, Codable, Sendable {
        case selected, reported, rerouted, unknown

        var label: String {
            switch self {
            case .selected: "会话所选模型"
            case .reported: "服务端返回"
            case .rerouted: "服务端重定向"
            case .unknown: "未记录模型"
            }
        }
    }

    struct Totals: Codable, Equatable, Sendable {
        var tokens: Int64 = 0
        var milliseconds: Int64 = 0
        var segments = 0

        var rate: Double? {
            guard milliseconds > 0, tokens > 0 else { return nil }
            return 1000 * Double(tokens) / Double(milliseconds)
        }

        mutating func add(_ count: Int64, _ duration: Int64) {
            tokens += count
            milliseconds += duration
            segments += 1
        }
    }

    struct Model: Codable, Equatable, Identifiable, Sendable {
        let id: String
        var source: Source = .unknown
        var lastAt: Int64 = 0
        var latest: Double?
        var sampleCount: Int?
        var estimating: Bool?
        var day = Totals()
        var history = Totals()
        var recent = Totals()
        var hours = Array(repeating: Totals(), count: 24)
        var baseline: Double?
        var slower = false

        func pulseStamp(at date: Date = .now) -> Int64? {
            guard latest != nil, (-1...8).contains(date.timeIntervalSince1970 - Double(lastAt) / 1000) else { return nil }
            return lastAt
        }
    }

    let hourStart: Int64
    let labels: [String]
    let indexing: Bool
    let models: [Model]

    var generated: [Model]?

    var prefersOutput: Bool {
        guard let output = generated?.first else { return false }
        return output.lastAt >= (models.first?.lastAt ?? 0)
    }

    var mostRecent: Model? { prefersOutput ? generated?.first : models.first }

    var sampleInterval: Duration {
        indexing ? .milliseconds(160) : .milliseconds(350)
    }

    func latestRate(now: Date = .now) -> Double? {
        guard let model = mostRecent,
              (-1...12).contains(now.timeIntervalSince1970 - Double(model.lastAt) / 1000) else { return nil }
        return model.latest
    }
}
