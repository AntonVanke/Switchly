import Foundation

@MainActor private final class TestUptime {
    var now: TimeInterval = 100
}

private struct LoginCheckError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

private func require(_ condition: @autoclosure () throws -> Bool, _ message: String) throws {
    if try !condition() { throw LoginCheckError(message) }
}

private func snapshot(_ name: String, workspace: String? = "personal", signedIn: Bool = true,
                      userID: String? = nil, email: String? = nil) -> CodexAccountSnapshot {
    CodexAccountSnapshot(email: email ?? "\(name)@example.invalid", plan: "plus", primary: nil, secondary: nil,
                         fetchedAt: Date(), signedIn: signedIn, ordinaryUsageAllowed: signedIn, quotaError: nil,
                         accountID: workspace, userID: userID ?? (name.isEmpty ? nil : "user-\(name)"))
}

@main struct OriginalLoginChecks {
    @MainActor static func main() async throws {
        if CommandLine.arguments.dropFirst().first == "app-server" {
            try serveFixture()
            return
        }
        try checkHistory()
        try checkAccountMetadata()
        try checkBrowserProfiles()
        try await checkWatcher()
        try await checkRegistration()
        if CommandLine.arguments.contains("--official-smoke") {
            try await officialSmoke()
        }
        print("Original login checks passed: automatic recording, migration, deduplication, dynamic allocation, sign-out, polling and failed reads.")
    }

