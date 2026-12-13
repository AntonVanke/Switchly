import CryptoKit
import Foundation

struct RemoteRecent {
    typealias Object = [String: Any]
    private struct Text: Encodable {
        let id: String
        let kind: String
        let text: String

        init?(_ item: Object) {
            guard let id = item["id"] as? String, id.utf8.count < 192,
                  let kind = item["kind"] as? String, kind == "user" || kind == "assistant",
                  let text = item["text"] as? String, !text.isEmpty, !text.contains("data:image/") else { return nil }
            self.id = id
            self.kind = kind
            self.text = clip(text, 1500)
        }
    }

    private struct Summary: Encodable {
        let id: String
        let title: String
        let project: String
        var state: String
        var updatedAt: Double
    }

    private struct Page: Encodable {
        var project: String
        var state: String
        var items: [Text]
    }

    private struct Snapshot: Encodable {
        let version = 1
        let savedAt: Int64
        let threads: [Summary]
        let pages: [String: Page]
    }

    private var threads: [Summary] = []
    private var pages: [String: Page] = [:]
    private var order: [String] = []
    private var lastSeen = Date.distantPast
    private var digest: SHA256.Digest?
    private var lastSent = Date.distantPast

    private static func clip(_ value: String, _ maxBytes: Int) -> String {
        guard value.utf8.count > maxBytes else { return value }
        return String(decoding: value.utf8.prefix(maxBytes - 3), as: UTF8.self) + "…"
    }

    mutating func record(method: String, params: Object, result: Object) -> Bool {
        guard method == "threads" || method == "thread", params["cursor"] as? String == nil else { return false }
        let refresh = Date().timeIntervalSince(lastSent) > 600
        lastSeen = Date()
        if result["unchanged"] as? Bool == true { return refresh }
        if method == "threads", let rows = result["threads"] as? [Object] {
            threads = rows.prefix(20).compactMap { row in
                guard let id = row["id"] as? String, UUID(uuidString: id) != nil else { return nil }
                return Summary(id: id, title: Self.clip(row["title"] as? String ?? "",240),
                               project: Self.clip(row["project"] as? String ?? "",128),
                               state: row["state"] as? String ?? "idle", updatedAt: (row["updatedAt"] as? NSNumber)?.doubleValue ?? 0)
            }
            return true
        }
        guard let id = params["threadId"] as? String, UUID(uuidString: id) != nil,
              let rows = result["items"] as? [Object] else { return false }
        let items: [Text]
        if let keys = result["order"] as? [String] {
            var known: [String:Text] = [:]
            for row in pages[id]?.items ?? [] { known[row.id] = row }
            for row in rows {
                if let key = row["id"] as? String { known[key] = Text(row) }
            }
            items = keys.compactMap { known[$0] }
        } else { items = rows.compactMap(Text.init) }
        pages[id] = Page(project: Self.clip(result["project"] as? String ?? "",128),
                         state: result["state"] as? String ?? "idle",items: Array(items.suffix(12)))
        order.removeAll { $0 == id }
        order.append(id)
        if order.count > 3 { pages[order.removeFirst()] = nil }
        return true
    }

    mutating func event(_ value: Object) -> Bool {
        guard value["event"] as? String == "thread", let id = value["threadId"] as? String,
              Date().timeIntervalSince(lastSeen) < 1800, var page = pages[id] else { return false }
        let item = (value["item"] as? Object).flatMap(Text.init)
        let status = value["state"] as? String ?? page.state
        guard item != nil || status != page.state else { return false }
        if let item {
            page.items.removeAll { $0.id == item.id }
            page.items = Array((page.items+[item]).suffix(12))
        }
        page.state = status
        pages[id] = page
        if let i = threads.firstIndex(where: { $0.id == id }) {
            threads[i].state = status
            threads[i].updatedAt = Date().timeIntervalSince1970
        }
        return true
    }

    mutating func encode() throws -> Data? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        var kept = pages
        while true {
            let raw = Snapshot(savedAt: 0,threads: threads,pages: kept)
            let serialized = try encoder.encode(raw)
            if serialized.count < 95_000 {
                let hash = SHA256.hash(data: serialized)
                let now = Date()
                if hash == digest && now.timeIntervalSince(lastSent) < 600 { return nil }
                digest = hash
                lastSent = now
                return try encoder.encode(Snapshot(savedAt:Int64(now.timeIntervalSince1970 * 1000),threads:threads,pages:kept))
            }
            guard let oldest = order.first(where: { kept[$0] != nil }) else { return nil }
            kept[oldest] = nil
        }
    }
}
