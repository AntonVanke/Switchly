import WebKit

enum WebSignInSignal: String {
    case authenticated, guest, unauthorized, expired, failure, logout
}

struct WebSignInEvidence {
    private(set) var status: WebSignInStatus
    private var guestSince: Date?
    private var observedLogout = false

    init(_ status: WebSignInStatus) { self.status = status }

    mutating func resetGuestSample() { guestSince = nil }

    @discardableResult
    mutating func observe(_ signal: WebSignInSignal?, at now: Date) -> Bool {
        if signal != .guest { resetGuestSample() }
        switch signal {
        case .authenticated:
            status = .signedIn
            observedLogout = false
        case .expired:
            status = .expired
        case .failure:
            status = .failed
        case .logout:
            observedLogout = true
            return false
        case .guest, .unauthorized:
            // The initial HTML can show the guest navbar before ChatGPT restores the session.
            if signal == .guest {
                guard let since = guestSince else { guestSince = now; return false }
                guard now.timeIntervalSince(since) >= 1.5 else { return false }
            }
            if observedLogout {
                status = .signedOut
                observedLogout = false
            }
            else if status == .signedIn { status = .expired }
            else if status == .unknown { status = .signedOut }
        case nil:
            return false
        }
        return true
    }

    static func accepts(_ url: URL) -> Bool {
        let path = url.path.lowercased()
        return path != "/api" && !path.hasPrefix("/api/") &&
            url.scheme == "https" && (url.port == nil || url.port == 443) && url.user == nil && url.password == nil &&
            ["chatgpt.com", "auth.openai.com", "auth0.openai.com", "auth.chatgpt.com"].contains(url.host?.lowercased())
    }

    static func navigation(_ url: URL, statusCode: Int? = nil) -> WebSignInSignal? {
        guard accepts(url) else { return nil }
        let path = url.path.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let isWebsite = url.host?.lowercased() == "chatgpt.com"
        let login = ["auth/login", "auth/signin", "login", "log-in", "sign-in", "log-in-or-create-account"].contains(path) ||
            (!isWebsite && (path.hasPrefix("log-in/") || path.hasPrefix("login/")))
        if ["auth/session-expired", "session-expired", "session/expired"].contains(path) { return .expired }
        if ["auth/error", "oauth/error", "error"].contains(path) && (!isWebsite || path == "auth/error") { return .failure }
        if ["auth/logout", "auth/signout", "logout", "log-out"].contains(path) { return .logout }
        if let statusCode {
            if statusCode == 401 {
                if !isWebsite && login { return .failure }
                if isWebsite && (path.isEmpty || path.hasPrefix("c/") || login) { return .unauthorized }
            }
            return nil
        }
        return login ? .guest : nil
    }
}

@MainActor
final class WebSignInObserver {
    private weak var webView: WKWebView?
    private let onChange: (WebSignInStatus) -> Void
    var onConfirmed: ((WebSignInStatus) -> Void)?
    var checkingBilling = false
    private var evidence: WebSignInEvidence
    private var active = false
    private var polling: Task<Void, Never>?
    private var pageRevision = 0
    private var unavailablePage: URL?

    init(webView: WKWebView, initial: WebSignInStatus, onChange: @escaping (WebSignInStatus) -> Void) {
        self.webView = webView
        self.onChange = onChange
        evidence = WebSignInEvidence(initial)
    }

    func beginDocument(with status: WebSignInStatus) {
        if status != .unknown, status != evidence.status { evidence = WebSignInEvidence(status) }
    }

    func activate() {
        guard !active else { return }
        active = true
        navigationChanged()
    }

    func suspend() {
        active = false
        pageRevision += 1
        polling?.cancel()
        polling = nil
        evidence.resetGuestSample()
    }