    private static func checkAccountMetadata() throws {
        var state = WorkspaceState()
        let first = CodexQuotaWindow(remainingPercent: 75, minutes: 300, resetsAt: nil)
        let second = CodexQuotaWindow(remainingPercent: 42, minutes: 10080, resetsAt: nil)
        func reading(_ instant: TimeInterval, primary: CodexQuotaWindow?, secondary: CodexQuotaWindow?, error: String? = nil) -> CodexAccountSnapshot {
            CodexAccountSnapshot(email: "alpha@example.invalid", plan: "plus", primary: primary, secondary: secondary,
                                 fetchedAt: Date(timeIntervalSince1970: instant), signedIn: true,
                                 ordinaryUsageAllowed: true, quotaError: error, accountID: "personal", userID: "alpha")
        }
        var initial = reading(100, primary: first, secondary: second)
        initial.avatarURL = URL(string: "https://images.example.invalid/alpha")
        initial.avatarVerified = true
        _ = state.recordOriginal(initial)
        let calendar = Calendar(identifier: .gregorian)
        let day = calendar.date(from: DateComponents(year: 2028, month: 2, day: 29))!
        let renewal = SubscriptionDateRecord(date: day, kind: .renewal)
        state.accounts[1]?.subscriptionDate = renewal
        _ = state.recordOriginal(reading(200, primary: nil, secondary: nil, error: "unavailable"))
        try require(state.accounts[1]?.updated == Date(timeIntervalSince1970: 200) &&
                    state.accounts[1]?.quotaTimestamp == Date(timeIntervalSince1970: 100), "Keep identity and cached quota timestamps independent")
        try require(state.accounts[1]?.second?.remaining == 42 && state.accounts[1]?.error != nil, "Keep previously verified windows on a failed quota read")
        try require(state.accounts[1]?.avatarURL == initial.avatarURL && state.accounts[1]?.subscriptionDate == renewal, "Unattributable metadata must not erase the prior personal image or date")
        var partial = reading(300, primary: first, secondary: nil)
        partial.avatarVerified = true  // official active person has removed their image
        _ = state.registerProfile(partial, profileID: 20)
        try require(state.accounts[1]?.second == nil && state.accounts[1]?.quotaTimestamp == partial.fetchedAt,
                    "A partial fresh response never mixes in stale quota windows")
        try require(state.accounts[1]?.avatarURL == nil && state.accounts[1]?.subscriptionDate?.source == .manual,
                    "Verified avatar removal and independent authorization keep the manually entered date")
        let restored = try JSONDecoder().decode(WorkspaceState.self, from: JSONEncoder().encode(state))
        try require(restored.accounts[1]?.subscriptionDate?.kind == .renewal &&
                    calendar.isDate(restored.accounts[1]!.subscriptionDate!.date, inSameDayAs: day),
                    "Persist the calendar day and its renewal meaning independently of refreshes")
        let expiration = SubscriptionDateRecord(date: day, kind: .expiration)
        try require(expiration != renewal, "Expiration and next billing date are distinct events")
        state.accounts[1]?.subscriptionDate = nil
        _ = state.recordOriginal(initial)
        try require(state.accounts[1]?.subscriptionDate == nil, "An intentionally cleared date stays clear")

        var recent = reading(600, primary: first, secondary: second)
        recent.subscriptionActiveUntil = Date(timeIntervalSince1970: 4_000)
        recent.subscriptionCheckedAt = Date(timeIntervalSince1970: 500)
        _ = state.recordOriginal(recent)
        state.accounts[1]?.subscriptionDate = renewal
        var olderCopy = reading(700, primary: nil, secondary: nil)
        olderCopy.subscriptionActiveUntil = Date(timeIntervalSince1970: 3_000)
        olderCopy.subscriptionCheckedAt = Date(timeIntervalSince1970: 400)
        _ = state.registerProfile(olderCopy, profileID: 20)
        _ = state.recordOriginal(reading(800, primary: nil, secondary: nil, error: "temporarily unavailable"))
        let saved = try JSONDecoder().decode(WorkspaceState.self, from: JSONEncoder().encode(state))
        try require(saved.accounts[1]?.subscriptionActiveUntil == recent.subscriptionActiveUntil &&
                    saved.accounts[1]?.subscriptionCheckedAt == recent.subscriptionCheckedAt &&
                    saved.accounts[1]?.subscriptionDate == renewal,
                    "Retain the newest provider period and the independent manual date across profile reads and restarts")
        let profile = UUID()
        let today = calendar.date(byAdding: .day, value: -14, to: day)!
        state.accounts[1]?.browserStatus = .signedIn
        state.accounts[1]?.browserProfileID = profile
        let billing = BillingPeriod(plan: "plus", day: SubscriptionDateRecord(date: day, kind: .expiration, source: .billing))
        let wrongPlan = BillingPeriod(plan: "pro", day: billing.day)
        try require(!state.recordBillingPeriod(billing, profile: profile, email: "other@example.invalid", now: today) &&
                    !state.recordBillingPeriod(wrongPlan, profile: profile, email: initial.email!, now: today) &&
                    !state.recordBillingPeriod(billing, profile: UUID(), email: initial.email!, now: today) &&
                    !state.recordBillingPeriod(billing, profile: profile, email: initial.email!, now: day.addingTimeInterval(86400)),
                    "Do not import past periods, other identities, other web profiles or a different plan")
        try require(!state.accounts[1]!.needsBillingDate(at: today), "A manual date does not cause a background check")
        state.accounts[1]?.subscriptionDate = nil
        try require(state.accounts[1]!.needsBillingDate(at: today), "Check the signed-in web account after expiration")
        let firstFailure = BillingAttempt(issue: .offline, now: today)
        let next = today.addingTimeInterval(900)
        let secondFailure = BillingAttempt(issue: .offline, previous: firstFailure, now: next)
        try require(!firstFailure.canRetry(at: today.addingTimeInterval(899), manual: false) &&
                    firstFailure.canRetry(at: next, manual: false) &&
                    !secondFailure.canRetry(at: next.addingTimeInterval(3599), manual: false) &&
                    secondFailure.canRetry(at: next.addingTimeInterval(120), manual: true) &&
                    secondFailure.canRetry(at: next.addingTimeInterval(3600), manual: false),
                    "Stagger transient retries and let a manual refresh retry earlier")
        try require(!BillingAttempt(issue: .login, now: today).canRetry(at: day, manual: true) &&
                    !BillingAttempt(issue: .restricted, now: today).canRetry(at: next, manual: false),
                    "Do not repeat requests on a signed-out or rate-limited website")
        try require(state.recordWebStatus(.expired, profile: profile) &&
                    state.accounts[1]?.billingStatus == .login && state.accounts[1]?.signedIn == true &&
                    !state.recordBillingPeriod(billing, profile: profile, email: initial.email!, now: today),
                    "An expired web session leaves Codex signed in and rejects stale billing replies")
        try require(state.recordWebStatus(.signedIn, profile: profile) && state.accounts[1]?.billingStatus == .pending,
                    "Signing back in makes the missing date eligible for verification")
        try require(state.recordBillingPeriod(billing, profile: profile, email: initial.email!.uppercased(), now: today),
                    "A matching verified billing period should apply")
        var stale = reading(900, primary: first, secondary: second)
        stale.subscriptionActiveUntil = today.addingTimeInterval(-172800)
        stale.subscriptionCheckedAt = today.addingTimeInterval(-250000)
        stale.subscriptionIssuedAt = today.addingTimeInterval(30)
        _ = state.recordOriginal(stale)
        let renewed = try JSONDecoder().decode(WorkspaceState.self, from: JSONEncoder().encode(state))
        try require(renewed.accounts[1]?.currentBillingDay(at: today) == billing.day &&
                    renewed.accounts[1]?.needsBillingDate(at: today) == false &&
                    renewed.accounts[1]?.needsBillingDate(at: day.addingTimeInterval(86400)) == true,
                    "A newly issued login with stale dates must not undo a verified renewal, including after relaunch")
        state.accounts[1]?.subscriptionDate = renewal
        let free = CodexAccountSnapshot(email: recent.email, plan: "free", primary: nil, secondary: nil,
                                        fetchedAt: Date(), signedIn: true, ordinaryUsageAllowed: nil,
                                        quotaError: nil, accountID: recent.accountID, userID: recent.userID)
        _ = state.recordOriginal(free)
        try require(state.accounts[1]?.subscriptionActiveUntil == nil && state.accounts[1]?.billingPeriod == nil && state.accounts[1]?.subscriptionDate == renewal,
                    "A free plan discards the old paid period and preserves the user's note")
    }

