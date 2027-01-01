import Foundation

@MainActor
final class RemoteHandoff {
    typealias Object = [String: Any]

    private enum Target {
        case account(AccountRemovalTarget)
        case thread(String)
    }

    private struct Request {
        let id = UUID().uuidString.lowercased()
        let watch: String
        var recipients: Set<String>
        let target: Target
        let expiresAt: Date

        func summary(now: Date) -> Object {
            let kind = if case .thread = target { "thread" } else { "account" }
            return ["id": id, "kind": kind, "expiresAt": expiresAt.timeIntervalSince1970,
                    "remainingMs": Int(expiresAt.timeIntervalSince(now) * 1000)]
        }
    }

    private var latest: Request?
    private var expiry: Task<Void, Never>?
    private let changed: @MainActor (String) -> Void

    init(changed: @escaping @MainActor (String) -> Void) {
        self.changed = changed
    }

    func handle(_ method: String, _ args: Object, device: String, devices: [RemoteDeviceState],
                account: (Int) -> AccountRemovalTarget?, thread: (String) throws -> Object,
                now: Date = Date()) throws -> Object {
        guard let source = devices.first(where: { $0.id == device && $0.online }) else { throw RemoteFailure.invalid }
        if let latest, now >= latest.expiresAt { clear() }
        if method == "watch.handoff" {
            guard source.isWatch == true else { throw RemoteFailure.invalid }
            let phones = devices.filter { $0.isWatch != true && $0.needsPairing != true }
            guard !phones.isEmpty else { throw RemoteFailure.message("请先将手机与这台 Mac 配对") }
            let target: Target
            if let id = args["threadId"] as? String, args["accountId"] == nil {
                _ = try thread(id)
                target = .thread(id)
            } else if let id = args["accountId"] as? Int, args["threadId"] == nil, let slot = account(id) {
                target = .account(slot)
            } else {
                throw RemoteFailure.message("请重新选择对话或账号")
            }
            let request = Request(watch: device, recipients: Set(phones.map(\.id)), target: target,
                                  expiresAt: now.addingTimeInterval(300))
            expiry?.cancel()
            latest = request
            expiry = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(300)) } catch { return }
                if self?.latest?.id == request.id { self?.clear() }
            }
            request.recipients.forEach(changed)
            return request.summary(now: now).merging(["online": phones.filter(\.online).count]) { _, new in new }
        }

        guard source.isWatch != true else { throw RemoteFailure.invalid }
        if method == "handoff.current" {
            guard let latest, latest.recipients.contains(device) else { return [:] }
            return latest.summary(now: now)
        }
        guard method == "handoff.consume", let request = latest, request.recipients.contains(device),
              args["id"] as? String == request.id else {
            throw RemoteFailure.message("手表请求已过期或已在其他设备打开")
        }
        if args["dismiss"] as? Bool == true {
            remove(device)
            return [:]
        }

        defer { clear() }
        switch request.target {
        case .thread(let id):
            return ["thread": try thread(id)]
        case .account(let slot):
            guard slot == account(slot.id) else { throw RemoteFailure.message("账号已变化，请在手表上重新选择") }
            return ["accountId": slot.id]
        }
    }

    func remove(_ device: String) {
        if latest?.watch == device { clear(); return }
        latest?.recipients.remove(device)
        if latest?.recipients.isEmpty == true { clear() }
    }

    func clear() {
        expiry?.cancel()
        expiry = nil
        let recipients = latest?.recipients
        latest = nil
        recipients?.forEach(changed)
    }
}
