import Foundation
import JavaScriptCore
import WebKit

@main
enum WebSignInChecks {
    @MainActor static func main() async {
        let start = Date(timeIntervalSince1970: 10_000)
        var evidence = WebSignInEvidence(.signedIn)
        evidence.observe(.guest, at: start)
        precondition(evidence.status == .signedIn)
        evidence.observe(.authenticated, at: start.addingTimeInterval(1))
        precondition(evidence.status == .signedIn)
        evidence.observe(.guest, at: start.addingTimeInterval(2))
        evidence.observe(.guest, at: start.addingTimeInterval(4))
        precondition(evidence.status == .expired)
        evidence.observe(nil, at: start.addingTimeInterval(5))
        precondition(evidence.status == .expired)
        evidence.observe(.authenticated, at: start.addingTimeInterval(6))
        precondition(evidence.status == .signedIn)
        evidence.observe(.logout, at: start.addingTimeInterval(7))
        evidence.observe(.unauthorized, at: start.addingTimeInterval(8))
        precondition(evidence.status == .signedOut)
        evidence.observe(.failure, at: start.addingTimeInterval(9))
        evidence.observe(.unauthorized, at: start.addingTimeInterval(10))
        precondition(evidence.status == .failed)
        evidence.observe(.authenticated, at: start.addingTimeInterval(11))
        precondition(!evidence.status.needsAttention)

        var fresh = WebSignInEvidence(.unknown)
        fresh.observe(.guest, at: start)
        fresh.observe(.guest, at: start.addingTimeInterval(2))
        precondition(fresh.status == .signedOut)
        precondition(WebSignInEvidence.navigation(URL(string: "https://chatgpt.com/")!, statusCode: 401) == .unauthorized)
        precondition(WebSignInEvidence.navigation(URL(string: "https://chatgpt.com/")!, statusCode: 503) == nil)
        precondition(WebSignInEvidence.navigation(URL(string: "https://auth.openai.com/oauth/authorize")!) == nil)
        precondition(WebSignInEvidence.navigation(URL(string: "https://auth.openai.com/log-in/password")!) == .guest)
        precondition(WebSignInEvidence.navigation(URL(string: "https://auth.openai.com/log-in/password")!, statusCode: 401) == .failure)
        precondition(WebSignInEvidence.navigation(URL(string: "https://auth.openai.com.evil.invalid/log-in")!) == nil)
        precondition(WebSignInEvidence.navigation(URL(string: "https://chatgpt.com/auth/session-expired")!) == .expired)
        precondition(WebSignInEvidence.navigation(URL(string: "https://chatgpt.com/auth/error")!) == .failure)
        checkPageSignals()
        await checkBackgroundProbe()
        await checkSidebarProfile()
        await checkBilling()
        print("Web sign-in checks passed: guests, expiration, explicit logout, recovery and trusted page controls.")
    }

