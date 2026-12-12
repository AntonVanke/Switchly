import WebKit

@MainActor
enum WebSessionNavigationChecks {
    private final class Recorder: NSObject, WKNavigationDelegate {
        var requests = [URLRequest]()

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
            requests.append(action.request)
            decisionHandler(.cancel)
        }
    }

    static func run() async throws {
        let first = BrowserSession(profile: UUID(), embedded: true)
        let second = BrowserSession(profile: UUID(), embedded: true)
        func makePage(_ session: BrowserSession) -> BrowserPage {
            let config = WKWebViewConfiguration()
            config.websiteDataStore = .nonPersistent()
            return BrowserPage(session: session, configuration: config)
        }
        let firstPage = makePage(first)
        let secondPage = makePage(second)
        let firstRecorder = Recorder()
        let secondRecorder = Recorder()
        firstPage.web.navigationDelegate = firstRecorder
        secondPage.web.navigationDelegate = secondRecorder

        secondPage.openAccountSession()
        let deadline = ContinuousClock.now + .seconds(5)
        while secondRecorder.requests.isEmpty, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        let request = secondRecorder.requests.first
        let destination = URL(string: "https://chatgpt.com/api/auth/session")!
        try WebOTPFieldChecks.require(firstRecorder.requests.isEmpty && secondRecorder.requests.count == 1 &&
            request?.url == destination && request?.httpMethod == "GET" &&
            request?.cachePolicy == .reloadIgnoringLocalCacheData, "Session navigation used an incorrect page or profile")
        try WebOTPFieldChecks.require(!WebSignInEvidence.accepts(destination) && !WebOTPField.allows(destination) &&
            !AccountQRCode.allows(destination), "An account observer would run on the raw session page")
        try WebOTPFieldChecks.require(!BrowserCommand(url: destination, title: "").isStartPage,
            "A command can open the session page without pressing its toolbar button")
    }
}
