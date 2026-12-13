import Foundation
import Security

@main
struct RemoteDeviceChecks {
    private static func interactionAllowed() throws -> Bool {
        var allowed: DarwinBoolean = false
        guard SecKeychainGetUserInteractionAllowed(&allowed) == errSecSuccess else {
            throw RemoteFailure.message("Cannot determine Keychain Services interaction state")
        }
        return allowed.boolValue
    }

    @MainActor
    static func main() async throws {
        let suite = "switchly.test." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: temp)
        }
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
        let server = "invalid.example"
        let token = "fake-test-relay-token"
        defaults.set(server, forKey: "remoteRelayHost")
        let accounts = CodexAccounts(baseDirectory: temp.appendingPathComponent("profiles"),
                                     executable: temp.appendingPathComponent("no-executable"))
        let model = AppModel(store: WorkspaceStore(directory: temp), accounts: accounts,
                             originalHome: temp, preferences: defaults)
        var secrets = [String: RemotePairing]()
        var reads = [(String, Bool)]()
        var automaticPrompts = 0
        var interactiveSaves = 0
        var interactiveDeletes = 0
        let initialInteraction = try interactionAllowed()
        var lock: String?
        var cancelUnlock = false
        var denySave = false
        let store = RemoteCredentialStore(read: { id, interactive in
            reads.append((id, interactive))
            let allowed = try interactionAllowed()
            if !interactive && allowed { automaticPrompts += 1 }
            if interactive {
                precondition(allowed == initialInteraction)
                if cancelUnlock { throw RemoteFailure.invalid }
            }
            guard id != lock || interactive, let credential = secrets[id] else { throw RemoteFailure.invalid }
            return credential
        }, save: { id, device in
            if try interactionAllowed() { interactiveSaves += 1 }
            guard !denySave else { throw RemoteFailure.invalid }
            precondition(secrets[id] == nil)
            secrets[id] = device
        }, erase: { id in
            if (try? interactionAllowed()) == true { interactiveDeletes += 1 }
            return secrets.removeValue(forKey: id) != nil
        })
        var sockets = [Data: RemoteConnection]()
        let control = RemoteControl(model: model, defaults: defaults, store: store) { link, url, device in
            precondition(url.host == server && device.token == token)
            sockets[device.key] = link
        }
        control.restore()
        precondition(reads.isEmpty && !control.state.paired && sockets.isEmpty)
        precondition(!control.state.desktopAnswersEnabled)
        control.setDesktopAnswers(true)
        precondition(control.state.desktopAnswersEnabled && defaults.bool(forKey: "remoteDesktopAnswers"))
        control.setDesktopAnswers(false)
        let legacy = try RemotePairing(host: server, token: token)
        secrets["paired-device"] = legacy
        defaults.set(true, forKey: "remoteDevicePaired")
        control.restore()
        precondition(control.state.devices.count == 1 && !reads[0].1)
        let old = sockets[legacy.key]!
        try old.onAuthenticated()
        let registration: [String: Any] = ["method": "device", "params": ["name": "Edge · Android"]]
        _ = try await old.onRequest(registration)
        precondition(control.state.devices[0].name == "Edge · Android")
        let sessions = temp.appendingPathComponent("sessions")
        try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
        let epoch = Int64(Date().timeIntervalSince1970 * 1000) - 2000
        let sample = """
        {"type":"turn_context","payload":{"model":"gpt-demo","turn_id":"private-turn"}}
        {"type":"event_msg","payload":{"type":"item_completed","turn_id":"private-turn","item":{"type":"AgentMessage","id":"private-id","content":"private-text"},"content_token_count":55,"started_at_ms":\(epoch - 1000),"completed_at_ms":\(epoch)}}

        """
        try sample.write(to: sessions.appendingPathComponent("rollout-test.jsonl"), atomically: true, encoding: .utf8)
        let speed = try await old.onRequest(["method": "speed", "params": [String: String]()])
        let serialized = try JSONSerialization.data(withJSONObject: speed)
        let report = try JSONDecoder().decode(GenerationSpeed.self, from: serialized)
        precondition(report.models.first?.latest == 55 && report.models.first?.hours.count == 24)
        precondition(!String(decoding: serialized, as: UTF8.self).contains("private-"))
        let same = try await old.onRequest(["method": "speed", "params": ["revision": speed["revision"] as! String]])
        precondition(same["unchanged"] as? Bool == true && same["models"] == nil)
        func begin() -> RemoteConnection {
            let existing = Set(sockets.keys)
            control.pair(host: "other.invalid", token: "")
            precondition(control.state.pairingURL?.hasPrefix("https://invalid.example/#pair=") == true)
            let fresh = Set(sockets.keys).subtracting(existing)
            precondition(fresh.count == 1)
            return sockets[fresh.first!]!
        }
        let cancelled = begin()
        control.revoke(nil)
        precondition((try? cancelled.onAuthenticated()) == nil && control.state.pairingURL == nil)
        denySave = true
        let denied = begin()
        precondition((try? denied.onAuthenticated()) == nil && secrets.count == 1)
        denySave = false
        var devices = [RemoteConnection]()
        for _ in 0..<12 {
            let link = begin()
            let early = try? await link.onRequest(registration)
            precondition(early == nil)
            try link.onAuthenticated()
            _ = try await link.onRequest(registration)
            devices.append(link)
        }
        precondition(Set(control.state.devices.map(\.name)).count == 13)
        precondition(control.state.devices.allSatisfy(\.online) && secrets.count == 13)
        let first = control.state.devices[1].id
        control.rename(first, name: "My phone")
        let registrationResult = try await devices[0].onRequest(registration)
        precondition(registrationResult["name"] as? String == "My phone")
        control.revoke("paired-device")
        precondition(secrets["paired-device"] == nil && control.state.devices.count == 12)
        precondition(interactiveDeletes == (initialInteraction ? 1 : 0))
        let rejected = try? await old.onRequest(registration)
        precondition(rejected == nil)
        let removed = control.state.devices.last!.id
        let beforeUnlink = interactiveDeletes
        _ = try await devices.last!.onRequest(["method": "unlink", "id": UUID().uuidString])
        precondition(secrets[removed] == nil && secrets.count == 11)
        let remoteDeletePrompts = interactiveDeletes - beforeUnlink
        devices[0].onDisconnect()
        precondition(!control.state.devices[0].online && control.state.devices[1].online)
        let second = try await devices[1].onRequest(registration)
        precondition(second["id"] as? String == control.state.devices[1].id)
        control.shutdown()
        lock = first
        sockets.removeAll()
        control.restore()
        precondition(reads.allSatisfy { !$0.1 } && sockets.count == 10)
        guard automaticPrompts == 0, interactiveSaves == 0, remoteDeletePrompts == 0 else {
            print("FAIL: file-based Keychain dialogs allowed on automatic reads \(automaticPrompts), saves \(interactiveSaves), remote removals \(remoteDeletePrompts)")
            exit(1)
        }
        let afterRestore = try interactionAllowed()
        precondition(afterRestore == initialInteraction)
        precondition(control.state.devices[0].locked && control.state.devices[0].lastSeen != nil)
        precondition(control.state.devices[0].name == "My phone" && !control.state.devices[1].online)
        let automaticReads = reads.count
        let waiting = control.state.devices[0].status
        cancelUnlock = true
        control.unlock(first)
        precondition(reads.last!.1 && control.state.devices[0].locked && secrets[first] != nil)
        control.restore()
        precondition(reads.count == automaticReads + 1 && sockets.count == 10)
        cancelUnlock = false
        control.unlock(first)
        precondition(reads.last!.1 && !control.state.devices[0].locked && sockets.count == 11)
        guard control.state.devices[0].status != waiting else {
            print("FAIL: still waiting for Keychain authorization after a successful retry")
            exit(1)
        }
        control.unlock(first)
        precondition(reads.count == automaticReads + 2)
        let catalog = defaults.data(forKey: "remotePairedDevices")!
        precondition(!String(decoding: catalog, as: UTF8.self).contains(token))
        for pair in secrets.values { precondition(catalog.range(of: pair.key.base64EncodedData()) == nil) }
        for device in control.state.devices { control.revoke(device.id) }
        control.restore()
        precondition(!control.state.paired && secrets.isEmpty && !defaults.bool(forKey: "remoteDevicePaired"))
        control.shutdown()
        print("Remote device migration, authentication, isolation, removal and restoration checks passed")
    }
}