    @MainActor private static func checkBilling() async {
        func period(_ text: String) -> BillingPeriod? {
            ChatGPTBilling.parse(title: "ChatGPT Pro 200", sentence: text)
        }
        let day = Calendar(identifier: .gregorian).date(from: DateComponents(year: 2027, month: 1, day: 14))!
        let expiration = BillingPeriod(plan: "pro", day: SubscriptionDateRecord(date: day, kind: .expiration, source: .billing))
        let renewal = BillingPeriod(plan: "pro", day: SubscriptionDateRecord(date: day, kind: .renewal, source: .billing))
        precondition(period("你的套餐已取消，将不再续订。你可以继续使用 ChatGPT Pro 200，直至 2027年1月14日") == expiration)
        precondition(period("You can keep using ChatGPT Pro until January 14, 2027.") == expiration)
        precondition(period("你的套餐将于2027年1月14日自动续订") == renewal)
        precondition(period("Your plan auto-renews on Jan 14, 2027") == renewal)
        precondition(period("Your subscription renews on 14 Jan 2027") == renewal)
        precondition(period("Invoice paid on January 14, 2027") == nil)
        precondition(period("Will not renew on 2027-01-14") == nil)
        precondition(period("Your plan ends on 2027-02-29") == nil)
        precondition(period("Renews on 2027-01-14 or 2027-02-14") == nil)
        precondition(period("2027-01-14 已支付") == nil)
        precondition(ChatGPTBilling.parse(title: "Business", sentence: "Expires on 2027-01-14") == nil)

        let profile = UUID()
        var done = false
        var observed: BillingPeriod?
        let probe = BackgroundWebCheck(profile: profile, initial: .unknown, timeout: .seconds(7), loadPage: { web in
            web.loadHTMLString("""
                <nav><button onclick="history.pushState({}, '', '/settings/billing');document.querySelector('main').innerHTML=document.getElementById('bill').innerHTML">账单</button></nav>
                <main><input type="email" readonly value="owner@example.invalid"></main>
                <template id="bill"><main>
                <h2>ChatGPT Pro 200</h2>
                <article>Your plan ends on 2026-01-14</article>
                <table><tr><td>续订 2025年1月14日</td></tr></table>
                <p>你可以继续使用 ChatGPT Pro 200，直至 <span>2027年1月14日</span></p>
                </main></template>
                """, baseURL: ChatGPTBilling.accountURL)
        }) { _ in done = true }
        probe.onBilling = { email, value in
            precondition(email == "owner@example.invalid")
            observed = value
        }
        probe.start()
        while !done { try? await Task.sleep(for: .milliseconds(40)) }
        precondition(observed == expiration, "Read the signed-in plan and ignore invoice rows and chat content")
        done = false
        var status: WebSignInStatus?
        let expired = BackgroundWebCheck(profile: profile, initial: .signedIn, timeout: .seconds(7), loadPage: { web in
            web.loadHTMLString("""
                <meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'unsafe-inline'">
                <script>history.replaceState({}, '', '/auth/login')</script>
                """, baseURL: ChatGPTBilling.accountURL)
        }) { status = $0; done = true }
        expired.onBilling = { _, _ in preconditionFailure("A login redirect must not yield a date") }
        expired.start()
        while !done { try? await Task.sleep(for: .milliseconds(40)) }
        precondition(status == .expired && expired.billingIssue == .login,
                     "A stable settings redirect can require web login even without a visible login form")

        done = false
        let noDate = BackgroundWebCheck(profile: profile, initial: .signedIn, timeout: .seconds(7), loadPage: { web in
            web.loadHTMLString("<main><input type='email' readonly value='owner@example.invalid'></main>",
                               baseURL: ChatGPTBilling.accountURL)
        }) { status = $0; done = true }
        noDate.onBilling = { _, _ in preconditionFailure("An absent billing tab must not yield a date") }
        noDate.start()
        while !done { try? await Task.sleep(for: .milliseconds(40)) }
        precondition(status?.requiresLogin != true && noDate.billingIssue == .unconfirmed,
                     "An unrecognized billing page is not evidence of an expired login")
        await withCheckedContinuation { done in
            WKWebsiteDataStore.remove(forIdentifier: profile) { _ in done.resume() }
        }
    }

