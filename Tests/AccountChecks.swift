import Darwin
import Foundation

/// Test binary doubles as a disposable app-server fixture when invoked with "app-server".
@main struct AccountChecks {
    static func main() async throws {
        if CommandLine.arguments.dropFirst().first == "app-server" {
            try serveFixture()
            return
        }
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent("gpt20x-accounts-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: temp) }
        let fixture = CodexAccounts(baseDirectory: temp, executable: URL(fileURLWithPath: CommandLine.arguments[0]))
        do {
            _ = try fixture.home(for: 0)
            fatalError("Invalid slot was accepted")
        } catch CodexAccountError.invalidSlot { }
        let h1 = try fixture.home(for: 1)
        let h2 = try fixture.home(for: 2)
        let high = try fixture.home(for: 109)
        precondition(high.lastPathComponent == "109" && fixture.profileIDs() == [1, 2, 109])
        precondition(h1 != h2)
        let attributes = try FileManager.default.attributesOfItem(atPath: h1.path)
        precondition(attributes[.posixPermissions] as? Int == 0o700)
        let empty = try await fixture.read(slot: 1)
        precondition(!empty.signedIn && empty.email == nil)
        let logged = try await fixture.login(slot: 1) { url in
            precondition(url.host == "auth.openai.com")
        }
        precondition(logged.signedIn && logged.email == "test@example.invalid")
        precondition(logged.plan == "plus" && logged.accountID == "workspace-sample" && logged.userID == "user-sample")
        precondition(logged.primary?.remainingPercent == 74 && logged.secondary?.remainingPercent == 0)
        precondition(logged.ordinaryUsageAllowed == false)
        precondition(logged.resetCredits?.count(at: logged.fetchedAt) == 2)
        precondition(logged.avatarURL?.absoluteString == "https://images.openai.com/personal" && logged.avatarVerified == true)
        let redactedMode = h1.appendingPathComponent("avatar-mode")
        try Data("redacted-email".utf8).write(to: redactedMode)
        let redacted = try await fixture.read(slot: 1)
        precondition(redacted.email == nil && redacted.userID == logged.userID && redacted.avatarURL == logged.avatarURL)
        try FileManager.default.removeItem(at: redactedMode)
        for variation in ["workspace-only","other-email","other-workspace","other-user","inactive","wrong-active","unavailable-list","unsafe-url","stable-only"] {
            let mode = h1.appendingPathComponent("avatar-mode")
            try Data(variation.utf8).write(to: mode)
            let value = try await fixture.read(slot: 1)
            precondition(value.avatarURL == nil && value.primary?.remainingPercent == 74 && value.signedIn, variation)
            try FileManager.default.removeItem(at: mode)
        }
        try await checkLocalMetadata(backend: fixture, home: h1)
        let other = try await fixture.read(slot: 2)
        precondition(!other.signedIn)
        try mark("unavailable", in: h1)
        let offline = try await fixture.readOriginal(home: h1)
        precondition(offline.signedIn && offline.quotaError != nil && offline.primary == nil)
        try mark("quota-reauth", in: h1)
        let quotaUnavailable = try await fixture.readOriginal(home: h1)
        precondition(quotaUnavailable.email == logged.email && quotaUnavailable.requiresReauthorization && !offline.requiresReauthorization)
        do {
            _ = try await fixture.request(method: "account/logout", params: [:], home: h1)
            fatalError("Unsupported operation accepted")
        } catch CodexAccountError.unsupportedMethod { }
        let sample = try await fixture.request(method: "account/read", params: ["refreshToken":false], home: h1)
        precondition(sample["userId"] as? String == "user-sample")
        try mark("spoofed", in: h2)
        do {
            _ = try await fixture.login(slot: 2) { _ in fatalError("Opened untrusted login link") }
            fatalError("Untrusted login link accepted")
        } catch CodexAccountError.unsafeLoginPage { }
        let h3 = try fixture.home(for: 3)
        try mark("hanging", in: h3)
        let operation = Task { try await fixture.login(slot: 3) { _ in } }
        try await Task.sleep(nanoseconds: 180_000_000)
        operation.cancel()
        do {
            _ = try await operation.value
            fatalError("Cancelled sign-in completed")
        } catch CodexAccountError.interrupted { }
        let availableAgain = try await fixture.login(slot: 1) { _ in }
        precondition(availableAgain.signedIn)
        let staged = try await fixture.authorizeProfile { _ in }
        precondition(staged.snapshot.email == logged.email && fixture.profileIDs() == [1, 2, 3, 109])
        staged.discard()
        try mark("pause-staged-login", in: temp)
        let waiting = Task { try await fixture.authorizeProfile { _ in } }
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while !FileManager.default.fileExists(atPath: temp.appendingPathComponent("staged-started").path) {
            precondition(ContinuousClock.now < deadline)
            try await Task.sleep(for: .milliseconds(20))
        }
        waiting.cancel()
        do {
            _ = try await waiting.value
            fatalError("Cancelled staged login completed")
        } catch CodexAccountError.interrupted { }
        let contents = try FileManager.default.contentsOfDirectory(atPath: temp.path)
        precondition(!contents.contains { $0.hasPrefix(".oauth-") } && fixture.profileIDs() == [1, 2, 3, 109])
        try mark("wrong-oauth-home", in: temp)
        do {
            _ = try await fixture.authorizeProfile { _ in fatalError("Opened OAuth in a mismatched home") }
            fatalError("An unrelated CODEX_HOME was accepted")
        } catch CodexAccountError.unsafeDirectory { }
        let stillSignedIn = try await fixture.read(slot: 1)
        precondition(stillSignedIn.email == logged.email && stillSignedIn.signedIn)
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: temp.path)
        precondition(!leftovers.contains { $0.hasPrefix(".oauth-") } && fixture.profileIDs() == [1, 2, 3, 109])
        if CommandLine.arguments.contains("--official-smoke") {
            let official = CodexAccounts(baseDirectory: temp.appendingPathComponent("official"))
            let clean = try await official.read(slot: 6)
            precondition(!clean.signedIn && clean.email == nil)
            print("Official Codex app-server read a clean, isolated, signed-out account.")
        }
        print("Account backend checks passed.")
    }

