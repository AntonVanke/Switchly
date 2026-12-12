import Foundation

@MainActor
enum LoginLinkChecks {
    private struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    @MainActor private final class Fixture {
        var installed = [LoginBrowser]()
        var defaultOpens = 0
        var delivered = [URL]()
        var copied = [URL]()
        var clipboardRevision = 0
        var clipboardCleared = false
        var browserResult: CheckedContinuation<Bool, Never>?
    }

    @MainActor private final class WebFixture: AccountWebBrowsing, WorkspaceAuthorizationPresenting {
        var opened: [(profile: UUID, url: URL)] = []
        var webStarts: [(flow: UUID, profile: UUID)] = []
        var presented: [(flow: UUID, profile: UUID, account: Int?, url: URL)] = []
        var releases: [UUID: () -> Void] = [:]
        var outcomes: [UUID: Bool] = [:]
        var selectedWebAccounts: [UUID: Int] = [:]
        var discarded: [UUID] = []

        func open(profile: UUID, url: URL, title: String,
                  onAvatar: @escaping @MainActor (String, URL) -> Void) throws {
            opened.append((profile, url))
        }
        func discard(profile: UUID) { discarded.append(profile) }
        func showWebEnrollment(flow: UUID, profile: UUID) throws { webStarts.append((flow, profile)) }

        func showAuthorization(flow: UUID, profile: UUID, account: Int?, title: String, url: URL) throws {
            presented.append((flow, profile, account, url))
        }

        func endAuthorization(flow: UUID, profile: UUID, succeeded: Bool, account: Int?, onRelease: @escaping () -> Void) {
            outcomes[flow] = succeeded
            selectedWebAccounts[flow] = account
            releases[flow] = onRelease
        }
    }

    static func run(in directory: URL, executable: URL, candidate: URL) async throws {
        let fm = FileManager.default
        let profiles = directory.appendingPathComponent("Profiles")
        try fm.createDirectory(at: profiles, withIntermediateDirectories: true)
        try fm.copyItem(at: candidate, to: profiles.appendingPathComponent("candidate.json"))
        let browser = LoginBrowser(id: "test.browser", name: "Fixture Browser", applicationURL: directory.appendingPathComponent("Browser.app"))
        let fixture = Fixture()
        fixture.installed = [browser]
        let links = LoginLinkServices(browsers: { fixture.installed }, openInBrowser: { url, selected in
            guard selected == browser else { return false }
            fixture.delivered.append(url)
            return await withCheckedContinuation { fixture.browserResult = $0 }
        }, copy: { url in
            fixture.copied.append(url)
            fixture.clipboardRevision += 1
            return fixture.clipboardRevision
        }, clearCopy: { revision in
            if fixture.clipboardRevision == revision { fixture.clipboardCleared = true }
        })
        let accounts = CodexAccounts(baseDirectory: profiles, executable: executable)
        let model = AppModel(store: WorkspaceStore(directory: directory.appendingPathComponent("State")),
                             accounts: accounts, originalHome: directory.appendingPathComponent("Original"),
                             loginLinks: links) { _ in fixture.defaultOpens += 1; return false }
        guard model.loginBrowsers == [browser] else { throw Failure("Installed browser list was lost") }
        fixture.installed = []
        model.panelOpened()
        guard model.loginBrowsers.isEmpty else { throw Failure("Installed browsers must refresh when opening the panel") }
        fixture.installed = [browser]
        model.panelOpened()
        model.addAccount(using: .copyLink)
        try await wait { model.canShareLoginLink && fixture.copied.count == 1 }
        guard fixture.defaultOpens == 0, fixture.delivered.isEmpty else { throw Failure("Copy-only should not open a browser") }
        model.useLoginLink(.systemDefault)
        guard fixture.defaultOpens == 1, model.canShareLoginLink, model.notice != nil else { throw Failure("Recover from a failed launch using the same live authorization") }
        model.useLoginLink(.browser(browser))
        try await wait { fixture.browserResult != nil }
        model.useLoginLink(.copyLink)
        guard fixture.delivered == [fixture.copied[0]], fixture.copied == [fixture.copied[0], fixture.copied[0]] else { throw Failure("Every destination must receive the same session URL") }
        let latestNotice = model.notice
        fixture.browserResult?.resume(returning: false)
        fixture.browserResult = nil
        await Task.yield()
        guard model.notice == latestNotice else { throw Failure("A late browser failure must not replace the copy confirmation") }
        fixture.clipboardRevision += 1
        model.cancelOperation()
        model.useLoginLink(.copyLink)
        guard !model.canShareLoginLink, fixture.copied.count == 2, !fixture.clipboardCleared else { throw Failure("Cancel must invalidate the link and preserve newer clipboard contents") }
        try await wait { !model.busy }

        model.addAccount(using: .browser(browser))
        try await wait { fixture.browserResult != nil }
        fixture.browserResult?.resume(returning: true)
        fixture.browserResult = nil
        model.useLoginLink(.copyLink)
        let holdQuota = profiles.appendingPathComponent("hold-quota")
        try Data().write(to: holdQuota)
        defer { try? fm.removeItem(at: holdQuota) }
        try Data().write(to: profiles.appendingPathComponent("accept"))
        try await wait { !model.canShareLoginLink }
        guard model.busy, fixture.clipboardCleared else { throw Failure("Invalidate and clear the link immediately after official consent, even while quota is loading") }
        try fm.removeItem(at: holdQuota)
        try await wait { !model.busy }
        model.useLoginLink(.copyLink)
        guard !model.canShareLoginLink, fixture.clipboardCleared, fixture.copied.count == 3, model.slots.count == 1 else {
            throw Failure("A completed authorization must register the account and withdraw the temporary link")
        }
        try await checkBuiltIn(in: directory.appendingPathComponent("BuiltIn"), executable: executable,
                               candidate: candidate, links: links)
    }