    @MainActor private static func checkBackgroundProbe() async {
        _ = NSApplication.shared
        let profile = UUID()
        let homepage = URL(string: "https://chatgpt.com/")!
        func check(_ html: String, initial: WebSignInStatus, expected: WebSignInStatus?, timeout: Duration) async {
            var completed = false
            var status: WebSignInStatus?
            let probe = BackgroundWebCheck(profile: profile, initial: initial, timeout: timeout, loadPage: { web in
                web.loadHTMLString("<meta http-equiv='Content-Security-Policy' content=\"default-src 'none'\">" + html, baseURL: homepage)
            }) { result in completed = true; status = result }
            probe.start()
            let deadline = ContinuousClock.now + timeout + .seconds(2)
            while !completed, ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(30)) }
            probe.cancel()
            precondition(completed && status == expected, "Background check expected \(String(describing: expected)), got \(String(describing: status))")
        }
        await check("<nav><button data-testid='accounts-profile-button'>A</button></nav>",
                    initial: .signedIn, expected: .signedIn, timeout: .seconds(6))
        await check("<header><button data-testid='login-button'>登录</button></header>",
                    initial: .signedIn, expected: .expired, timeout: .seconds(7))
        await check("<p>Offline fixture</p>", initial: .failed, expected: nil, timeout: .milliseconds(400))
        var calls = 0
        let cancelled = BackgroundWebCheck(profile: profile, initial: .unknown, timeout: .milliseconds(50),
                                          loadPage: { _ in }) { _ in calls += 1 }
        cancelled.start()
        cancelled.cancel()
        try? await Task.sleep(for: .milliseconds(100))
        precondition(calls == 0)
        await withCheckedContinuation { done in
            WKWebsiteDataStore.remove(forIdentifier: profile) { _ in done.resume() }
        }
    }

    @MainActor private static func checkSidebarProfile() async {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 700, height: 480), configuration: config)
        let home = URL(string: "https://chatgpt.com/")!
        let markup = """
        <meta http-equiv='Content-Security-Policy' content="default-src 'none'; style-src 'unsafe-inline'">
        <nav><div style="position:relative">
          <button style="position:absolute;inset:0" aria-label="打开个人资料菜单" aria-haspopup="menu"
                  aria-controls="profile-menu" aria-expanded="false"></button>
          <div><span class="rounded-full" style="display:inline-grid;place-items:center;width:24px;height:24px;background:#399ada">IC</span>
          <div>Sample Account</div><div>Pro</div></div>
        </div></nav>
        <div id="profile-menu" role="menu" hidden>
          <span>sample@example.invalid</span><button role="menuitem">other@example.invalid</button>
        </div>
        <main><article data-message-id="1"><button data-testid="profile-button">Fake</button></article></main>
        """
        web.loadHTMLString(markup, baseURL: home)
        let deadline = ContinuousClock.now + .seconds(5)
        while ContinuousClock.now < deadline {
            if (try? await web.evaluateJavaScript("document.querySelector('nav') !== null && document.readyState === 'complete'") as? Bool) == true { break }
            try? await Task.sleep(for: .milliseconds(40))
        }
        func status() async -> String? {
            try? await web.callAsyncJavaScript(WebSignInObserver.pageSignal, arguments: ["host": "chatgpt.com", "path": "/"],
                                               in: nil, contentWorld: .defaultClient) as? String
        }
        func avatar() async -> [String: String]? {
            try? await web.evaluateJavaScript(ChatGPTProfileControl.presentationScript, in: nil,
                                              contentWorld: .defaultClient) as? [String: String]
        }
        let active = await status()
        let badge = await avatar()
        precondition(active == "authenticated" && badge == ["initials": "IC", "color": "#399ada"])
        _ = try? await web.evaluateJavaScript("document.querySelector('nav button').setAttribute('aria-expanded','true'); document.querySelector('[role=menu]').hidden=false")
        let opened = await avatar()
        precondition(opened?["email"] == "sample@example.invalid")
        _ = try? await web.evaluateJavaScript("document.querySelector('nav button').setAttribute('aria-label','资料空间选项')")
        let unrelated = await status()
        precondition(unrelated == "")
        _ = try? await web.evaluateJavaScript("document.querySelector('nav button').setAttribute('data-testid','sidebar-item-profile')")
        let modern = await status()
        precondition(modern == "authenticated")
        _ = try? await web.evaluateJavaScript("document.querySelector('nav').innerHTML = '<button data-testid=profile-button><span>IC</span>sample@example.invalid</button>'")
        let adjacentEmail = await WebProfilePortrait.read(from: web)
        precondition(adjacentEmail?.email == "sample@example.invalid")
        _ = try? await web.evaluateJavaScript("document.querySelector('nav').remove()")
        let conversation = await status()
        precondition(conversation == "")
    }

    @MainActor private static func checkPageSignals() {
        let js = JSContext()!
        let fixture = """
        const location = {origin: "https://chatgpt.com", hostname: "chatgpt.com", pathname: "/"};
        let control = "", message = "", inConversation = false;
        const node = { get innerText() { return message; }, getClientRects: () => [{}],
            closest: s => inConversation && s.includes("article") ? {} : null };
        const document = {readyState: "complete", querySelectorAll: s => control && s.includes(control) ? [node] : []};
        const getComputedStyle = n => ({visibility: "visible"});
        function sample(host, path) { \(WebSignInObserver.pageSignal) }
        function current() { return sample(location.hostname, location.pathname); }
        """
        _ = js.evaluateScript(fixture)
        func check(_ setup: String, _ result: String) {
            let value = js.evaluateScript(setup + "; current()")
            precondition(js.exception == nil && value?.toString() == result)
        }
        check("control='accounts-profile-button'", "authenticated")
        check("control='login-button'", "guest")
        check("inConversation=true", "")
        check("inConversation=false; control='role=\"alert\"'; message='Session has expired'", "expired")
        check("message='Invalid password'", "")
        check("location.pathname='/auth/login'", "failure")
        check("location.origin='https://example.invalid'; location.hostname='example.invalid'", "null")
    }
}