    static func mark(_ marker: String, in directory: URL) throws {
        try Data().write(to: directory.appendingPathComponent(marker))
    }

    static func checkLocalMetadata(backend: CodexAccounts, home: URL) async throws {
        let path = home.appendingPathComponent("auth.json")
        let avatarMode = home.appendingPathComponent("avatar-mode")
        let quotaPlan = home.appendingPathComponent("quota-plan")
        let identityPlan = home.appendingPathComponent("identity-plan")
        defer {
            for url in [path, avatarMode, quotaPlan, identityPlan] { try? FileManager.default.removeItem(at: url) }
        }
        let personal = "https://images.openai.com/sample-person.png"
        let entitlement: [String: Any] = [
            "chatgpt_user_id":"user-sample", "chatgpt_account_id":"workspace-sample", "chatgpt_plan_type":"plus",
            "chatgpt_subscription_active_until":"2030-01-02T00:00:00.000Z",
            "chatgpt_subscription_last_checked":"2030-01-01T00:00:00Z"
        ]
        func writeClaims(_ auth: [String: Any], issuer: String = "https://auth.openai.com") throws {
            let claims: [String: Any] = ["exp":1_700_000_000, "iat":1_680_000_000, "iss":issuer,
                "https://api.openai.com/profile":["email":"TEST@example.invalid"],
                "picture":personal, "https://api.openai.com/auth":auth]
            let payload = try JSONSerialization.data(withJSONObject: claims).base64EncodedString()
                .replacingOccurrences(of: "=", with: "").replacingOccurrences(of: "+", with: "-")
                .replacingOccurrences(of: "/", with: "_")
            let fixture = ["auth_mode":"chatgpt", "tokens":["id_token":"test.\(payload).fixture",
                                                            "account_id":"workspace-sample"]] as [String: Any]
            try JSONSerialization.data(withJSONObject: fixture).write(to: path, options: .atomic)
        }

        try writeClaims(entitlement)
        let both = try await backend.read(slot: 1)
        precondition(both.avatarURL?.absoluteString == "https://images.openai.com/personal")
        precondition(both.subscriptionActiveUntil == Date(timeIntervalSince1970: 1_893_542_400))
        precondition(both.subscriptionCheckedAt == Date(timeIntervalSince1970: 1_893_456_000))
        precondition(both.subscriptionIssuedAt == Date(timeIntervalSince1970: 1_680_000_000))
        var undated = entitlement
        undated.removeValue(forKey: "chatgpt_subscription_last_checked")
        try writeClaims(undated)
        let issuedOnly = try await backend.read(slot: 1)
        precondition(issuedOnly.subscriptionCheckedAt == nil && issuedOnly.subscriptionIssuedAt == both.subscriptionIssuedAt)
        try Data("workspace-only".utf8).write(to: avatarMode)
        let fallback = try await backend.readOriginal(home: home)
        precondition(fallback.avatarURL?.absoluteString == personal && fallback.avatarVerified == true)
        try Data("untrusted-host".utf8).write(to: avatarMode)
        let untrustedSessionPicture = try await backend.read(slot: 1)
        precondition(untrustedSessionPicture.avatarURL?.absoluteString == personal)
        var absent = entitlement
        absent.removeValue(forKey: "chatgpt_subscription_active_until")
        try writeClaims(absent)
        let absentDate = try await backend.read(slot: 1)
        precondition(absentDate.subscriptionActiveUntil == nil && absentDate.subscriptionCheckedAt == nil)
        for field in ["chatgpt_account_id", "chatgpt_user_id"] {
            var wrong = entitlement
            wrong[field] = "unrelated"
            try writeClaims(wrong)
            let mismatch = try await backend.read(slot: 1)
            precondition(mismatch.avatarURL == nil && mismatch.subscriptionActiveUntil == nil && mismatch.signedIn)
        }
        try writeClaims(entitlement, issuer: "https://other.example.invalid")
        let foreign = try await backend.read(slot: 1)
        precondition(foreign.avatarURL == nil && foreign.subscriptionActiveUntil == nil)
        var pro = entitlement
        pro["chatgpt_plan_type"] = "prolite"
        try writeClaims(pro)
        try Data("prolite".utf8).write(to: identityPlan)
        try Data("plus".utf8).write(to: quotaPlan)
        let differentUsagePlan = try await backend.read(slot: 1)
        precondition(differentUsagePlan.plan == "prolite" && differentUsagePlan.subscriptionActiveUntil == both.subscriptionActiveUntil)
        try writeClaims(entitlement)
        try Data("unknown".utf8).write(to: identityPlan)
        try Data("free".utf8).write(to: quotaPlan)
        let changed = try await backend.read(slot: 1)
        precondition(changed.plan == "free" && changed.subscriptionActiveUntil == nil)

        let redirected = home.appendingPathComponent("fixture.json")
        try FileManager.default.moveItem(at: path, to: redirected)
        defer { try? FileManager.default.removeItem(at: redirected) }
        try FileManager.default.createSymbolicLink(at: path, withDestinationURL: redirected)
        let symlink = try await backend.read(slot: 1)
        precondition(symlink.avatarURL == nil && symlink.signedIn)
    }