    private static func checkBuiltIn(in directory: URL, executable: URL, candidate: URL, links: LoginLinkServices) async throws {
        let profiles = directory.appendingPathComponent("Profiles")
        try FileManager.default.createDirectory(at: profiles, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: candidate, to: profiles.appendingPathComponent("candidate.json"))
        let consent = profiles.appendingPathComponent("accept")
        let browser = WebFixture()
        let store = WorkspaceStore(directory: directory.appendingPathComponent("State"))
        let accounts = CodexAccounts(baseDirectory: profiles, executable: executable)
        let model = AppModel(store: store, accounts: accounts, originalHome: directory.appendingPathComponent("Original"),
                             loginLinks: links, webBrowser: browser)
        model.authorizationWindow = browser
        model.addAccount()
        try await wait { browser.webStarts.count == 1 }
        let abandoned = browser.webStarts[0]
        let staged = try FileManager.default.contentsOfDirectory(atPath: profiles.path)
        guard browser.presented.isEmpty, !model.canShareLoginLink, !staged.contains(where: { $0.hasPrefix(".oauth-") }) else {
            throw Failure("Wait for web sign-in before issuing the expiring authorization URL")
        }
        model.cancelWorkspaceAuthorization(flow: abandoned.flow)
        try await wait { !model.busy }
        guard browser.discarded.isEmpty else { throw Failure("The authorization view still holds the data store") }
        browser.releases.removeValue(forKey: abandoned.flow)?()
        guard browser.discarded == [abandoned.profile], model.slots.isEmpty else { throw Failure("Discard cancelled enrollment's web store") }

        model.addAccount()
        try await wait { browser.webStarts.count == 2 }
        let enrolled = browser.webStarts[1]
        let profile = enrolled.profile
        model.webEnrollmentReady(flow: abandoned.flow, profile: abandoned.profile, email: nil)
        model.cancelWorkspaceAuthorization(flow: abandoned.flow)
        guard !model.canShareLoginLink, model.busy else { throw Failure("Stale website events must not advance or cancel enrollment") }
        model.webEnrollmentReady(flow: enrolled.flow, profile: profile, email: nil)
        model.webEnrollmentReady(flow: enrolled.flow, profile: profile, email: nil)
        try await wait { browser.presented.count == 1 }
        guard browser.presented[0].profile == profile, browser.presented[0].flow == enrolled.flow else {
            throw Failure("The consent page must reuse the signed-in webpage's profile and flow")
        }
        try Data().write(to: consent)
        try await wait { !model.busy }
        browser.releases.removeValue(forKey: enrolled.flow)?()
        guard let slot = model.slots.first, let email = slot.email, profile != abandoned.profile,
              try store.load().accounts[slot.id]?.browserProfileID == profile, slot.webStatus == .signedIn,
              browser.outcomes[enrolled.flow] == true, browser.selectedWebAccounts[enrolled.flow] == slot.id, browser.opened.isEmpty else {
            throw Failure("Finish enrollment in the presenting window without opening another website")
        }
        let avatar = URL(string: "https://cdn.openai.com/test.png")!
        let badge = WebAvatarBadge(initials: "AB", color: "#654ABC")!
        model.receivedWebStatus(.signedIn, profile: profile)
        guard model.missingWebPortraits == [profile] else { throw Failure("Recover legacy signed-in profiles without a saved portrait") }
        model.receivedWebAvatar(nil, badge: badge, email: nil, profile: profile)
        let restored = AppModel(store: store, accounts: accounts, originalHome: directory.appendingPathComponent("Original"),
                                loginLinks: links, webBrowser: browser)
        guard restored.slots.first?.webAvatarBadge == badge, restored.missingWebPortraits.isEmpty, browser.opened.isEmpty,
              try store.load().accounts[slot.id]?.webAvatarBadge == nil else {
            throw Failure("Restore a signed-in profile's initials on launch without promoting them to a verified personal avatar")
        }
        restored.receivedWebStatus(.expired, profile: profile)
        guard restored.slots.first?.webAvatarBadge == nil, restored.missingWebPortraits.isEmpty else {
            throw Failure("An expired profile cannot reuse a session-scoped appearance or start recovery")
        }
        model.receivedWebAvatar(avatar, email: nil, profile: profile)
        guard model.slots.first?.avatarURL == avatar, try store.load().accounts[slot.id]?.browserAvatarURL == nil else {
            throw Failure("A profile-scoped photo stays separate from a verified personal photo")
        }
        model.receivedWebAvatar(avatar, email: "different@example.invalid", profile: profile)
        guard model.slots.first?.avatarURL == nil else { throw Failure("Avatar must belong to the expected account") }
        let afterMismatch = AppModel(store: store, accounts: accounts, originalHome: directory.appendingPathComponent("Original"),
                                     loginLinks: links, webBrowser: browser)
        afterMismatch.receivedWebAvatar(avatar, email: nil, profile: profile)
        guard afterMismatch.slots.first?.avatarURL == nil, afterMismatch.missingWebPortraits.isEmpty else {
            throw Failure("Remember mismatched website identity across a restart")
        }
        model.receivedWebAvatar(avatar, email: nil, profile: profile)
        guard model.slots.first?.avatarURL == nil else { throw Failure("Do not reuse the appearance of a mismatched identity") }
        model.receivedWebAvatar(avatar, email: email, profile: profile)
        guard model.slots.first?.avatarURL == avatar else { throw Failure("Display matching web avatar") }
        try FileManager.default.removeItem(at: consent)
        let reopened = AppModel(store: store, accounts: accounts, originalHome: directory.appendingPathComponent("Original"),
                                loginLinks: links, webBrowser: browser)
        reopened.authorizationWindow = browser
        reopened.openAccountWebsite(slot.id)
        reopened.authorizeAccount(slot.id)
        try await wait { browser.presented.count == 2 }
        let renewal = browser.presented[1]
        guard browser.opened.count == 1, browser.opened.first?.profile == profile,
              renewal.account == slot.id, renewal.profile == profile,
              renewal.url.host == "auth.openai.com" else { throw Failure("Use the saved website store in the workspace for reauthorization") }
        reopened.cancelOperation()
        try await wait { !reopened.busy }
        browser.releases.removeValue(forKey: renewal.flow)?()
        guard !browser.discarded.contains(profile) else { throw Failure("Cancelled reauthorization must retain the existing web session") }
        reopened.addAccount(using: .builtIn)
        try await wait { browser.webStarts.count == 3 }
        let unverified = browser.webStarts[2]
        reopened.webEnrollmentReady(flow: unverified.flow, profile: unverified.profile, email: email)
        try await wait { browser.presented.count == 3 }
        reopened.useLoginLink(.copyLink)
        try Data().write(to: consent)
        try await wait { !reopened.busy }
        browser.releases.removeValue(forKey: unverified.flow)?()
        guard browser.discarded.contains(unverified.profile), browser.outcomes[unverified.flow] == false,
              browser.selectedWebAccounts[unverified.flow] == nil,
              try store.load().accounts[slot.id]?.browserProfileID == profile else {
            throw Failure("Using an external authorization link must not replace a known website store")
        }
        try FileManager.default.removeItem(at: consent)
        reopened.addAccount()
        try await wait { browser.webStarts.count == 4 }
        let mismatch = browser.webStarts[3]
        reopened.webEnrollmentReady(flow: mismatch.flow, profile: mismatch.profile, email: "other@example.invalid")
        try await wait { browser.presented.count == 4 }
        try Data().write(to: consent)
        try await wait { !reopened.busy }
        browser.releases.removeValue(forKey: mismatch.flow)?()
        guard browser.outcomes[mismatch.flow] == false, browser.selectedWebAccounts[mismatch.flow] == nil,
              browser.discarded.contains(mismatch.profile), reopened.notice?.contains("不同账号") == true else {
            throw Failure("Reject a web identity that differs from the account returned by consent")
        }
        for (phase, status) in [WebSignInStatus.signedIn, .expired].enumerated() {
            try FileManager.default.removeItem(at: consent)
            reopened.receivedWebStatus(status, profile: profile)
            reopened.addAccount()
            let count = 5 + phase
            try await wait { browser.webStarts.count == count }
            let duplicate = browser.webStarts[count - 1]
            reopened.webEnrollmentReady(flow: duplicate.flow, profile: duplicate.profile, email: email.uppercased())
            try await wait { browser.presented.count == count }
            try Data().write(to: consent)
            try await wait { !reopened.busy }
            browser.releases.removeValue(forKey: duplicate.flow)?()
            let expected = status == .signedIn ? profile : duplicate.profile
            guard reopened.slots.count == 1, try store.load().accounts[slot.id]?.browserProfileID == expected,
                  reopened.slots.first?.webStatus == .signedIn, browser.selectedWebAccounts[duplicate.flow] == slot.id else {
                throw Failure("Reusing an account must open a signed-in web profile for that account")
            }
        }
        try await checkRemoval(in: directory, store: store, accounts: accounts, browser: browser, slot: slot.id)
    }