    private static func checkBrowserProfiles() throws {
        var state = WorkspaceState()
        var first = snapshot("first")
        let second = snapshot("second")
        _ = state.recordOriginal(first)
        _ = state.recordOriginal(second)
        let legacy = try JSONEncoder().encode(state)
        state = try JSONDecoder().decode(WorkspaceState.self, from: legacy)
        try require(state.accounts[1]?.browserProfileID == nil && state.accounts[1]?.displayAvatarURL == nil,
                    "Load account records without browser metadata")
        let profile = UUID(), other = UUID()
        let picture = URL(string: "https://cdn.openai.com/first.png")!
        let badge = WebAvatarBadge(initials: "IC", color: "#329ad1")!
        let malformed = Data(##"{"initials":"too long","color":"#329AD1"}"##.utf8)
        try require(badge.color == "#329AD1" && WebAvatarBadge(initials: "王", color: "#329AD1") != nil &&
                    WebAvatarBadge(initials: "\u{202E}X", color: "#329AD1") == nil &&
                    WebAvatarBadge(initials: "IC", color: "blue") == nil &&
                    (try? JSONDecoder().decode(WebAvatarBadge.self, from: malformed)) == nil,
                    "Accept valid visible initials and RGB colours")
        let official = URL(string: "https://images.openai.com/first.png")!
        let untrusted = URL(string: "https://example.invalid/first.png")!
        try require(!state.bindBrowserProfile(profile, to: 3) && state.bindBrowserProfile(profile, to: 1) &&
                    !state.bindBrowserProfile(profile, to: 2) && state.bindBrowserProfile(other, to: 2),
                    "Each browser profile belongs to one registered account")
        try require(state.accounts[1]?.webStatus == .signedOut &&
                    !state.recordWebStatus(.failed, profile: UUID()) &&
                    state.recordWebStatus(.signedIn, profile: profile) &&
                    state.recordWebStatus(.expired, profile: profile) &&
                    !state.recordWebStatus(.unknown, profile: profile), "Persist only observed website states")
        let restored = try JSONDecoder().decode(WorkspaceState.self, from: JSONEncoder().encode(state))
        try require(restored.accounts[1]?.webStatus == .expired && restored.accounts[1]?.browserWasSignedIn == true &&
                    restored.accounts[2]?.webStatus == .signedOut, "Keep alerts separate across sessions and accounts")
        var migrated = restored
        let local = UUID()
        try require(migrated.prepareWebStatuses(for: local) && migrated.accounts[1]?.webStatus == .unknown &&
                    migrated.accounts[1]?.browserProfileID == profile, "Keep the profile but discard another Mac's login result")
        _ = migrated.recordWebStatus(.expired, profile: profile)
        migrated = try JSONDecoder().decode(WorkspaceState.self, from: JSONEncoder().encode(migrated))
        try require(!migrated.prepareWebStatuses(for: local) && migrated.accounts[1]?.webStatus == .expired &&
                    migrated.prepareWebStatuses(for: UUID()) && migrated.accounts[1]?.webStatus == .unknown,
                    "Retain verified results across restarts only on the same Mac")
        try require(WebSignInStatus.expired.requiresLogin && WebSignInStatus.signedOut.requiresLogin &&
                    !WebSignInStatus.failed.requiresLogin && !WebSignInStatus.unknown.requiresLogin,
                    "Only confirmed sign-outs and expirations prompt for login")
        _ = migrated.recordWebStatus(.signedOut, profile: profile)
        try require(!migrated.invalidateWebLogin(profile: profile, previously: .expired) &&
                    migrated.invalidateWebLogin(profile: profile, previously: .signedOut) &&
                    migrated.accounts[1]?.webStatus == .unknown, "Clear only the specific stale login prompt")
        try require(migrated.recordCheckedWebIdentity(email: second.email!, profile: profile) &&
                    migrated.accounts[1]?.browserAppearance?.mismatched == true && migrated.accounts[1]?.webStatus == .unknown,
                    "Store an observed identity mismatch on a new Mac without issuing a login alert")
        try require(migrated.recordCheckedWebIdentity(email: first.email!, profile: profile) &&
                    migrated.accounts[1]?.browserAppearance?.mismatched != true, "Clear a mismatch when the account matches again")
        try require(!state.recordBrowserAvatar(picture, email: second.email!, profile: profile) &&
                    !state.recordBrowserAvatar(picture, email: first.email!, profile: UUID()) &&
                    !state.recordBrowserAvatar(nil, badge: badge, email: nil, profile: profile) &&
                    !state.recordBrowserAvatar(nil, badge: badge, email: second.email, profile: profile) &&
                    !state.recordBrowserAvatar(untrusted, email: first.email!, profile: profile),
                    "Reject mismatched identity, unbound profiles, and unknown avatar hosts")
        try require(state.recordBrowserAvatar(picture, email: " FIRST@example.invalid\n", profile: profile) &&
                    !state.recordBrowserAvatar(picture, email: first.email!, profile: profile),
                    "Store the visible profile photo once for a matching email")
        try require(state.recordBrowserAvatar(nil, badge: badge, email: first.email, profile: profile) &&
                    state.accounts[1]?.browserAvatarURL == nil &&
                    !state.recordBrowserAvatar(nil, badge: badge, email: first.email, profile: profile),
                    "A verified initials-only avatar replaces the previous web photo")
        try require(state.recordBrowserAvatar(picture, email: first.email, profile: profile),
                    "Prefer a photo when the website provides one again")
        first.avatarURL = official
        _ = state.recordOriginal(first)
        state = try JSONDecoder().decode(WorkspaceState.self, from: JSONEncoder().encode(state))
        try require(state.accounts[1]?.displayAvatarURL == official && state.accounts[1]?.browserProfileID == profile &&
                    state.accounts[1]?.browserAvatarURL == picture && state.accounts[1]?.webAvatarBadge == badge &&
                    state.accounts[2]?.displayAvatarURL == nil && state.accounts[2]?.webAvatarBadge == nil,
                    "Keep separate browser metadata over account refresh and restart")
        first.avatarURL = nil
        first.avatarVerified = true
        _ = state.registerProfile(first, profileID: 12)
        try require(state.accounts[1]?.displayAvatarURL == picture && state.bindBrowserProfile(profile, to: 1) &&
                    state.accounts[1]?.browserAvatarURL == picture, "Reauthorizing the same browser keeps its avatar")
        try require(state.bindBrowserProfile(UUID(), to: 1) && state.accounts[1]?.browserAvatarURL == nil &&
                    state.accounts[1]?.webAvatarBadge == nil &&
                    !state.recordBrowserAvatar(picture, email: first.email!, profile: profile),
                    "Replacing the browser retires its old avatar and subsequent updates")
    }

    private static func checkHistory() throws {
        var state = WorkspaceState()
        let first = snapshot("first")
        let second = snapshot("second")
        let logout = snapshot("", signedIn: false)
        try require(state.recordOriginal(first, reservedSlots: [1,2,3]) == .added(4), "Keep unimported legacy IDs available")
        try require(state.originalSlot == 4 && state.isOriginalOnly(4), "First observed location is live")
        try require(state.recordOriginal(second, reservedSlots: [1]) == .added(2), "Allocate a free account ID")
        try require(state.accounts[4]?.email == first.email && state.accounts[4]?.signedIn == false, "Retain signed-out identity")
        try require(state.recordOriginal(first) == .matched(4), "Return to the same account ID")
        try require(state.recordOriginal(logout) == .signedOut && state.originalSlot == nil && state.accounts.count == 2, "Keep identities across sign-out")
        try require(state.accounts[4]?.signedIn == false, "Original-only authorization is no longer active")
        let roundTrip = try JSONDecoder().decode(WorkspaceState.self, from: JSONEncoder().encode(state))
        try require(roundTrip.isOriginalOnly(4) && roundTrip.isOriginalOnly(2) && roundTrip.originalSlot == nil, "Round trip known sign-out")
        _ = state.recordOriginal(second)
        try require(state.registerProfile(first, profileID: 171) == .matched(4) && state.profileID(for: 4) == 171, "Bind a distinct profile to an observed identity")
        try require(state.accounts.count == 2 && state.originalSlot == 2, "Manual authorization must retain the current original account")
        try require(state.registerProfile(snapshot("stranger"), profileID: 171) == .unidentified, "Protect profile bindings from a different identity")
        _ = state.recordOriginal(first)
        _ = state.recordOriginal(logout)
        try require(state.accounts[4]?.signedIn == true, "A separate authorization survives original-window logout")

        let oldAccounts = [1:AccountRecord(snapshot: first), 2:AccountRecord(snapshot: second)]
        let payload = try JSONSerialization.jsonObject(with: JSONEncoder().encode(oldAccounts))
        var legacy: [String: Any] = ["accounts":payload, "mainIsFirst":true, "selection":2,
                                      "task":["directory":"file:///discarded/", "title":"old project"]]
        func decodeLegacy() throws -> WorkspaceState {
            try JSONDecoder().decode(WorkspaceState.self, from: JSONSerialization.data(withJSONObject: legacy))
        }
        let oldest = try decodeLegacy()
        try require(oldest.originalSlot == 1 && oldest.isOriginalOnly(1) && oldest.profileID(for: 2) == 2, "Migrate oldest original-01 and numeric profiles")
        legacy["originalLoginHistory"] = ["activeSlot":2, "originalOnlySlots":[2]]
        var migrated = try decodeLegacy()
        try require(migrated.originalSlot == 2 && migrated.isOriginalOnly(2) && migrated.profileID(for: 1) == 1, "Migrate explicit original history")
        let encoded = try JSONSerialization.jsonObject(with: JSONEncoder().encode(migrated)) as! [String:Any]
        try require(encoded["task"] == nil && migrated.accounts.count == 2 && migrated.selection == 2, "Migrate account state without retired project bookmarks")
        try require(migrated.recordOriginal(first) == .matched(1) && migrated.accounts[2]?.signedIn == false, "Archive legacy original login after switching")
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent("gpt20x-migration-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temp) }
        let legacyFile = temp.appendingPathComponent("workspace-v1.json")
        let originalBytes = try JSONSerialization.data(withJSONObject: legacy)
        try originalBytes.write(to: legacyFile)
        let store = WorkspaceStore(directory: temp)
        var imported = try store.load()
        try require(imported.originalSlot == 2 && imported.accounts.count == 2, "Import the original workspace when there is no account file")
        imported.selection = 1
        try store.save(imported)
        try require(try Data(contentsOf: legacyFile) == originalBytes, "Old bookmarks and original JSON are preserved byte for byte")
        try require(try store.load().selection == 1, "The new account file takes precedence over legacy data")
        let newFile = temp.appendingPathComponent("accounts-v2.json")
        let newJSON = try JSONSerialization.jsonObject(with: Data(contentsOf: newFile)) as! [String:Any]
        try require(newJSON["task"] == nil, "The new account-only file does not store the retired task bookmark")
        try Data("invalid".utf8).write(to: newFile)
        do {
            _ = try store.load()
            throw LoginCheckError("Corrupt new data must not resurrect an older selection")
        } catch is DecodingError { }

        var many = WorkspaceState()
        for index in 1...80 {
            try require(many.recordOriginal(snapshot("person" + String(index))) == .added(index), "Grow past the former six-slot limit")
        }
        try require(many.accounts.count == 80 && many.recordOriginal(snapshot("person7")) == .matched(7), "Dynamic account IDs stay stable")

        var teams = WorkspaceState()
        let org1 = snapshot("worker", workspace: "org1")
        let org2 = snapshot("worker", workspace: "org2")
        try require(teams.recordOriginal(org1) == .added(1) && teams.recordOriginal(org2) == .added(2), "Keep workspace identities distinct")
        try require(teams.recordOriginal(snapshot("worker", workspace:nil)) == .unidentified, "An incomplete identity must not choose an arbitrary workspace")
        try require(teams.recordOriginal(org1) == .matched(1), "Complete identity recovers the correct workspace")
        let neighbor = snapshot("neighbor", workspace: "org1")
        try require(teams.recordOriginal(neighbor) == .added(3), "Workspace alone does not identify its member")
        var unknown = snapshot("", workspace: "org1", email:" ")
        unknown.userID = nil
        try require(teams.recordOriginal(unknown) == .unidentified && teams.accounts.count == 3, "Skip unidentified member")
        var legacyRecord = AccountRecord(snapshot: org1)
        legacyRecord.userID = nil
        legacyRecord.email = "  WORKER@EXAMPLE.INVALID  "
        try require(legacyRecord.matches(org1) && !legacyRecord.matches(org2), "Email fallback is normalized and respects workspace")
        let changedEmail = snapshot("renamed", workspace: "org1", userID:"user-worker")
        try require(AccountRecord(snapshot: org1).matches(changedEmail), "User ID survives email changes")
    }

    @MainActor private static func checkWatcher() async throws {
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent("gpt20x-observer-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temp) }
        let fixture = CodexAccounts(baseDirectory: temp, executable: URL(fileURLWithPath: CommandLine.arguments[0]))
        let file = temp.appendingPathComponent("fixture-identity")
        let stamp = temp.appendingPathComponent("auth.json")
        func calls(_ method: String) -> Int {
            let trace = (try? String(contentsOf: temp.appendingPathComponent("rpc-trace"), encoding: .utf8)) ?? ""
            return trace.split(separator: "\n").filter { $0 == method }.count
        }
        func setIdentity(_ name: String) throws {
            try Data(name.utf8).write(to: file, options: .atomic)
            // Intentionally not JSON: the observer never decodes or reads a credential file.
            try Data(UUID().uuidString.utf8).write(to: stamp, options: .atomic)
        }
        var received: [CodexAccountSnapshot] = []
        var errors = 0
        let clock = TestUptime()
        let observer = OriginalLoginObserver(accounts: fixture, home: temp, uptime: { clock.now },
                                            onSnapshot: { received.append($0) },
                                            onError: { _ in errors += 1 })
        defer { observer.stop() }
        try setIdentity("alpha")
        observer.start()
        try await wait { received.count == 1 }
        try require(received.last?.email == "alpha@example.invalid" && received.last?.primary?.remainingPercent == 90,
                    "Startup reads a real RPC-shaped, attributable account")
        try require(calls("account/read") == 1 && calls("account/rateLimits/read") == 1, "Probe identity and quota in one backend session")
        observer.checkNow()
        try await wait { received.count == 2 }
        try setIdentity("beta")
        observer.checkIfChanged()
        try await wait { received.count == 3 }
        try require(received.last?.email == "beta@example.invalid", "Detect account change on file replacement")
        try setIdentity("error")
        observer.checkIfChanged()
        try await wait { errors == 1 }
        try require(received.count == 3 && received.last?.signedIn == true, "Read failure must not log out the known account")
        // Restore the same backend identity without touching the metadata stamp or forcing
        // a scan. This models a transient official service failure with no user sign-in.
        try Data("beta".utf8).write(to: file, options: .atomic)
        clock.now += 2
        observer.checkIfChanged()
        try await Task.sleep(nanoseconds: 80_000_000)
        try require(received.count == 3 && errors == 1, "Backoff must avoid immediate repeated reads")
        clock.now += 2
        observer.checkIfChanged()
        try await wait { received.count == 4 }
        try require(received.last?.email == "beta@example.invalid", "Re-report the same recovered identity before the 90-second cadence")
        let previousProbes = calls("account/read")
        let previousQuota = calls("account/rateLimits/read")
        clock.now += 10
        observer.checkIfChanged()
        try await Task.sleep(nanoseconds: 80_000_000)
        try require(calls("account/read") == previousProbes, "Idle polling retains its long interval")
        observer.setPanelVisible(true)
        try await wait { calls("account/read") == previousProbes + 1 }
        try Data("gamma".utf8).write(to: file, options: .atomic)
        // Simulate a new Keychain login with no auth.json event.
        clock.now += 4
        try await wait {
            observer.checkIfChanged()
            return received.count == 5
        }
        try require(received.last?.email == "gamma@example.invalid", "Detect an identity change in four seconds with the panel open")
        try require(calls("account/rateLimits/read") == previousQuota + 1, "Only the new identity requests quota")
        observer.setPanelVisible(false)
        let settledProbes = calls("account/read")
        clock.now += 5
        observer.checkIfChanged()
        try await Task.sleep(nanoseconds: 80_000_000)
        try require(calls("account/read") == settledProbes, "Closing the panel restores the normal background cadence")
        try setIdentity("gamma")
        observer.checkIfChanged()
        try await wait { received.count == 6 }
        try require(received.last?.email == "gamma@example.invalid", "Renewed login metadata updates the same person's subscription")
        try setIdentity("out")
        observer.checkIfChanged()
        try await wait { received.count == 7 }
        try require(received.last?.signedIn == false, "Official sign-out clears the active identity")
    }

    @MainActor private static func checkRegistration() async throws {
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent("gpt20x-register-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: temp) }
        let profiles = temp.appendingPathComponent("Profiles")
        let fixture = CodexAccounts(baseDirectory: profiles, executable: URL(fileURLWithPath: CommandLine.arguments[0]))
        let store = WorkspaceStore(directory: temp.appendingPathComponent("Store"))
        var state = WorkspaceState()
        _ = state.recordOriginal(snapshot("other"))
        let first = try await fixture.authorizeProfile { _ in }
        try require(fixture.profileIDs().isEmpty, "Pending OAuth must not consume an account or profile ID")
        let badStore = WorkspaceStore(directory: temp.appendingPathComponent("not-a-directory"))
        try Data().write(to: badStore.directory)
        do {
            _ = try badStore.register(first, in: &state)
            throw LoginCheckError("Unexpected success for unwritable state")
        } catch is LoginCheckError { throw LoginCheckError("Metadata write unexpectedly succeeded") }
        catch { }
        try require(fixture.profileIDs().isEmpty && state.accounts.count == 1, "Registration failure rolls back the published profile")
        let browser = UUID()
        try require(try store.register(first, in: &state, browserProfile: browser) == .added(2), "Register and persist a staged account")
        guard let firstProfile = state.profileID(for: 2) else { throw LoginCheckError("Missing profile binding") }
        try require(state.originalSlot == 1 && state.matchingAccount(for: first.snapshot) == 2 && state.selection == 2,
                    "Keep the original identity and select the newly authorized account")
        let registered = try store.load()
        try require(registered.selection == 2 && registered.accounts[2]?.browserProfileID == browser,
                    "Persist the selection and browser in the registration transaction")
        let live = try await fixture.read(slot: firstProfile)
        try require(live.email == first.snapshot.email && live.signedIn, "Published profile survives directory promotion")
        state.selection = 1
        let another = try await fixture.authorizeProfile { _ in }
        try require(try store.register(another, in: &state, reusingProfile: firstProfile, browserProfile: UUID()) == .matched(2),
                    "Reuse the same verified authorization")
        try require(try store.load().accounts[2]?.browserProfileID == browser, "Keep the existing browser when registering a duplicate login")
        try require(fixture.profileIDs() == [firstProfile], "Discard redundant staging directory")
        try require(state.selection == 2 && state.originalSlot == 1, "Reregistering selects the same account without changing the desktop login")
        let renewed = try await fixture.authorizeProfile { _ in }
        try require(try store.register(renewed, in: &state) == .matched(2), "Replace an expired authorization without adding an account")
        let saved = try store.load()
        try require(saved.profileID(for: 2) != firstProfile && saved.originalSlot == 1, "Persist the renewed profile binding")
        try require(saved.recoverableProfileIDs(from: fixture.profileIDs()).isEmpty && fixture.hasProfile(for: firstProfile), "Retain old local data but never reimport superseded authorization")
        let hidden = try FileManager.default.contentsOfDirectory(atPath: profiles.path)
        try require(!hidden.contains(where: { $0.hasPrefix(".oauth-") }), "All staging directories are gone")

        let replaced = try await fixture.authorizeProfile { _ in }
        let stagedNames = try FileManager.default.contentsOfDirectory(atPath: profiles.path)
        guard let stagingName = stagedNames.first(where: { $0.hasPrefix(".oauth-") }) else { throw LoginCheckError("Missing stage") }
        let stagingURL = profiles.appendingPathComponent(stagingName)
        try FileManager.default.moveItem(at: stagingURL, to: temp.appendingPathComponent("moved-stage"))
        try FileManager.default.createDirectory(at: stagingURL, withIntermediateDirectories: false)
        do {
            _ = try store.register(replaced, in: &state, reusingProfile: saved.profileID(for: 2))
            throw LoginCheckError("Accepted an unrelated staging directory")
        } catch CodexAccountError.unsafeDirectory { }
        replaced.discard()
        try require(FileManager.default.fileExists(atPath: stagingURL.path), "Cleanup must never remove a replacement directory")
        try require(try store.load().profileID(for: 2) == saved.profileID(for: 2), "Wrong-directory OAuth keeps the old binding intact")
    }

    @MainActor private static func wait(until predicate: () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(8))
        while !predicate() {
            if ContinuousClock.now >= deadline { throw LoginCheckError("Observer timed out") }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
    }

    @MainActor private static func officialSmoke() async throws {
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent("gpt20x-original-smoke-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temp) }
        var last: CodexAccountSnapshot?
        var failure: Error?
        let observer = OriginalLoginObserver(accounts: CodexAccounts(), home: temp,
                                            onSnapshot: { last = $0 }, onError: { failure = $0 })
        defer { observer.stop() }
        observer.start()
        try await wait { last != nil || failure != nil }
        if let failure { throw failure }
        try require(last?.signedIn == false, "The installed official backend must report an empty home as signed out")
        print("Original login observer read a clean home through the installed Codex app-server.")
    }

    private static func serveFixture() throws {
        guard let path = ProcessInfo.processInfo.environment["CODEX_HOME"] else { throw LoginCheckError("Missing CODEX_HOME") }
        let directory = URL(fileURLWithPath: path)
        while let line = readLine() {
            let bytes = Data(line.utf8)
            let request = try JSONSerialization.jsonObject(with: bytes) as? [String: Any]
            guard let id = request?["id"] as? Int else { continue }
            let name = (try? String(contentsOf: directory.appendingPathComponent("fixture-identity"), encoding: .utf8)) ?? "manual"
            if let method = request?["method"] as? String, method.hasPrefix("account/") {
                let traceFile = directory.appendingPathComponent("rpc-trace")
                let trace = (try? String(contentsOf: traceFile, encoding: .utf8)) ?? ""
                try Data((trace + method + "\n").utf8).write(to: traceFile, options: .atomic)
            }
            var message: [String: Any] = ["id":id]
            switch request?["method"] as? String {
            case "initialize":
                message["result"] = ["codexHome":path]
            case "accountSession/list":
                message["result"] = ["sessions":[]]
            case "account/login/start":
                let notice: [String:Any] = ["method":"account/login/completed", "params":["loginId":"manual", "success":true]]
                var bytes = try JSONSerialization.data(withJSONObject: notice)
                bytes.append(10)
                try FileHandle.standardOutput.write(contentsOf: bytes)
                message["result"] = ["type":"chatgpt", "authUrl":"https://auth.openai.com/login", "loginId":"manual"]
            case "account/read" where name == "error":
                message["error"] = ["code":-1, "message":"network unavailable"]
            case "account/read" where name == "out":
                message["result"] = ["account":NSNull(), "requiresOpenaiAuth":true]
            case "account/read":
                message["result"] = ["account":["type":"chatgpt", "email":"\(name)@example.invalid", "planType":"plus"],
                                     "userId":"user-\(name)", "workspaceRouting":["chatgptAccountId":"personal"]]
            case "account/rateLimits/read":
                message["result"] = ["rateLimits":["primary":["usedPercent":10, "windowDurationMins":300]]]
            default: throw LoginCheckError("Unexpected observer RPC")
            }
            var data = try JSONSerialization.data(withJSONObject: message)
            data.append(10)
            try FileHandle.standardOutput.write(contentsOf: data)
        }
    }
}
