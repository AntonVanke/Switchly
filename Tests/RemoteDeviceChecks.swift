import Foundation
import Darwin

@main
struct RemoteDeviceChecks {
    private static func verifyFiles(root: URL) throws {
        let fm = FileManager.default
        let store = RemotePairingStore.local(in: root)
        let dir = root.appendingPathComponent("Pairings")
        let a = UUID().uuidString, b = UUID().uuidString
        let file = dir.appendingPathComponent(a + ".sealed")
        let master = dir.appendingPathComponent("local.key")
        let device = try RemotePairing(host: "example.invalid", token: "sample-access-token")
        let original = try store.read(a)
        precondition(original == nil && !fm.fileExists(atPath: dir.path))
        precondition((try? store.save("../outside", device)) == nil)
        try store.save(a, device)
        try store.save(b, device)
        precondition((try? store.save(a, device)) == nil)
        for (item, mode) in [(dir,0o700),(master,0o600),(file,0o600)] {
            let attributes = try fm.attributesOfItem(atPath: item.path)
            precondition(attributes[.posixPermissions] as? Int == mode)
        }
        let encrypted = try Data(contentsOf: file)
        precondition(!encrypted.isEmpty && encrypted.range(of: device.key) == nil)
        for value in [device.key.base64EncodedString(), device.token, device.host] {
            precondition(encrypted.range(of: Data(value.utf8)) == nil)
        }
        let reopened = try RemotePairingStore.local(in: root).read(a)
        precondition(reopened?.key == device.key && reopened?.host == device.host && reopened?.token == device.token)
        let other = dir.appendingPathComponent(b + ".sealed")
        let second = try Data(contentsOf: other)
        precondition(second != encrypted)
        try encrypted.write(to: other)
        precondition((try? store.read(b)) == nil, "a different device ID cannot decrypt the copied record")
        var corrupt = encrypted
        corrupt[corrupt.count - 1] ^= 1
        try corrupt.write(to: file)
        precondition((try? store.read(a)) == nil)
        try encrypted.write(to: file)
        try fm.setAttributes([.posixPermissions:0o644], ofItemAtPath:file.path)
        precondition((try? store.read(a)) == nil)
        try fm.setAttributes([.posixPermissions:0o600], ofItemAtPath:file.path)
        try fm.removeItem(at: other)
        try fm.linkItem(at: file, to: other)
        precondition((try? store.read(a)) == nil)
        try fm.removeItem(at: other)
        try fm.createSymbolicLink(at: other, withDestinationURL: file)
        precondition((try? store.read(b)) == nil && store.erase(b))
        precondition((try? store.read(a))?.key == device.key)
        let key = try Data(contentsOf: master)
        try fm.removeItem(at: master)
        precondition((try? store.read(a)) == nil && !fm.fileExists(atPath: master.path))
        try fm.createSymbolicLink(at: master, withDestinationURL: file)
        precondition((try? store.save(b, device)) == nil)
        try fm.removeItem(at: master)
        try key.write(to: master)
        try fm.setAttributes([.posixPermissions:0o600], ofItemAtPath:master.path)
        precondition(store.erase(a) && store.erase(a) && !fm.fileExists(atPath: file.path))
        let linked = root.appendingPathComponent("link")
        try fm.createSymbolicLink(at: linked, withDestinationURL: root)
        precondition((try? RemotePairingStore.local(in:linked).save(a, device)) == nil)
        try fm.setAttributes([.posixPermissions:0o755], ofItemAtPath:dir.path)
        precondition((try? store.save(b, device)) == nil)
        print("Private pairing files, restart, encryption, corruption, access modes, link and path checks passed")
    }

