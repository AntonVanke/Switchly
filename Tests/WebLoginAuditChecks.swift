import WebKit

@MainActor
enum WebLoginAuditChecks {
    struct Failure: Error { let scenario: String }

    static func run() async throws {
        _ = NSApplication.shared
        func item(_ id: Int, profile: UUID? = UUID()) -> WorkspaceAccountItem {
            WorkspaceAccountItem(id: id, profile: profile, title: "测试账号", status: .signedOut,
                                 wasSignedIn: true, current: false, email: "person\(id)@example.invalid")
        }
        let accounts = [item(1), item(2), item(3), item(4), item(5, profile: nil), item(6)]
        let profiles = accounts.compactMap(\.profile)
        defer { for id in profiles { WKWebsiteDataStore.remove(forIdentifier: id) { _ in } } }
        let page = URL(string: "https://chatgpt.com/")!
        let menu = """
        <nav><button data-testid="accounts-profile-button" aria-haspopup="menu" aria-controls="m" aria-expanded="false"
                     onclick="this.setAttribute('aria-expanded','true'); document.querySelector('#m').hidden=false">
                     Account</button></nav>
        <div id="m" hidden role="menu"><span>person1@example.invalid</span><button role="menuitem">other@example.invalid</button></div>
        """
        let profileHTML = { (email: String) in "<nav><button data-testid='accounts-profile-button'>" + email + "</button></nav>" }
        let guest = "<header><button data-testid='login-button'>登录</button></header>"
        let accountURL = URL(string: "https://chatgpt.com/settings/account")!
        let settings = """
        <main><h1>账户</h1><div><div>电子邮箱</div><p>与你的账户关联的电子邮箱地址</p>
        <span id="email"></span><button id="edit">更改</button></div>
        <article data-message-id="2">other@example.invalid</article></main>
        <script>setTimeout(() => {
          document.querySelector('#email').textContent = 'PERSON1@example.invalid';
          document.querySelector('#edit').setAttribute('aria-label', '更改电子邮箱：PERSON1@example.invalid');
        }, 650);</script>
        """
        var html = [profiles[0]:menu, profiles[1]:profileHTML("someone-else@example.invalid"),
                    profiles[2]:profileHTML("昵称"), profiles[3]:guest, profiles[4]:"<p>Offline</p>"]
        var pages = [profiles[4]: URL(string: "https://chatgpt.com/auth/error")!]
        var loads: [UUID: Int] = [:]
        let audit = WebLoginAudit(timeout: .seconds(5)) { id, web in
            loads[id, default: 0] += 1
            let base = pages[id] ?? page
            let policy = "<meta http-equiv='Content-Security-Policy' content=\"default-src 'none'; script-src 'unsafe-inline'\">"
            web.loadHTMLString(policy + (html[id] ?? ""), baseURL: base)
        }
        func finish() async throws {
            let deadline = ContinuousClock.now + .seconds(20)
            while audit.running, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(50)) }
            guard !audit.running else { throw Failure(scenario: "Audit timed out") }
        }
        audit.start(accounts)
        try await finish()
        guard audit.total == 6, audit.completed == audit.total,
              audit.results == [1:.online, 2:.mismatch, 3:.unconfirmed, 4:.needsLogin, 5:.needsLogin, 6:.unconfirmed],
              audit.reasons == [3:"网页未显示账号邮箱", 6:"网页登录页返回错误"],
              profiles.allSatisfy({ loads[$0] == 1 }) else {
            throw Failure(scenario: "Account menu verification, no profile, sign-out, mismatched identity or unknown result")
        }

        html[profiles[1]] = profileHTML("person2@example.invalid")
        audit.retry(accounts[1])
        try await finish()
        guard audit.results[2] == .online, loads[profiles[1]] == 2, audit.completed == 6 else {
            throw Failure(scenario: "Retry without reusing the previous result")
        }
        pages[profiles[0]] = accountURL
        html[profiles[0]] = settings
        pages[profiles[2]] = accountURL
        html[profiles[2]] = """
        <main><div>Account settings</div>
        <button aria-label="Change email address: another@example.invalid">Edit</button></main>
        """
        audit.retry(accounts[0])
        audit.retry(accounts[2])
        try await finish()
        guard audit.results[1] == .online, audit.results[3] == .mismatch, audit.reasons[3] == nil else {
            throw Failure(scenario: "Hydrated account settings confirm the matching owner and identify a different owner")
        }
        html[profiles[2]] = "<main><section><strong>Email address</strong><p>person3@example.invalid</p></section></main>"
        audit.retry(accounts[2])
        try await finish()
        guard audit.results[3] == .online else { throw Failure(scenario: "Read the email displayed in the account settings row") }
        audit.start(accounts)
        audit.reconcile(Array(accounts.dropFirst()))
        try await finish()
        guard audit.results[1] == nil, audit.total == 5, audit.completed == 5 else {
            throw Failure(scenario: "An obsolete check published a result after the account was removed")
        }
        audit.retry(accounts[1])
        audit.authorizationStarted(for: profiles[1])
        try await finish()
        guard audit.results[2] == .unconfirmed, audit.reasons[2] == "正在授权" else { throw Failure(scenario: "Do not inspect an account while authorizing") }
        var order: [UUID] = []
        var checked: [Int] = []
        let cold = WebLoginAudit(timeout: .seconds(2)) { profile, web in
            let firstLoad = !order.contains(profile)
            order.append(profile)
            let body = profile == profiles[0] && !firstLoad ? settings : "<main><h1>账户</h1></main>"
            let source = profile == profiles[2] ? URL(string: "https://chatgpt.com/auth/error")! : accountURL
            let policy = "<meta http-equiv='Content-Security-Policy' content=\"default-src 'none'; script-src 'unsafe-inline'\">"
            web.loadHTMLString(policy + body, baseURL: source)
        }
        cold.didCheck = { id, _, _, _, _ in checked.append(id) }
        func completeColdCheck() async throws {
            let stop = ContinuousClock.now + .seconds(15)
            while cold.running, ContinuousClock.now < stop { try await Task.sleep(for: .milliseconds(50)) }
            guard !cold.running else { throw Failure(scenario: "Cold account page never completed") }
        }
        cold.start(Array(accounts.prefix(3)))
        try await completeColdCheck()
        guard Array(order.prefix(3)) == Array(profiles.prefix(3)), order.count == 5,
              Set(order.suffix(2)) == Set(profiles.prefix(2)), checked.sorted() == [1, 2, 3],
              cold.results == [1:.online, 2:.unconfirmed, 3:.unconfirmed] else {
            throw Failure(scenario: "Retry blank account pages once after the first pass; never retry an explicit error")
        }
        cold.retry(accounts[1])
        try await completeColdCheck()
        guard order.count == 6, checked.last == 2 else { throw Failure(scenario: "Manual retry should run exactly once") }
        print("Web login audit checks passed: scoped profile identity, sign-out, retry, missing profiles and account changes.")
    }
}