    static func serveFixture() throws {
        let directory = URL(fileURLWithPath: ProcessInfo.processInfo.environment["CODEX_HOME"]!)
        func has(_ name: String) -> Bool { FileManager.default.fileExists(atPath: directory.appendingPathComponent(name).path) }
        let mode = (try? String(contentsOf: directory.appendingPathComponent("avatar-mode"), encoding: .utf8)) ?? ""
        func send(_ message: [String: Any]) throws {
            var bytes = try JSONSerialization.data(withJSONObject: message)
            bytes.append(10)
            try FileHandle.standardOutput.write(contentsOf: bytes)
        }
        while let line = readLine(), let bytes = line.data(using: .utf8),
              let request = try JSONSerialization.jsonObject(with: bytes) as? [String: Any] {
            guard let id = request["id"] as? Int else { continue }
            let response: [String: Any]
            switch request["method"] as? String {
            case "initialize":
                let options = (request["params"] as? [String: Any])?["capabilities"] as? [String: Any]
                if mode == "stable-only", options?["experimentalApi"] as? Bool == true {
                    try send(["id":id,"error":["code":-32602,"message":"unrecognized capability"]])
                    continue
                }
                let parent = directory.deletingLastPathComponent()
                let wrong = directory.lastPathComponent.hasPrefix(".oauth-") &&
                    FileManager.default.fileExists(atPath: parent.appendingPathComponent("wrong-oauth-home").path)
                response = ["codexHome": (wrong ? parent.appendingPathComponent("01") : directory).path]
            case "account/read":
                var identity: [String: Any] = ["requiresOpenaiAuth": true]
                if has("signed") {
                    let plan = (try? String(contentsOf: directory.appendingPathComponent("identity-plan"), encoding: .utf8)) ?? "plus"
                    identity["account"] = ["type":"chatgpt", "email":"test@example.invalid", "planType":plan]
                    if mode == "redacted-email" { identity["account"] = ["type":"chatgpt", "planType":"plus"] }
                    identity["workspaceRouting"] = ["chatgptAccountId":"workspace-sample"]
                    identity["userId"] = "user-sample"
                } else { identity["account"] = NSNull() }
                response = identity
            case "accountSession/list":
                precondition(mode != "stable-only")
                precondition((request["params"] as? [String:Any])?["refreshWorkspaceMetadata"] as? Bool == false)
                if mode == "unavailable-list" {
                    try send(["id":id,"error":["code":-32601,"message":"method not found"]])
                    continue
                }
                var current: [String:Any] = [
                    "sessionId":"current","isActive":mode != "inactive",
                    "selectedWorkspaceAccountId":mode == "other-workspace" ? "another" : "workspace-sample",
                    "email":mode == "other-email" ? "other@example.invalid" : "TEST@example.invalid",
                    "userId":mode == "other-user" ? "other" : "user-sample",
                    "workspaces":[["imageUrl":"https://images.openai.com/workspace","accountId":"workspace-sample"]]
                ]
                if mode != "workspace-only" {
                    switch mode {
                    case "unsafe-url": current["imageUrl"] = "file:///tmp/avatar"
                    case "untrusted-host": current["imageUrl"] = "https://googleusercontent.com.example.invalid/picture"
                    default: current["imageUrl"] = "https://images.openai.com/personal"
                    }
                }
                let other: [String:Any] = ["sessionId":"other","isActive":false,"email":"test@example.invalid",
                                            "imageUrl":"https://images.example.invalid/other-person"]
                response = ["activeSessionId":mode == "wrong-active" ? "absent" : "current","sessions":[other,current]]
            case "account/rateLimits/read":
                if has("quota-reauth") {
                    try send(["id": id, "error": ["code": 401, "message": "unauthorized"]])
                    continue
                }
                if has("unavailable") {
                    try send(["id": id, "error": ["code": -1, "message": "network connection failed"]])
                    continue
                }
                var codex: [String: Any] = ["primary": ["usedPercent":26,"windowDurationMins":300,"resetsAt":1800000000],
                                             "secondary":["usedPercent":100,"windowDurationMins":10080]]
                codex["planType"] = try? String(contentsOf: directory.appendingPathComponent("quota-plan"), encoding: .utf8)
                response = ["rateLimits": [:], "ordinaryUsageAllowed": false, "rateLimitsByLimitId": ["codex":codex],
                            "rateLimitResetCredits": ["availableCount": 2, "credits": NSNull()]]
            case "account/login/start":
                let address = has("spoofed") ? "https://auth.openai.com.invalid/" : "https://auth.openai.com/login"
                // Queue a notification *before* the login response to cover transport ordering.
                let parent = directory.deletingLastPathComponent()
                let pausedStage = directory.lastPathComponent.hasPrefix(".oauth-") &&
                    FileManager.default.fileExists(atPath: parent.appendingPathComponent("pause-staged-login").path)
                if pausedStage { try mark("staged-started", in: parent) }
                if !has("hanging") && !has("spoofed") && !pausedStage {
                    try mark("signed", in: directory)
                    try send(["method":"account/login/completed", "params":["loginId":"for-test","success":true]])
                }
                response = ["type":"chatgpt","authUrl":address,"loginId":"for-test"]
            default: response = ["probe":true]
            }
            try send(["id":id,"result":response])
        }
    }
}