    func navigationChanged() {
        guard active else { return }
        polling?.cancel()
        pageRevision += 1
        let revision = pageRevision
        evidence.resetGuestSample()
        guard let url = webView?.url, WebSignInEvidence.accepts(url) else { return }
        polling = Task { [weak self] in
            while !Task.isCancelled {
                guard self?.webView != nil else { return }
                await self?.sample(revision: revision)
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
            }
        }
    }

    func navigationResponse(_ response: WKNavigationResponse) {
        guard response.isForMainFrame, let http = response.response as? HTTPURLResponse, let url = http.url else { return }
        unavailablePage = http.statusCode >= 500 || [403, 407, 429].contains(http.statusCode) ? url : nil
        guard active, unavailablePage == nil, let signal = WebSignInEvidence.navigation(url, statusCode: http.statusCode) else { return }
        apply(signal)
    }

    private func apply(_ signal: WebSignInSignal?) {
        let previous = evidence.status
        guard evidence.observe(signal, at: .now) else { return }
        if evidence.status != previous {
            onChange(evidence.status)
        }
        onConfirmed?(evidence.status)
    }

    private func sample(revision: Int) async {
        guard let webView, let url = webView.url, !webView.isLoading, url != unavailablePage, WebSignInEvidence.accepts(url) else { return }
        let signal = WebSignInEvidence.navigation(url)
        let path = url.path(percentEncoded: true)
        let raw = try? await webView.callAsyncJavaScript(Self.pageSignal,
            arguments: ["host": url.host ?? "", "path": path.isEmpty ? "/" : path],
            in: nil, contentWorld: .defaultClient)
        guard active, pageRevision == revision, !Task.isCancelled, webView.url == url, let value = raw as? String else { return }
        // An expired settings session can land on a login route without a form.
        // The guest signal still needs two stable samples.
        let routeEvidence = signal == .guest && value != "loginForm" && !checkingBilling ? nil : signal
        apply(WebSignInSignal(rawValue: value) ?? routeEvidence)
    }

    static let pageSignal = #"""
    return (() => {
        \#(ChatGPTProfileControl.lookup)
        \#(ChatGPTProfileControl.settingsIdentity)
        const site = location.origin === "https://chatgpt.com";
        const auth = ["https://auth.openai.com", "https://auth0.openai.com", "https://auth.chatgpt.com"].includes(location.origin);
        if ((!site && !auth) || location.hostname !== host || location.pathname !== path || document.readyState !== "complete") return null;
        const chat = 'article,[data-message-id],[data-message-author-role],[data-testid^="conversation-turn"]';
        const visible = node => !node.closest(chat) && node.getClientRects().length > 0 && getComputedStyle(node).visibility !== "hidden";
        const nodes = selectors => Array.from(document.querySelectorAll(selectors)).filter(visible);
        const authPage = auth || (site && location.pathname.startsWith("/auth/"));
        const alerts = nodes('[role="alert"],[data-testid="auth-error"],[data-testid="error-message"]');
        for (const alert of alerts) {
            const text = (alert.innerText || "").slice(0, 480);
            if (/(?:session (?:has |is )?expired|session has timed out|(?:会话|登录)(?:已(?:经)?)?过期|(?:工作階段|登入)(?:已(?:經)?)?過期)/i.test(text)) return "expired";
            if (authPage && /(?:login failed|sign[ -]?in failed|authentication (?:failed|error)|invalid (?:email|password|credentials)|incorrect (?:email|password)|wrong email or password|unable to (?:log|sign) in|登录失败|登录出错|邮箱或密码不正确|密码错误|登入失敗|登入錯誤)/i.test(text)) return "failure";
        }
        if (site && !authPage) {
            const profile = accountControl();
            const login = nodes('[data-testid="login-button"],[data-testid="log-in-button"],header a[href="/auth/login"],nav a[href="/auth/login"]').length > 0;
            if (!login && (profile || accountSettingsEmail())) return "authenticated";
            if (login && !profile) return "guest";
        }
        if (authPage && nodes('form').length > 0) return "loginForm";
        return "";
    })()
    """#
}