    @MainActor
    private static func verifyWatchHandoff() throws {
        let watch = RemoteDeviceState(id: "watch", name: "w", online: true, isWatch: true)
        let phone = RemoteDeviceState(id: "phone", name: "p", online: true)
        let tablet = RemoteDeviceState(id: "tablet", name: "t")
        let other = RemoteDeviceState(id: "other", name: "o", online: true)
        var devices = [watch]
        var signals = [String]()
        let bridge = RemoteHandoff { signals.append($0) }
        let id = UUID().uuidString.lowercased()
        var accounts = WorkspaceState(accounts: [1: AccountRecord(email: nil, signedIn: false, updated: .now, userID: "known")],
                                      selection: 1, originalSlot: 1)
        let start = Date()
        func run(_ method: String, _ from: String, _ args: [String: Any] = [:], at seconds: Double = 0) throws -> [String: Any] {
            try bridge.handle(method, args, device: from, devices: devices, account: {
                AccountRemovalTarget($0, in: accounts, currentSlot: nil)
            }, thread: {
                guard $0 == id else { throw RemoteFailure.invalid }
                return ["id": id, "project": "demo"]
            }, now: start.addingTimeInterval(seconds))
        }
        let thread = ["threadId": id]
        let account = ["accountId": 1]
        precondition((try? run("watch.handoff", "watch", thread)) == nil)
        devices += [phone, tablet]
        precondition((try? run("watch.handoff", "phone", thread)) == nil)
        precondition((try? run("watch.handoff", "watch", ["threadId": "invalid"])) == nil)
        precondition((try? run("watch.handoff", "watch", ["threadId": id, "accountId": 1])) == nil)
        let first = try run("watch.handoff", "watch", thread)
        precondition(Set(signals) == ["phone", "tablet"] && first["online"] as? Int == 1)
        let firstKey = ["id": first["id"] as! String]
        devices.append(other)
        precondition((try? run("handoff.consume", "other", firstKey)) == nil)
        precondition((try? run("handoff.consume", "watch", firstKey)) == nil)
        precondition((try? run("handoff.current", "phone"))?["id"] as? String == firstKey["id"])
        precondition((try? run("handoff.consume", "tablet", firstKey)) == nil)
        devices[2].online = true
        let resumed = try run("handoff.current", "tablet", at: 20)
        precondition(resumed["id"] as? String == firstKey["id"] && resumed["remainingMs"] as? Int == 280000)
        let opened = try run("handoff.consume", "tablet", firstKey)
        precondition((opened["thread"] as? [String: String])?["id"] == id)
        precondition((try? run("handoff.consume", "phone", firstKey)) == nil)
        _ = try run("watch.handoff", "watch", thread)
        precondition((try? run("handoff.current", "phone", at: 300))?.isEmpty == true)
        let old = try run("watch.handoff", "watch", thread)
        let latest = try run("watch.handoff", "watch", account)
        precondition((try? run("handoff.consume", "phone", ["id": old["id"]!])) == nil)
        _ = try run("handoff.consume", "phone", ["id": latest["id"]!, "dismiss": true])
        precondition((try? run("handoff.current", "phone"))?.isEmpty == true)
        let accepted = try run("handoff.consume", "tablet", ["id": latest["id"]!])
        precondition(accepted["accountId"] as? Int == 1)
        let stale = try run("watch.handoff", "watch", account)
        accounts.accounts[1]?.userID = "changed"
        precondition((try? run("handoff.consume", "phone", ["id": stale["id"]!])) == nil)
        _ = try run("watch.handoff", "watch", thread)
        bridge.remove("watch")
        precondition((try? run("handoff.current", "phone"))?.isEmpty == true)
        print("Watch handoff pairing scope, reconnect, consumption, replacement, expiry, target changes and revocation passed")
    }

