import CryptoKit
import Foundation

// A persistent desktop turn treats even a queue shortcut as a live steering input.
// Keep the request outside the editor until that exact turn has completed.
@MainActor
final class RemoteFollowQueue {
    typealias Object = [String: Any]
    struct Entry: Codable {
        enum State: String, Codable { case waiting, submitting, uncertain }
        let device: String
        let thread: String
        let client: String
        let token: String
        var text: String
        let files: [URL]
        var state: State = .waiting
        var issue: String?

        func summary(owned: Bool, active: Bool, first: Bool) -> Object {
            let available = owned && state == .waiting
            var result: Object = [
                "token":token, "text":text, "local":true,
                "attachments":files.map(RemoteUpload.displayName),
                "canEdit":available, "canCancel":owned && state != .submitting,
                "canSteer":active && available, "canReorder":available,
                "canStart":first && !active && available, "uncertain":state == .uncertain
            ]
            if owned { result["clientMessageId"] = client }
            result["issue"] = state == .submitting ? "正在提交" : issue
            return result
        }
    }

    // Authorization to submit once lives only as long as the current desktop session.
    private struct Anchor {
        var turn: String
        let owner: DesktopOwner
        let account: Int?
        var previous: (turn:String, until:ContinuousClock.Instant)?
    }
    private var batches = [String:[Entry]]()
    private var anchors = [String:Anchor]()
    private let awaitingReceipt = "等待队列中的消息确认"
    private let paused = "队列已暂停，请核对后手动发送"
    private let root: URL
    private var keys = [String:SymmetricKey]()
    private var stale: RemoteCodexError { .detail("待发消息已变化，请重新查看队列") }
    private var unavailable: RemoteCodexError { .detail("Mac 无法保存待发消息，请检查本机存储") }

    init(root: URL = URL.applicationSupportDirectory.appendingPathComponent("Switchly/FollowUps",isDirectory:true)) {
        self.root = root
    }

    private func file(_ device: String) -> URL {
        let name = SHA256.hash(data:Data(device.utf8)).map { String(format:"%02x",$0) }.joined()
        return root.appendingPathComponent(name + ".queue")
    }

    func connect(_ device: String, key: Data) {
        guard keys[device] == nil else { return }
        let secret = HKDF<SHA256>.deriveKey(inputKeyMaterial:SymmetricKey(data:key),
            salt:Data(device.utf8),info:Data("Switchly.FollowUps.v1".utf8),outputByteCount:32)
        let url = file(device)
        if FileManager.default.fileExists(atPath:url.path) {
            do {
                let sealed = try AES.GCM.SealedBox(combined:Data(contentsOf:url))
                let data = try AES.GCM.open(sealed,using:secret)
                let saved = try JSONDecoder().decode([Entry].self,from:data)
                guard saved.allSatisfy({ $0.device == device && batches[$0.thread] == nil }) else { return }
                for var entry in saved {
                    if entry.state != .waiting {
                        entry.state = .uncertain
                        entry.issue = "请在原对话核对，未自动重发"
                    } else { entry.issue = "Mac 已重启，请核对后手动发送" }
                    batches[entry.thread,default:[]].append(entry)
                }
            } catch { return }
        }
        keys[device] = secret
    }

    func relink(_ previous:String, to device:String, key:Data) throws {
        let existing = batches.values.flatMap { $0 }.filter { $0.device == previous }
        guard !existing.isEmpty else {
            if keys[previous] == nil && FileManager.default.fileExists(atPath:file(previous).path) { throw unavailable }
            remove(previous)
            return
        }
        guard !existing.contains(where:{ $0.state == .submitting }) else {
            throw RemoteCodexError.detail("待发消息正在提交，请稍后重新配对")
        }
        let next = existing.map {
            Entry(device:device,thread:$0.thread,client:$0.client,token:$0.token,text:$0.text,files:$0.files,
                  state:$0.state,issue:"已重新配对，请核对后手动处理")
        }
        connect(device,key:key)
        do { try write(next,device:device) }
        catch { keys[device] = nil; throw error }
        remove(previous)
        for row in next { batches[row.thread,default:[]].append(row) }
    }

    func remove(_ device: String) {
        for (id,rows) in batches where rows.first?.device == device {
            anchors[id] = nil
            batches[id] = nil
        }
        keys[device] = nil
        try? FileManager.default.removeItem(at:file(device))
    }

    private func save(_ thread: String, _ rows: [Entry], device:String) throws {
        let entries = batches.filter { $0.key != thread && $0.value.first?.device == device }.values.flatMap { $0 } + rows
        try write(entries,device:device)
        batches[thread] = rows.isEmpty ? nil : rows
        if rows.isEmpty { anchors[thread] = nil }
    }

    private func write(_ entries:[Entry], device:String) throws {
        guard let key = keys[device] else { throw unavailable }
        do {
            try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
            let data = try JSONEncoder().encode(entries)
            guard data.count <= 8 << 20, let sealed = try AES.GCM.seal(data,using:key).combined else { throw unavailable }
            try sealed.write(to:file(device),options:.atomic)
        } catch { throw unavailable }
    }

    func items(_ id: String) -> [Entry] { batches[id] ?? [] }
    func waitingTurn(_ id:String) -> String? { anchors[id]?.turn }
    var armedThreads: Set<String> {
        Set(anchors.keys.filter { id in items(id).allSatisfy { $0.state == .waiting } })
    }

