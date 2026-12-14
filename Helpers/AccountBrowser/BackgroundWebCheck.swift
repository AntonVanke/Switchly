import WebKit

@MainActor
final class BackgroundWebCheck: NSObject, WKNavigationDelegate {
    private let profile: UUID
    private let initial: WebSignInStatus
    private var result: ((WebSignInStatus?) -> Void)?
    private let timeout: Duration
    private let loadPage: (WKWebView) -> Void
    private var webView: WKWebView?
    private var observer: WebSignInObserver?
    private var deadline: Task<Void, Never>?
    private var portraitRead: Task<Void, Never>?
    var onPortrait: ((WebProfilePortrait) -> Void)?
    var onBilling: ((String, BillingPeriod) -> Void)?
    private(set) var billingIssue: BillingStatus = .unconfirmed
    var onAccountEmail: ((String) -> Void)?
    var onIssue: ((_ reason: String, _ transient: Bool) -> Void)?

    init(profile: UUID, initial: WebSignInStatus, timeout: Duration = .seconds(12),
         loadPage: @escaping (WKWebView) -> Void = { $0.load(URLRequest(url: URL(string: "https://chatgpt.com/")!)) },
         onResult: @escaping @MainActor (WebSignInStatus?) -> Void) {
        self.profile = profile
        self.initial = initial
        self.timeout = timeout
        self.loadPage = loadPage
        result = onResult
    }

