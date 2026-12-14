import Foundation

struct SessionUsageReport: Codable, Equatable, Sendable {
    var today: String
    var partial: Bool
    var sessions: [SessionUsageRow]
}

struct SessionUsageRow: Identifiable, Codable, Equatable, Sendable {
    var id: String
    var title: String
    var project: String
    // One slice per local day and turn, newest first. Filter before merging.
    var turns: [SessionUsageTurn]

    static func combined(_ slices: [SessionUsageTurn]) -> [SessionUsageTurn] {
        var rows: [SessionUsageTurn] = []
        var positions: [String: Int] = [:]
        for slice in slices {
            if let i = positions[slice.id] {
                rows[i].add(tokens: slice.tokens, input: slice.input, cached: slice.cached, output: slice.output)
            } else {
                positions[slice.id] = rows.count
                rows.append(slice)
            }
        }
        return rows
    }
}

struct SessionUsageTurn: Identifiable, Codable, Equatable, Sendable {
    var id: String
    var title: String
    var timestamp: Int64
    var day: String
    var tokens: Int64
    // Cached input is a subset of input. Reasoning is already included in output.
    var input: Int64?
    var cached: Int64?
    var output: Int64?

    mutating func add(tokens: Int64, input: Int64?, cached: Int64?, output: Int64?) {
        self.tokens += tokens
        if let input { self.input? += input } else { self.input = nil }
        if let cached { self.cached? += cached } else { self.cached = nil }
        if let output { self.output? += output } else { self.output = nil }
    }
}