    @MainActor
    static func main() async throws {
        try verifyWatchHandoff()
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
        defaults.set("previous.invalid", forKey: "remoteRelayHost")
        let accounts = CodexAccounts(baseDirectory: temp.appendingPathComponent("profiles"),
                                     executable: temp.appendingPathComponent("no-executable"))
        let model = AppModel(store: WorkspaceStore(directory: temp), accounts: accounts,
                             originalHome: temp, preferences: defaults)
        try verifyFiles(root: temp.appendingPathComponent("vault-test"))
        let root = temp.appendingPathComponent("Support")
        let files = RemotePairingStore.local(in:root)
        var store = files
        var denySave = false
        store.save = { id, device in
            if denySave { throw RemoteFailure.invalid }
            try files.save(id, device)
        }
        let relay = temp.appendingPathComponent("relay.json")
        try verifyRelaySetup(model: model, store: store, file: relay)
        var sockets = [Data: RemoteConnection]()
        let control = RemoteControl(model: model, defaults: defaults, store: store, relayFile: relay) { link, url, device in
            precondition(url.host == server && device.token == token)
            sockets[device.key] = link
            link.onRelayReady()
        }
        control.restore()
        precondition(!control.state.paired && sockets.isEmpty)
        control.pair(host: server, token: token)
        control.revoke(nil)
        precondition(control.state.host == "previous.invalid")
        precondition(defaults.string(forKey: "remoteRelayHost") == "previous.invalid")
        sockets.removeAll()
        control.pair(host: server, token: token)
        try sockets.values.first!.onAuthenticated()
        precondition(defaults.string(forKey: "remoteRelayHost") == server)
        control.revoke(control.state.devices[0].id)
        defaults.removeObject(forKey: "remotePairedDevices")
        sockets.removeAll()
        precondition(!control.state.desktopAnswersEnabled)
        control.setDesktopAnswers(true)
        precondition(control.state.desktopAnswersEnabled && defaults.bool(forKey: "remoteDesktopAnswers"))
        control.setDesktopAnswers(false)
        defaults.set(true, forKey: "remoteDevicePaired")
        control.restore()
        precondition(control.state.devices.first?.needsPairing == true && sockets.isEmpty)
        control.pair(host: server, token: token, replacing: "paired-device")
        precondition(control.state.pairingURL?.hasPrefix("https://invalid.example/#relink=") == true)
        try sockets.values.first!.onAuthenticated()
        precondition(!defaults.bool(forKey: "remoteDevicePaired") && control.state.devices.count == 1)
        control.revoke(control.state.devices[0].id)
        sockets.removeAll()
        let prior = UUID().uuidString
        let oldCatalog = #"[{"id":"\#(prior)","name":"Phone","status":"离线","renamed":false,"locked":false,"online":false}]"#
        defaults.set(Data(oldCatalog.utf8), forKey: "remotePairedDevices")
        control.restore()
        precondition(control.state.devices.count == 1 && sockets.isEmpty)
        precondition(control.state.devices[0].status == "需要重新配对")
        control.rename(prior, name:"My Android")
        func renew(_ previous: String) -> RemoteConnection {
            let existing = Set(sockets.keys)
            control.pair(host: server, token: token, replacing: previous)
            precondition(control.state.pairingURL?.hasPrefix("https://invalid.example/#relink=") == true)
            precondition(control.state.pairingDevice == previous)
            let fresh = Set(sockets.keys).subtracting(existing)
            precondition(fresh.count == 1)
            return sockets[fresh.first!]!
        }
        let abandoned = renew(prior)
        control.revoke(nil)
        precondition((try? abandoned.onAuthenticated()) == nil && control.state.devices[0].id == prior)
        denySave = true
        let failed = renew(prior)
        precondition((try? failed.onAuthenticated()) == nil && control.state.devices[0].id == prior)
        denySave = false
        let old = renew(prior)
        try old.onAuthenticated()
        let current = control.state.devices[0].id
        precondition(current != prior && control.state.devices.count == 1 && control.state.pairingDevice == nil)
        precondition(control.state.devices[0].online && control.state.devices[0].needsPairing != true)
        control.pair(host:server, token:token, replacing: current)
        precondition(control.state.pairingURL == nil, "a working pairing cannot be replaced by a stale settings command")
        let registration: [String: Any] = ["method": "device", "params": ["name": "Edge · Android"]]
        _ = try await old.onRequest(registration)
        precondition(control.state.devices[0].name == "My Android")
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
        precondition((try? denied.onAuthenticated()) == nil && control.state.devices.count == 1)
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
        precondition(control.state.devices.allSatisfy(\.online))
        let first = control.state.devices[1].id
        control.rename(first, name: "My phone")
        let registrationResult = try await devices[0].onRequest(registration)
        precondition(registrationResult["name"] as? String == "My phone")
        old.onDisconnect()
        let superseded = renew(current)
        try old.onAuthenticated()
        precondition(control.state.pairingURL == nil && control.state.devices[0].online)
        precondition((try? superseded.onAuthenticated()) == nil)
        old.onDisconnect()
        denySave = true
        let retry = renew(current)
        precondition((try? retry.onAuthenticated()) == nil && (try? files.read(current)) != nil)
        denySave = false
        let replacement = renew(current)
        try replacement.onAuthenticated()
        let replacedID = control.state.devices[0].id
        precondition(replacedID != current && (try? files.read(current)) == nil)
        precondition((try? old.onAuthenticated()) == nil && control.state.devices[0].name == "My Android")
        precondition(control.state.devices.count == 13 && control.state.devices.allSatisfy(\.online))
        control.revoke(current)
        precondition(control.state.devices.count == 13)
        control.revoke(replacedID)
        precondition((try? files.read(replacedID)) == nil && control.state.devices.count == 12)
        let rejected = try? await old.onRequest(registration)
        precondition(rejected == nil)
        let removed = control.state.devices.last!.id
        _ = try await devices.last!.onRequest(["method": "unlink", "id": UUID().uuidString])
        precondition((try? files.read(removed)) == nil && control.state.devices.count == 11)
        devices[0].onDisconnect()
        precondition(!control.state.devices[0].online && control.state.devices[1].online)
        let second = try await devices[1].onRequest(registration)
        precondition(second["id"] as? String == control.state.devices[1].id)
        control.shutdown()
        let keys = try control.state.devices.map { device in try files.read(device.id)!.key }
        let catalog = defaults.data(forKey: "remotePairedDevices")!
        precondition(!String(decoding: catalog, as: UTF8.self).contains(token))
        for key in keys { precondition(catalog.range(of: key.base64EncodedData()) == nil) }
        for _ in 0..<4 {
            sockets.removeAll()
            control.restore()
            precondition(Set(sockets.keys) == Set(keys) && sockets.count == 11)
            precondition(control.state.devices[0].name == "My phone" && control.state.devices[0].lastSeen != nil)
            precondition(control.state.devices.allSatisfy { !$0.online && $0.needsPairing != true })
            for link in sockets.values { try link.onAuthenticated() }
            control.restore()
            precondition(control.state.devices.allSatisfy(\.online))
            control.shutdown()
        }
        let corrupt = root.appendingPathComponent("Pairings/" + first + ".sealed")
        try Data("broken".utf8).write(to: corrupt)
        sockets.removeAll()
        control.restore()
        precondition(sockets.count == 10 && control.state.devices[0].needsPairing == true)
        let resumed = renew(first)
        try resumed.onAuthenticated()
        precondition(control.state.devices.count == 11 && control.state.devices[0].name == "My phone")
        precondition(!FileManager.default.fileExists(atPath: corrupt.path))
        for device in control.state.devices { control.revoke(device.id) }
        control.restore()
        let after = try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("Pairings").path)
        precondition(after.filter { $0.hasSuffix(".sealed") }.isEmpty)
        precondition(!control.state.paired && !defaults.bool(forKey:"remoteDevicePaired"))
        control.shutdown()
        let watchID = UUID().uuidString
        let pairedWatch = try RemotePairing(host:server, token:token)
        try files.save(watchID, pairedWatch)
        let watchRecord = RemoteDeviceState(id:watchID, name:"手表", isWatch:true)
        defaults.set(try JSONEncoder().encode([watchRecord]), forKey:"remotePairedDevices")
        for _ in 0..<2 {
            sockets.removeAll()
            control.restore()
            let watch = sockets[pairedWatch.key]!
            try watch.onAuthenticated()
            precondition(control.state.devices.first?.isWatch == true)
            let denied = try? await watch.onRequest(["method":"settings", "params":["autoSwitch":true]])
            precondition(denied == nil)
            control.shutdown()
        }
        control.restore()
        control.revoke(watchID)
        precondition(!control.state.paired)
        control.shutdown()
        print("Remote re-pair, name preservation, restart, failure isolation, unlink and revocation passed")
    }

    @MainActor
    static func verifyRelaySetup(model: AppModel, store: RemotePairingStore, file: URL) throws {
        let suite = "switchly.clean." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        var attempts: [(RemoteConnection, RemotePairing)] = []
        func launch() -> RemoteControl {
            RemoteControl(model: model, defaults: defaults, store: store, relayFile: file) { link, _, config in
                attempts.append((link, config))
            }
        }
        let clean = launch()
        let publicHost = "switchly.antonvanke.com"
        precondition(clean.state.host == publicHost && !clean.state.hasRelayFile)
        for bad in ["", "   ", "http://localhost", "https://", "host#pair=123",
                    "foo@relay.example","relay.example:0","relay.example:65536","relay.example:",
                    "a..b", "a-.test", "foo.bar.", "300.2.3.4", "example.com/q", "host?q"] {
            clean.pair(host: bad, token: "")
            precondition(!clean.state.pairing && !clean.state.status.isEmpty)
        }
        clean.pair(host: "fixture.example", token: "oops\n")
        precondition(attempts.isEmpty)
        clean.pair(host: " https://Fixture.example:8443/ ", token: "test")
        precondition(attempts.count == 1 && clean.state.connectingRelay && clean.state.pairingURL == nil)
        clean.pair(host: "other.example", token: "")
        precondition(attempts.count == 1)
        attempts[0].0.onRelayRejected("中继访问令牌缺失或无效")
        precondition(!clean.state.pairing && clean.state.host == publicHost && clean.state.status.contains("令牌"))
        precondition(defaults.string(forKey: "remoteRelayHost") == nil)
        clean.pair(host: "https://Fixture.example:8443/", token: "correct")
        attempts[0].0.onRelayReady()
        precondition(clean.state.pairingURL == nil)
        attempts[1].0.onRelayReady()
        precondition(clean.state.pairingURL?.hasPrefix("https://fixture.example:8443/#pair=") == true)
        clean.revoke(nil)
        attempts[1].0.onRelayReady()
        precondition(!clean.state.pairing && clean.state.host == publicHost)
        clean.pair(host:clean.state.host,token:"")
        precondition(attempts.last!.1.host == publicHost && attempts.last!.1.token.isEmpty)
        attempts.last!.0.onRelayReady()
        precondition(clean.state.pairingURL?.hasPrefix("https://\(publicHost)/#pair=") == true)
        clean.revoke(nil)
        let oldKey = RemoteWire.generate()
        let previous = try JSONSerialization.data(withJSONObject:[
            "host":publicHost,"token":"retired-private-key","key":oldKey.base64EncodedString()
        ])
        let restored = try JSONDecoder().decode(RemotePairing.self, from:previous)
        precondition(restored.host == publicHost && restored.key == oldKey && restored.token.isEmpty)
        let publicConfig = try RelayConfiguration(host:"https://SWITCHLY.AntonVanke.com:443/",token:"retired")
        precondition(publicConfig.token.isEmpty)
        let distinctPort = try RelayConfiguration(host:publicHost + ":9443",token:"private")
        precondition(distinctPort.token == "private")
        try Data(#"{"host":"relay.example"}"#.utf8).write(to:file)
        let hostOnly = try RelayConfiguration.read(file)
        precondition(hostOnly.host == "relay.example" && hostOnly.token.isEmpty)

        let credential = "fixture-private-access"
        defaults.set("", forKey: "remoteRelayHost")
        try Data(#"{"host":"https://Fixture.example/","token":"fixture-private-access"}"#.utf8).write(to:file)
        defer { try? FileManager.default.removeItem(at: file) }
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath:file.path)
        let unsafe = launch()
        precondition(!unsafe.state.hasRelayFile && unsafe.state.host == publicHost && unsafe.state.status.contains("权限"))
        let imported = try RelayConfiguration.read(file)
        precondition(imported.host == "fixture.example" && imported.token == credential)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath:file.path)
        let configured = launch()
        precondition(configured.state.hasRelayFile && configured.state.host == "fixture.example")
        var revealed = [URL]()
        unsafe.revealRelayFile { revealed.append($0) }
        configured.revealRelayFile { revealed.append($0) }
        precondition(revealed == [file])
        configured.pair(host: "other.example", token: "")
        precondition(attempts.last!.1.token.isEmpty)
        configured.revoke(nil)
        configured.pair(host: "fixture.example", token: "")
        precondition(attempts.last!.1.token == credential)
        attempts.last!.0.onRelayReady()
        let display = try JSONEncoder().encode(configured.settingsState(trusted:{ false }))
        precondition(!String(decoding:display, as:UTF8.self).contains(credential))
        configured.revoke(nil)
        try Data(repeating:32,count:1025).write(to:file)
        precondition((try? RelayConfiguration.read(file)) == nil)
        configured.revealRelayFile { revealed.append($0) }
        precondition(revealed == [file] && !configured.state.hasRelayFile && !configured.state.status.isEmpty)
        print("Empty Mac, bad relay, access rejection, cancellation, configuration import and credential isolation passed")
    }
}
