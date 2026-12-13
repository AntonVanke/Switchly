import Foundation

struct GenerationStream {
    enum Signal {
        case delta(thread: String, item: String, model: String)
        case complete(thread: String, item: String, tokens: Int?)
        case end(thread: String)
        case reset
    }

    struct Reading: Equatable, Sendable {
        let model: String
        let at: Int64
        let rate: Double
    }

    struct Window {
        let model: String
        let item: String
        private(set) var count = 0
        private var times = [Int64]()

        init(model: String, item: String) {
            self.model = model
            self.item = item
        }

        mutating func append(_ ms: Int64) {
            if let previous = times.last, ms < previous || ms - previous > 1500 { times.removeAll(keepingCapacity: true) }
            count += 1
            times.append(ms)
            if times.count > 4096 { times.removeFirst(2048) }
        }

        func reading(at now: Int64, scale: Double = 1) -> Reading? {
            guard let end = times.last, (0...1500).contains(now - end),
                  let start = times.firstIndex(where: { $0 >= end - 3500 }),
                  times.count - start >= 6, end - times[start] >= 500 else { return nil }
            // N arrivals span N - 1 intervals. The first packet has no measured interval.
            let rate = Double(times.count - start - 1) * scale * 1000 / Double(end - times[start])
            return Reading(model: model, at: end, rate: rate)
        }
    }

    private var streams = [String: Window]()
    private var scales = [String: Double]()

    mutating func record(_ signal: Signal, at ms: Int64) {
        switch signal {
        case let .delta(thread, item, model):
            if streams[thread]?.item != item {
                streams[thread] = Window(model: model, item: item)
            }
            streams[thread]?.append(ms)
        case let .complete(thread, item, tokens):
            guard let window = streams[thread], window.item == item else { return }
            streams[thread] = nil
            // Packet boundaries depend on the transport. Calibrate only on complete, comparable messages.
            if let tokens, window.count >= 30 {
                let ratio = Double(tokens) / Double(window.count)
                if (0.7...1.5).contains(ratio) {
                    scales[window.model] = (scales[window.model] ?? 1) * 0.75 + ratio * 0.25
                }
            }
        case let .end(thread): streams[thread] = nil
        case .reset: streams.removeAll()
        }
    }

    func latest(at ms: Int64) -> Reading? {
        streams.values.compactMap { $0.reading(at: ms, scale: scales[$0.model] ?? 1) }.max { $0.at < $1.at }
    }
}