    func start() {
        guard result != nil, webView == nil else { return }
        let config = WKWebViewConfiguration()
        config.websiteDataStore = WKWebsiteDataStore(forIdentifier: profile)
        let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 850, height: 600), configuration: config)
        web.navigationDelegate = self
        webView = web
        let observation = WebSignInObserver(webView: web, initial: initial) { _ in }
        observation.checkingBilling = onBilling != nil
        observation.onConfirmed = { [weak self] status in self?.confirmed(status) }
        observer = observation
        observation.activate()
        deadline = Task { [weak self, timeout] in
            do { try await Task.sleep(for: timeout) } catch { return }
            guard let self else { return }
            let reason = webView?.isLoading == true ? "网页加载超时" : "未识别网页登录状态"
            finish(nil, issue: reason, transient: true, billing: webView?.isLoading == true ? .offline : .unconfirmed)
        }
        loadPage(web)
    }

    func cancel() {
        result = nil
        portraitRead?.cancel()
        portraitRead = nil
        deadline?.cancel()
        deadline = nil
        observer?.suspend()
        observer = nil
        webView?.navigationDelegate = nil
        webView?.stopLoading()
        webView = nil
    }

    private func confirmed(_ status: WebSignInStatus) {
        if status == .signedIn, let webView, let onBilling {
            guard portraitRead == nil else { return }
            portraitRead = Task { [weak self] in
                let result = await ChatGPTBilling.read(from: webView)
                guard !Task.isCancelled, let self, self.result != nil else { return }
                guard let result else { portraitRead = nil; return }
                onBilling(result.0, result.1)
                finish(status)
            }
            return
        }
        if status == .signedIn, let webView, let onAccountEmail {
            guard portraitRead == nil else { return }
            deadline?.cancel()
            deadline = Task { [weak self, timeout] in
                do { try await Task.sleep(for: min(timeout, .seconds(9))) } catch { return }
                self?.finish(.signedIn, issue: "网页未显示账号邮箱")
            }
            portraitRead = Task { [weak self] in
                let email = await Self.accountEmail(in: webView)
                guard !Task.isCancelled, let self, result != nil else { return }
                if let email { onAccountEmail(email) }
                finish(status, issue: email == nil ? "网页未显示账号邮箱" : nil)
            }
            return
        }
        guard status == .signedIn, let webView, let onPortrait else { finish(status); return }
        guard portraitRead == nil else { return }
        // Once the page confirms login, a missing or slow avatar must not leave an old login warning in place.
        deadline?.cancel()
        deadline = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(1)) } catch { return }
            self?.finish(status)
        }
        portraitRead = Task { [weak self] in
            let portrait = await WebProfilePortrait.read(from: webView)
            guard !Task.isCancelled, let self, result != nil else { return }
            finish(status)
            if let portrait { onPortrait(portrait) }
        }
    }

    // This web view belongs to the probe. Never open or close a menu in the user's window.
    private static func accountEmail(in web: WKWebView) async -> String? {
        let openMenu = #"""
        if (location.origin !== 'https://chatgpt.com' || location.pathname !== '/' || location.href !== page) return false;
        \#(ChatGPTProfileControl.lookup)
        const b = accountControl()?.button;
        if (!b || !(b.matches('button,[role="button"]')) || b.disabled || b.closest('a')) return false;
        if (b.getAttribute('aria-expanded') === 'true') return true;
        if (pointer) {
            b.dispatchEvent(new PointerEvent('pointerdown', {pointerType:'mouse', button:0, bubbles:true}));
            b.dispatchEvent(new PointerEvent('pointerup', {pointerType:'mouse', button:0, bubbles:true}));
        } else b.click();
        return true;
        """#
        let settings = #"""
        \#(ChatGPTProfileControl.settingsIdentity)
        return accountSettingsEmail();
        """#
        var menuAttempts = 0
        while !Task.isCancelled {
            guard let page = web.url, WebSignInEvidence.accepts(page), page.host == "chatgpt.com" else { return nil }
            if !web.isLoading {
                let address = try? await web.callAsyncJavaScript(settings, arguments: [:], in: nil, contentWorld: .defaultClient)
                if web.url == page, let email = address as? String, email.utf8.count <= 320 { return email }
                if let email = await WebProfilePortrait.read(from: web)?.email { return email }
                if page.path.isEmpty || page.path == "/", menuAttempts < 2 {
                    _ = try? await web.callAsyncJavaScript(openMenu, arguments: ["page": page.absoluteString, "pointer": menuAttempts == 1],
                        in: nil, contentWorld: .defaultClient)
                    menuAttempts += 1
                }
            }
            do { try await Task.sleep(for: .milliseconds(400)) } catch { return nil }
        }
        return nil
    }

    private func finish(_ status: WebSignInStatus?, issue: String? = nil, transient: Bool = false,
                        billing: BillingStatus = .unconfirmed) {
        let callback = result
        billingIssue = status?.requiresLogin == true ? .login : billing
        if let issue { onIssue?(issue, transient) }
        cancel()
        callback?(status)
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
        if navigationAction.targetFrame?.isMainFrame == true,
           let url = navigationAction.request.url, url.absoluteString != "about:blank", !WebSignInEvidence.accepts(url) {
            decisionHandler(.cancel)
            finish(nil, issue: "网页跳转到其他站点")
        } else {
            decisionHandler(navigationAction.shouldPerformDownload ? .cancel : .allow)
        }
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse,
                 decisionHandler: @escaping @MainActor (WKNavigationResponsePolicy) -> Void) {
        if onAccountEmail != nil || onBilling != nil, navigationResponse.isForMainFrame,
           let response = navigationResponse.response as? HTTPURLResponse, response.statusCode >= 400 {
            decisionHandler(.cancel)
            if response.statusCode == 401, let url = response.url, WebSignInEvidence.accepts(url),
               url.host == "chatgpt.com", url.path == "/settings/account" || url.path == "/settings/billing" ||
               WebSignInEvidence.navigation(url, statusCode: 401) == .unauthorized {
                finish(initial == .signedIn ? .expired : .signedOut)
            } else {
                let code = response.statusCode
                let billing: BillingStatus = [403, 429].contains(code) ? .restricted : (code >= 500 || code == 408 ? .offline : .unconfirmed)
                finish(nil, issue: code == 403 ? "网页访问受限（403）" : "网页请求失败（\(code)）", billing: billing)
            }
            return
        }
        decisionHandler(.allow)
        observer?.navigationResponse(navigationResponse)
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) { observer?.navigationChanged() }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { observer?.navigationChanged() }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        navigationFailed(error, issue: "网页连接失败")
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        navigationFailed(error, issue: "网页连接中断")
    }

    private func navigationFailed(_ error: Error, issue: String) {
        let error = error as NSError
        if error.domain == NSURLErrorDomain && error.code == NSURLErrorCancelled { return }
        let transient = error.domain == NSURLErrorDomain &&
            [NSURLErrorTimedOut, NSURLErrorNetworkConnectionLost, NSURLErrorCannotFindHost,
             NSURLErrorCannotConnectToHost, NSURLErrorDNSLookupFailed, NSURLErrorNotConnectedToInternet].contains(error.code)
        finish(nil, issue: issue, transient: transient, billing: transient ? .offline : .unconfirmed)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { finish(nil, issue: "网页进程已停止") }
}
