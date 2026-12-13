import CryptoKit
import Foundation

struct RemoteRecent {
    typealias Object = [String: Any]
    private struct Entry {
        let id: String
        let bytes: Data

        init?(_ item: Object) {
            guard let id = item["id"] as? String, id.utf8.count < 192,
                  let kind = item["kind"] as? String,
                  ["user","assistant","image","activity","question","error","approval"].contains(kind) else { return nil }
            if kind == "approval" && item["answered"] == nil { return nil }
            if kind == "question" {
                guard let questions = item["questions"] as? [Object], !questions.isEmpty,
                      questions.allSatisfy({ $0["isSecret"] as? Bool != true && $0["question"] is String }) else { return nil }
            }
            var row = item.filter { ["id","kind","title","category","files","answers","answered","replyTo","questions","blocks"].contains($0.key) }
            let text = item["text"] as? String ?? ""
            row["text"] = text.contains("data:image/") ? "" : clip(text, 256_000)
            if let detail = item["detail"] as? String { row["detail"] = clip(detail, 8_192) }
            for key in ["resource","detailKey"] {
                if let token = item[key] as? String, UUID(uuidString:token) != nil { row[key] = token }
            }
            if let files = item["attachments"] as? [Object] {
                row["attachments"] = files.compactMap { file -> [String:String]? in
                    guard let name = file["name"] as? String else { return nil }
                    var result = ["name":clip(name,512)]
                    if let key = file["resource"] as? String, UUID(uuidString:key) != nil { result["resource"] = key }
                    return result
                }
            }
            guard let data = try? RemoteRecent.json(row), data.count < 512 << 10 else { return nil }
            self.id = id
            self.bytes = data
        }
    }

    private struct Page {
        var meta: Object
        var items: [Entry]
    }

    private var threads: [Object] = []
    private var pages: [String: Page] = [:]
    private var order: [String] = []
    private var lastSeen = Date.distantPast
    private var digest: SHA256.Digest?
    private var lastSent = Date.distantPast

    private static func json(_ object: Any) throws -> Data {
        try JSONSerialization.data(withJSONObject:object, options:[.sortedKeys,.withoutEscapingSlashes])
    }

    private static func clip(_ value: String, _ maxBytes: Int) -> String {
        guard value.utf8.count > maxBytes else { return value }
        return String(decoding:value.utf8.prefix(maxBytes - 3),as:UTF8.self) + "…"
    }

    mutating func record(method: String, params: Object, result: Object) -> Bool {
        guard method == "threads" || method == "thread", params["cursor"] as? String == nil else { return false }
        let refresh = Date().timeIntervalSince(lastSent) > 600
        lastSeen = Date()
        if result["unchanged"] as? Bool == true { return refresh }
        if method == "threads", let rows = result["threads"] as? [Object] {
            threads = rows.prefix(80).compactMap { row in
                guard let id = row["id"] as? String, UUID(uuidString:id) != nil else { return nil }
                var result = row.filter { ["id","state","updatedAt","startedAt","durationMs"].contains($0.key) }
                result["title"] = Self.clip(row["title"] as? String ?? "",240)
                result["project"] = Self.clip(row["project"] as? String ?? "",128)
                result["snippet"] = Self.clip(row["snippet"] as? String ?? "",384)
                return result
            }
            return true
        }
        guard let id = params["threadId"] as? String, UUID(uuidString:id) != nil,
              let rows = result["items"] as? [Object] else { return false }
        let warm = params["prefetch"] as? Bool == true
        var items: [Entry]
        if let keys = result["order"] as? [String] {
            var known = [String:Entry]()
            for row in pages[id]?.items ?? [] { known[row.id] = row }
            for row in rows {
                if let key = row["id"] as? String { known[key] = Entry(row) }
            }
            items = keys.compactMap { known[$0] }
        } else { items = rows.compactMap(Entry.init) }
        let summary = threads.first { $0["id"] as? String == id }
        if warm {
            guard let first = items.first else { return refresh }
            if let old = pages[id]?.items, let start = old.firstIndex(where: { $0.id == first.id }) {
                items = Array(old[..<start]) + items
            }
        }
        var meta = result.filter { ["state","model","fast","depth","startedAt","durationMs"].contains($0.key) }
        meta["state"] = (warm ? summary?["state"] as? String : nil) ?? result["state"] as? String ?? "idle"
        meta["project"] = Self.clip(result["project"] as? String ?? summary?["project"] as? String ?? "",128)
        pages[id] = Page(meta:meta,items:Array(items.suffix(600)))
        order.removeAll { $0 == id }
        if warm {
            let ranked = threads.compactMap { $0["id"] as? String }
            let rank = ranked.firstIndex(of: id) ?? ranked.count
            let index = order.firstIndex { (ranked.firstIndex(of: $0) ?? ranked.count) < rank }
            order.insert(id, at: index ?? order.endIndex)
        } else { order.append(id) }
        if order.count > 24 { pages[order.removeFirst()] = nil }
        return true
    }

    mutating func event(_ value: Object) -> Bool {
        guard value["event"] as? String == "thread", let id = value["threadId"] as? String,
              Date().timeIntervalSince(lastSeen) < 1800, var page = pages[id] else { return false }
        let item = (value["item"] as? Object).flatMap(Entry.init)
        let status = value["state"] as? String ?? page.meta["state"] as? String ?? "idle"
        guard item != nil || status != page.meta["state"] as? String else { return false }
        if let item {
            if let i = page.items.firstIndex(where: { $0.id == item.id }) { page.items[i] = item }
            else { page.items.append(item) }
            if page.items.count > 600 { page.items.removeFirst() }
        }
        page.meta["state"] = status
        for key in ["durationMs","startedAt"] where value[key] != nil { page.meta[key] = value[key] }
        pages[id] = page
        if let i = threads.firstIndex(where: { $0["id"] as? String == id }) {
            threads[i]["state"] = status
            threads[i]["updatedAt"] = Date().timeIntervalSince1970
        }
        return true
    }

    mutating func encode(limit: Int = 128 << 10) throws -> Data? {
        let maxRaw = min(limit, 2 << 20) / 4 * 3 - 128
        var titles = threads
        var list = try Self.json(titles)
        while list.count > maxRaw / 2 && !titles.isEmpty {
            titles = Array(titles.prefix(titles.count / 2))
            list = try Self.json(titles)
        }
        var data = Data(#"{"threads":"#.utf8)
        data.append(list)
        data.append(Data(#","pages":{"#.utf8))
        var comma = false
        for id in order.reversed() {
            guard let page = pages[id] else { continue }
            var prefix = Data((comma ? "," : "").utf8)
            prefix.append(Data("\"\(id)\":".utf8))
            prefix.append(try Self.json(page.meta).dropLast())
            prefix.append(Data(#","items":["#.utf8))
            var space = maxRaw - data.count - prefix.count - 96
            var count = 0
            for row in page.items.reversed() {
                if row.bytes.count + 1 > space { break }
                space -= row.bytes.count + 1
                count += 1
            }
            if count == 0 { continue }
            data.append(prefix)
            for (n,row) in page.items.suffix(count).enumerated() {
                if n > 0 { data.append(44) }
                data.append(row.bytes)
            }
            data.append(Data("]}".utf8))
            comma = true
        }
        let hash = SHA256.hash(data:data)
        let now = Date()
        if hash == digest && now.timeIntervalSince(lastSent) < 600 { return nil }
        digest = hash
        lastSent = now
        data.append(Data("},\"version\":1,\"savedAt\":\(Int64(now.timeIntervalSince1970 * 1000))}".utf8))
        return data
    }
}