    private static func checkRemoval(in directory: URL, store: WorkspaceStore, accounts: CodexAccounts,
                                     browser: WebFixture, slot: Int) async throws {
        let fm = FileManager.default
        let original = directory.appendingPathComponent("Original")
        try fm.createDirectory(at: original, withIntermediateDirectories: true)
        let originalFile = original.appendingPathComponent("auth.json")
        let stored = try store.load()
        guard let profile = stored.profileID(for: slot), let website = stored.accounts[slot]?.browserProfileID else {
            throw Failure("Missing enrollment fixture")
        }
        let source = try accounts.home(for: profile).appendingPathComponent("auth.json")
        let originalBytes = try Data(contentsOf: source)
        try originalBytes.write(to: originalFile)
        let snapshot = try await accounts.read(slot: profile)
        let neighbor = CodexAccountSnapshot(email: "neighbor@example.invalid", plan: "plus", primary: nil,
            secondary: nil, fetchedAt: Date(), signedIn: true, ordinaryUsageAllowed: true, quotaError: nil,
            accountID: snapshot.accountID, userID: "neighbor")
        var next = stored
        next.recordOriginal(snapshot)
        _ = try accounts.home(for: 80)
        guard case .added(let other) = next.registerProfile(neighbor, profileID: 80) else {
            throw Failure("Expected a separate account for another member")
        }
        try store.save(next)
        let cache = store.directory.appendingPathComponent("usage-v1.json")
        let summary = Data(#"{"summary":{"lifetimeTokens":23}}"#.utf8)
        let reports = try [slot: AccountUsage(identity: UsageIdentity(next.accounts[slot]!), payload: summary, fetchedAt: Date()),
                           other: AccountUsage(identity: UsageIdentity(next.accounts[other]!), payload: summary, fetchedAt: Date())]
        try JSONEncoder().encode(reports).write(to: cache)
        let model = AppModel(store: store, accounts: accounts, originalHome: original, webBrowser: browser)
        model.receivedLogin(snapshot)
        model.removeAccount(slot)
        model.receivedLogin(snapshot)
        let remaining = try JSONDecoder().decode([Int: AccountUsage].self, from: Data(contentsOf: cache))
        let afterRemoval = try store.load()
        guard model.currentSlot == nil, model.slots.map(\.id) == [other], model.selectedSlot == other,
              !accounts.hasProfile(for: profile), accounts.hasProfile(for: 80), browser.discarded.contains(website),
              remaining.count == 1, remaining[other] == reports[other], try Data(contentsOf: originalFile) == originalBytes,
              afterRemoval.originalSlot == nil, afterRemoval.ignoresAutomaticLogin(snapshot),
              !afterRemoval.ignoresAutomaticLogin(neighbor) else {
            throw Failure("Remove only this account's saved login, website and usage while preserving the desktop login")
        }
        let restarted = AppModel(store: store, accounts: accounts, originalHome: original, webBrowser: browser)
        restarted.receivedLogin(snapshot)
        guard restarted.slots.map(\.id) == [other] else { throw Failure("Restart restored a removed identity") }
        let candidate = try await accounts.stageLocalProfile { _ in snapshot }
        var restored = try store.load()
        guard case .added(let fresh) = try store.register(candidate, in: &restored),
              fresh != slot, restored.recordOriginal(snapshot) == .matched(fresh) else {
            throw Failure("Explicit registration must permit the removed identity again")
        }
    }

    private static func wait(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(12)
        while !condition() {
            guard ContinuousClock.now < deadline else { throw Failure("Timed out waiting for a login link action") }
            try await Task.sleep(for: .milliseconds(20))
        }
    }
}