    func append(thread:String, turn:String, owner:DesktopOwner, account:Int?, device:String,
                client:String, text:String, files:[URL]) throws -> String {
        var rows = items(thread)
        if let existing = rows.first(where: { $0.client == client }) {
            guard existing.device == device, existing.text == text, existing.files == files else { throw stale }
            return existing.token
        }
        if let first = rows.first, first.device != device {
            throw RemoteCodexError.detail("另一台手机已在此对话排队")
        }
        if let anchor = anchors[thread],
           anchor.turn != turn || anchor.owner != owner || anchor.account != account {
            throw RemoteCodexError.detail("桌面任务或账号已变化，请核对待发消息")
        }
        guard !turn.isEmpty, !text.isEmpty || !files.isEmpty, rows.count < 64 else {
            throw RemoteCodexError.detail("请检查消息内容和待发队列")
        }
        let token = "follow-" + UUID().uuidString
        let first = rows.isEmpty
        let issue = !first && anchors[thread] == nil ? paused :
            rows.contains(where: { $0.state == .uncertain }) ? awaitingReceipt : nil
        rows.append(Entry(device:device,thread:thread,client:client,token:token,text:text,files:files,issue:issue))
        try save(thread,rows,device:device)
        // Appending is safe during reconciliation. It must never rearm a stopped or restored queue.
        if first { anchors[thread] = Anchor(turn:turn,owner:owner,account:account) }
        return token
    }

    func manage(_ thread:String, device:String, token:String, params:Object) throws {
        var rows = items(thread)
        guard let i = rows.firstIndex(where: { $0.token == token && $0.device == device }),
              rows.allSatisfy({ $0.state != .submitting }) else { throw stale }
        var discardedUnconfirmed = false
        switch params["action"] as? String {
        case "cancel": discardedUnconfirmed = rows.remove(at:i).state == .uncertain
        case "edit":
            guard rows[i].state == .waiting, rows[i].text == params["expectedText"] as? String,
                  let text = (params["text"] as? String)?.trimmingCharacters(in:.whitespacesAndNewlines),
                  !text.isEmpty || !rows[i].files.isEmpty else { throw stale }
            rows[i].text = text
        case "reorder":
            guard let direction = params["direction"] as? String, ["up","down"].contains(direction),
                  params["order"] as? [String] == rows.map(\.token) else { throw stale }
            let other = i + (direction == "up" ? -1 : 1)
            guard rows.indices.contains(other), rows[i].state == .waiting, rows[other].state == .waiting else { throw stale }
            rows.swapAt(i,other)
        default: throw stale
        }
        try save(thread,rows,device:device)
        if discardedUnconfirmed { pause(thread,paused) }
    }

    func pause(_ thread:String, _ reason:String) {
        anchors[thread] = nil
        guard var rows = batches[thread] else { return }
        for i in rows.indices where rows[i].state == .waiting { rows[i].issue = reason }
        batches[thread] = rows
    }

    func pauseAll() {
        for thread in Array(anchors.keys) { pause(thread,"桌面连接已变化，请核对后手动发送") }
    }

    func ready(_ id:String, timeline:DesktopTimeline, owner:DesktopOwner?, account:Int?, desktopQueued:Bool) -> Bool {
        guard let anchor = anchors[id], let rows = batches[id], rows.allSatisfy({ $0.state == .waiting }) else { return false }
        guard owner == anchor.owner, account == anchor.account, !desktopQueued else {
            pause(id,"桌面任务或队列已变化，请核对后手动发送")
            return false
        }
        if let previous = anchor.previous, timeline.turn == previous.turn, previous.until > .now { return false }
        guard timeline.turn == anchor.turn else {
            pause(id,"桌面任务已变化，请核对后手动发送")
            return false
        }
        anchors[id]?.previous = nil
        guard !timeline.open else { return false }
        guard timeline.state == "idle" && timeline.questions.isEmpty else {
            pause(id,"上轮未正常完成，请核对后手动发送")
            return false
        }
        return true
    }

    func claim(_ thread:String,device:String,token:String) throws -> Entry {
        var rows = items(thread)
        guard let i = rows.firstIndex(where:{ $0.token == token && $0.device == device }),
              rows[i].state == .waiting, !rows.contains(where:{ $0.state == .submitting }) else { throw stale }
        rows[i].state = .submitting
        try save(thread,rows,device:device)
        return rows[i]
    }

    func finish(_ entry:Entry, nextTurn:String) {
        let id = entry.thread
        guard batches[id]?.contains(where:{ $0.token == entry.token && $0.device == entry.device && $0.state != .waiting }) == true else { return }
        var next = items(id).filter { $0.token != entry.token }
        if anchors[id] != nil && !next.contains(where: { $0.state == .uncertain }) {
            for i in next.indices where next[i].state == .waiting { next[i].issue = nil }
        }
        do {
            try save(id,next,device:entry.device)
            // The message index may lead the task event stream. Ignore only
            // the immediately preceding turn for a bounded catch-up period.
            if let turn = anchors[id]?.turn, turn != nextTurn {
                anchors[id]?.previous = (turn,.now.advanced(by:.seconds(15)))
                anchors[id]?.turn = nextTurn
            }
        } catch { hold(entry,reason:"已提交，请核对后移除",state:.unconfirmed) }
    }

    enum Hold { case awaitingReceipt, unconfirmed, notSubmitted }

    func hold(_ entry:Entry,reason:String,state:Hold) {
        let id = entry.thread
        guard var rows = batches[id],
              let i = rows.firstIndex(where:{ $0.token == entry.token && $0.device == entry.device }),
              rows[i].state != .waiting else { return }
        rows[i].state = state == .notSubmitted ? .waiting : .uncertain
        rows[i].issue = reason
        if state == .awaitingReceipt && anchors[id] != nil {
            for k in rows.indices where rows[k].state == .waiting { rows[k].issue = awaitingReceipt }
        } else {
            anchors[id] = nil
            for k in rows.indices where k != i && rows[k].state == .waiting { rows[k].issue = paused }
        }
        batches[id] = rows
        try? save(id,rows,device:entry.device)
    }
}
