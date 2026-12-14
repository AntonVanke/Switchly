import AppKit
import WebKit

struct BrowserCommand: Decodable {
    let url: URL
    let title: String

    var isStartPage: Bool {
        guard url.scheme == "https", url.user == nil, url.password == nil,
              url.port == nil || url.port == 443 else { return false }
        let host = url.host?.lowercased()
        if host == "chatgpt.com", ["", "/"].contains(url.path) { return url.query == nil && url.fragment == nil }
        return ["auth.openai.com", "auth0.openai.com", "auth.chatgpt.com", "chatgpt.com"].contains(host) &&
            ["/oauth/authorize", "/oauth2/authorize", "/authorize", "/auth/login", "/log-in", "/login"].contains(url.path)
    }

    var callback: URL? {
        guard let address = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
                .first(where: { $0.name == "redirect_uri" })?.value, let target = URL(string: address),
              target.scheme == "http", let port = target.port, (1...65535).contains(port),
              target.user == nil, target.password == nil, target.path == "/auth/callback",
              ["localhost", "127.0.0.1", "::1", "[::1]"].contains(target.host?.lowercased()) else { return nil }
        return target
    }
}

@MainActor
func installBrowserMenu(viewMenu: NSMenu? = nil) {
    let menu = NSMenu()
    let appMenu = NSMenu()
    appMenu.addItem(withTitle: "退出 Switchly 窗口", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
    let windowMenu = NSMenu(title: "窗口")
    windowMenu.addItem(withTitle: "关闭窗口", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
    let editMenu = NSMenu(title: "编辑")
    for (title, selector, key) in [("剪切", "cut:", "x"), ("复制", "copy:", "c"),
                                   ("粘贴", "paste:", "v"), ("全选", "selectAll:", "a")] {
        editMenu.addItem(withTitle: title, action: NSSelectorFromString(selector), keyEquivalent: key)
    }
    let navigation = BrowserNavigationMenu(title: "网页")
    navigation.installCommands()
    for submenu in [appMenu, editMenu, viewMenu, navigation, windowMenu].compactMap({ $0 }) {
        let item = NSMenuItem()
        item.submenu = submenu
        menu.addItem(item)
    }
    NSApp.mainMenu = menu
}

@MainActor
private final class BrowserNavigationMenu: NSMenu, NSMenuItemValidation {
    static let pages = NSHashTable<BrowserPage>.weakObjects()

    private var currentPage: BrowserPage? {
        guard let window = NSApp.keyWindow else { return nil }
        return Self.pages.allObjects.first { $0.content.window === window }
    }

    func installCommands() {
        let home = addItem(withTitle: "返回 ChatGPT 首页", action: #selector(goHome), keyEquivalent: "h")
        home.keyEquivalentModifierMask = [.command, .shift]
        home.target = self
        addItem(withTitle: "重新载入", action: #selector(reloadPage), keyEquivalent: "r").target = self
        addItem(withTitle: "停止载入", action: #selector(stopLoading), keyEquivalent: ".").target = self
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        guard let page = currentPage else { return false }
        return menuItem.action != #selector(stopLoading) || page.isLoading
    }

    @objc private func goHome() { currentPage?.goHome() }
    @objc private func reloadPage() { currentPage?.reloadPage() }
    @objc private func stopLoading() { currentPage?.stopLoading() }
}

@MainActor
final class BrowserSession: NSObject, NSApplicationDelegate {
    let profile: UUID
    let removeProfile: Bool
    private var children: [ObjectIdentifier: BrowserPage] = [:]
    private(set) var callback: URL?
    let embedded: Bool
    var lastStatus: WebSignInStatus
    var hadLogin: Bool
    let emit: @MainActor (WorkspaceReply) -> Void
    var showAuthorizationPopup: ((BrowserPage, BrowserPage) -> Void)?
    var closeAuthorizationPage: ((BrowserPage) -> Void)?
    lazy var main: BrowserPage = {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = WKWebsiteDataStore(forIdentifier: profile)
        return BrowserPage(session: self, configuration: config, navigationInWindowToolbar: embedded)
    }()

    init(profile: UUID, removeProfile: Bool = false, embedded: Bool = false,
         status: WebSignInStatus = .unknown, hadLogin: Bool = false,
         emit: @escaping @MainActor (WorkspaceReply) -> Void = BrowserSession.write) {
        self.profile = profile
        self.removeProfile = removeProfile
        self.embedded = embedded
        self.lastStatus = status
        self.hadLogin = hadLogin || status == .signedIn || status == .expired
        self.emit = emit
    }

    static func write(_ reply: WorkspaceReply) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        guard var data = try? encoder.encode(reply) else { return }
        data.append(10)
        try? FileHandle.standardOutput.write(contentsOf: data)
    }

    func observed(_ status: WebSignInStatus) {
        guard embedded, status != .unknown else { return }
        let next = status
        if next == .signedIn { hadLogin = true }
        if lastStatus != next {
            lastStatus = next
            emit(WorkspaceReply(kind: "status", profile: profile, status: next))
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if removeProfile {
            _ = WKWebsiteDataStore.nonPersistent()
            WKWebsiteDataStore.remove(forIdentifier: profile) { error in exit(error == nil ? 0 : 1) }
            return
        }
        installBrowserMenu()
        main.present(title: "ChatGPT")
        Task.detached { [weak self] in
            while let line = readLine() {
                guard let command = try? JSONDecoder().decode(BrowserCommand.self, from: Data(line.utf8)),
                      command.isStartPage else { continue }
                await self?.open(command)
            }
            await MainActor.run { NSApp.terminate(nil) }
        }
    }

    func open(_ command: BrowserCommand) {
        callback = command.callback
        if !embedded { main.present(title: command.title) }
        if command.url.host == "chatgpt.com", ["", "/"].contains(command.url.path), main.atChatGPT, !main.web.isHidden { return }
        for child in Array(children.values) { child.window?.close() }
        main.web.load(URLRequest(url: command.url))
    }

    func popup(_ configuration: WKWebViewConfiguration, from opener: BrowserPage) -> WKWebView {
        let child = BrowserPage(session: self, configuration: configuration, navigationInWindowToolbar: showAuthorizationPopup != nil)
        children[ObjectIdentifier(child)] = child
        if let showAuthorizationPopup { showAuthorizationPopup(child, opener) }
        else { child.present(title: main.content.window?.title ?? "ChatGPT") }
        return child.web
    }

    func closed(_ browser: BrowserPage) {
        if let closeAuthorizationPage {
            children.removeValue(forKey: ObjectIdentifier(browser))
            closeAuthorizationPage(browser)
        } else if main === browser {
            if !embedded { NSApp.terminate(nil) }
        } else { children[ObjectIdentifier(browser)] = nil }
    }

    func closePopups() {
        for child in Array(children.values) { child.window?.close() }
    }

    func popup(in window: NSWindow) -> BrowserPage? {
        children.values.first { $0.web.window === window }
    }

    func releaseAuthorizationPages(keepingMain: Bool = false) {
        showAuthorizationPopup = nil
        closeAuthorizationPage = nil
        for page in children.values { page.detachAuthorizationPage() }
        children.removeAll()
        main.setActive(false)
        if !keepingMain { main.detachAuthorizationPage() }
        callback = nil
    }

    func permits(_ url: URL) -> Bool {
        if url.absoluteString == "about:blank" { return true }
        guard let host = url.host?.lowercased(), url.user == nil, url.password == nil else { return false }
        if url.scheme == "https" { return true }
        guard let callback else { return false }
        return url.scheme == "http" && host == callback.host?.lowercased() && url.port == callback.port &&
            [callback.path, "/success"].contains(url.path)
    }
}

@MainActor
final class BrowserPage: NSObject, NSWindowDelegate, WKUIDelegate, WKNavigationDelegate {
    unowned let session: BrowserSession
    let web: WKWebView
    let content = NSView()
    let navigationControls = NSStackView()
    private(set) var navigationRevision: UInt = 0
    private(set) var window: NSWindow?
    private var active = false
    private lazy var signIn = WebSignInObserver(webView: web, initial: session.lastStatus == .unknown && session.hadLogin ? .signedIn : session.lastStatus) { [weak self] status in
        self?.session.observed(status)
    }
    private let domain = NSTextField(labelWithString: "")
    private let errorLabel = NSTextField(wrappingLabelWithString: "")
    private let recovery = NSStackView()
    private let progress = NSProgressIndicator()
    private let back = NSButton()
    private let forward = NSButton()
    private let reload = NSButton()
    private var showsStop = false
    private var stopped = false
    var isLoading: Bool { !stopped && web.isLoading }
    private var avatarPolling: Task<Void, Never>?
    private var previousAvatar: WebProfilePortrait?
    private var observations: [NSKeyValueObservation] = []

    init(session: BrowserSession, configuration: WKWebViewConfiguration, navigationInWindowToolbar: Bool = false) {
        self.session = session
        web = WKWebView(frame: .zero, configuration: configuration)
        super.init()
        web.navigationDelegate = self
        web.uiDelegate = self
        web.allowsBackForwardNavigationGestures = true

        BrowserNavigationMenu.pages.add(self)
        let home = NSButton()
        for (button, icon, label, selector) in [
            (back, "chevron.left", "后退", #selector(goBack)),
            (forward, "chevron.right", "前进", #selector(goForward)),
            (home, "house", "返回 ChatGPT 首页", #selector(goHome)),
            (reload, "arrow.clockwise", "重新载入", #selector(refreshOrStop))
        ] {
            button.image = NSImage(systemSymbolName: icon, accessibilityDescription: label)
            button.toolTip = label
            button.setAccessibilityLabel(label)
            button.isBordered = false
            button.widthAnchor.constraint(equalToConstant: 24).isActive = true
            button.target = self
            button.action = selector
        }
        back.isEnabled = false
        forward.isEnabled = false
        domain.lineBreakMode = .byTruncatingMiddle
        domain.font = .systemFont(ofSize: NSFont.smallSystemFontSize, weight: .medium)
        domain.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        domain.alignment = .center
        domain.widthAnchor.constraint(lessThanOrEqualToConstant: 174).isActive = true
        let toolbar = navigationControls
        for view in [back, forward, home, domain, reload] as [NSView] { toolbar.addArrangedSubview(view) }
        toolbar.orientation = .horizontal
        toolbar.spacing = 4
        errorLabel.textColor = .secondaryLabelColor
        errorLabel.alignment = .center
        recovery.addArrangedSubview(errorLabel)
        recovery.addArrangedSubview(NSButton(title: "返回 ChatGPT 首页", target: self, action: #selector(goHome)))
        recovery.orientation = .vertical
        recovery.spacing = 12
        recovery.isHidden = true
        progress.isIndeterminate = false
        progress.maxValue = 1
        progress.controlSize = .small
        progress.isHidden = true
        for v in [web, recovery, progress] as [NSView] {
            content.addSubview(v)
            v.translatesAutoresizingMaskIntoConstraints = false
        }
        NSLayoutConstraint.activate([
            web.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            web.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            web.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            recovery.centerXAnchor.constraint(equalTo: web.centerXAnchor),
            recovery.centerYAnchor.constraint(equalTo: web.centerYAnchor),
            recovery.widthAnchor.constraint(lessThanOrEqualTo: web.widthAnchor, multiplier: 0.82),
            progress.topAnchor.constraint(equalTo: web.topAnchor),
            progress.leadingAnchor.constraint(equalTo: web.leadingAnchor),
            progress.trailingAnchor.constraint(equalTo: web.trailingAnchor),
            progress.heightAnchor.constraint(equalToConstant: 3)
        ])
        if navigationInWindowToolbar {
            web.topAnchor.constraint(equalTo: content.topAnchor).isActive = true
        } else {
            content.addSubview(toolbar)
            toolbar.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                toolbar.topAnchor.constraint(equalTo: content.topAnchor, constant: 4),
                toolbar.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 10),
                toolbar.trailingAnchor.constraint(lessThanOrEqualTo: content.trailingAnchor, constant: -10),
                web.topAnchor.constraint(equalTo: toolbar.bottomAnchor, constant: 4)
            ])
        }
        observations.append(web.observe(\.url, options: [.new]) { [weak self] _, _ in
            Task { @MainActor in self?.updateAddress() }
        })
        observations.append(web.observe(\.isLoading, options: [.new]) { [weak self] _, _ in
            Task { @MainActor in self?.updateLoading() }
        })
        observations.append(web.observe(\.estimatedProgress, options: [.new]) { [weak self] _, _ in
            Task { @MainActor in self?.updateLoading() }
        })
    }

    func present(title: String) {
        if window == nil {
            let host = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 920, height: 690),
                                styleMask: [.titled, .closable, .resizable, .miniaturizable],
                                backing: .buffered, defer: false)
            host.contentView = content
            host.isReleasedWhenClosed = false
            host.minSize = NSSize(width: 440, height: 340)
            host.center()
            host.delegate = self
            window = host
        }
        window?.title = title
        window?.deminiaturize(nil)
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
        setActive(true)
    }

    func setActive(_ visible: Bool) {
        guard active != visible else { return }
        active = visible
        if visible {
            signIn.activate()
            updateAddress()
        } else {
            signIn.suspend()
            avatarPolling?.cancel()
            avatarPolling = nil
        }
    }

    @objc private func goBack() { web.goBack() }
    @objc private func goForward() { web.goForward() }
    @objc func goHome() {
        stopped = false
        web.load(URLRequest(url: URL(string: "https://chatgpt.com/")!))
        updateLoading()
    }

    func openAccountSession() {
        let url = URL(string: "https://chatgpt.com/api/auth/session")!
        web.load(URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData))
    }

    func reloadPage() {
        guard web.url != nil else { goHome(); return }
        stopped = false
        if web.reload() == nil { goHome() }
        updateLoading()
    }

    func stopLoading() {
        stopped = true
        web.stopLoading()
        updateLoading()
    }

    @objc private func refreshOrStop() {
        if isLoading { stopLoading() } else { reloadPage() }
    }

    private func updateLoading() {
        let loading = isLoading
        progress.isHidden = !loading
        if loading { progress.doubleValue = max(0.05, web.estimatedProgress) }
        guard showsStop != loading else { return }
        showsStop = loading
        let label = loading ? "停止载入" : "重新载入"
        reload.image = NSImage(systemSymbolName: loading ? "xmark" : "arrow.clockwise", accessibilityDescription: label)
        reload.setAccessibilityLabel(label)
        reload.toolTip = label
    }

    func windowWillClose(_ notification: Notification) {
        setActive(false)
        session.closed(self)
    }

    func webViewDidClose(_ webView: WKWebView) {
        if let window { window.close() }
        else { session.closed(self) }
    }

    func detachAuthorizationPage() {
        setActive(false)
        observations.removeAll()
        web.navigationDelegate = nil
        web.uiDelegate = nil
        web.stopLoading()
        content.removeFromSuperview()
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let url = navigationAction.request.url, !session.permits(url) { return nil }
        return session.popup(configuration, from: self)
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
        if navigationAction.targetFrame?.isMainFrame == false { decisionHandler(.allow); return }
        decisionHandler(navigationAction.request.url.map(session.permits) == true ? .allow : .cancel)
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        navigationRevision &+= 1
        stopped = false
        recovery.isHidden = true
        web.isHidden = false
        updateLoading()
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse,
                 decisionHandler: @escaping @MainActor (WKNavigationResponsePolicy) -> Void) {
        if active { signIn.navigationResponse(navigationResponse) }
        if navigationResponse.isForMainFrame, let response = navigationResponse.response as? HTTPURLResponse,
           response.statusCode == 403, response.mimeType == "application/json",
           let url = response.url, WebSignInEvidence.accepts(url) {
            showRecovery("访问被拒绝（403）")
        }
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        updateAddress()
        if active {
            signIn.beginDocument(with: session.lastStatus)
            signIn.navigationChanged()
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        if !recovery.isHidden, let url = webView.url, WebSignInEvidence.accepts(url) {
            let regionError = """
            (() => {
                try { return JSON.parse(document.body.innerText).error?.code === 'unsupported_country_region_territory'; }
                catch { return false; }
            })()
            """
            webView.evaluateJavaScript(regionError, in: nil, in: .defaultClient) { [weak self] result in
                guard let self, web.url == url, !recovery.isHidden, case .success(let value) = result,
                      value as? Bool == true else { return }
                errorLabel.stringValue = "当前国家或地区暂不支持此服务。"
            }
        }
        updateAddress()
        if active { signIn.navigationChanged() }
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        showError(error)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        showError(error)
    }

    private func showError(_ error: Error) {
        if (error as NSError).domain == NSURLErrorDomain && (error as NSError).code == NSURLErrorCancelled { return }
        showRecovery(error.localizedDescription)
    }

    private func showRecovery(_ message: String) {
        errorLabel.stringValue = message
        recovery.isHidden = false
        web.isHidden = true
        updateLoading()
        updateAddress()
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        showRecovery("网页已停止响应，请重新载入。")
    }

    var atChatGPT: Bool {
        guard let url = web.url else { return false }
        return url.scheme == "https" && url.host == "chatgpt.com" && (url.port == nil || url.port == 443) &&
            (url.path.isEmpty || url.path == "/" || url.path.hasPrefix("/c/") || url.path.hasPrefix("/g/"))
    }

    private func updateAddress() {
        domain.stringValue = web.url?.host ?? ""
        domain.toolTip = domain.stringValue
        back.isEnabled = web.canGoBack
        forward.isEnabled = web.canGoForward
        if active, atChatGPT, avatarPolling == nil {
            avatarPolling = Task { [weak self] in
                while !Task.isCancelled {
                    await self?.readVisibleAvatar()
                    do { try await Task.sleep(for: .seconds(2)) } catch { return }
                }
            }
        } else if !atChatGPT {
            previousAvatar = nil
            avatarPolling?.cancel()
            avatarPolling = nil
        }
    }

    private func readVisibleAvatar() async {
        guard active, content.window?.isVisible == true, atChatGPT,
              !session.embedded || session.lastStatus == .signedIn else {
            previousAvatar = nil
            return
        }
        guard let portrait = await WebProfilePortrait.read(from: web),
              !Task.isCancelled, active, portrait != previousAvatar else { return }
        session.emit(WorkspaceReply(kind: "avatar", profile: session.profile, email: portrait.email,
                                    avatar: portrait.photo, badge: portrait.badge))
        previousAvatar = portrait
    }

    func republishPortrait() {
        previousAvatar = nil
    }
}

@MainActor
private final class ProfileRecovery: NSObject, NSApplicationDelegate {
    private var profiles: ArraySlice<UUID>
    private var check: BackgroundWebCheck?

    private let billing: Bool

    init(profiles: [UUID], billing: Bool) {
        self.profiles = profiles[...]
        self.billing = billing
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        Task.detached {
            while readLine() != nil {}
            await MainActor.run { NSApp.terminate(nil) }
        }
        next()
    }

    private func next() {
        guard let profile = profiles.popFirst() else { NSApp.terminate(nil); return }
        let url = billing ? ChatGPTBilling.accountURL : URL(string: "https://chatgpt.com/")!
        var verified: (email: String, period: BillingPeriod)?
        let probe = BackgroundWebCheck(profile: profile, initial: billing ? .signedIn : .unknown, timeout: .seconds(billing ? 25 : 12),
            loadPage: { web in web.load(URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)) }) { [weak self] status in
            if let self, billing {
                BrowserSession.write(WorkspaceReply(kind: "billing", profile: profile, status: status, email: verified?.email,
                    billingPeriod: verified?.period, billingIssue: verified == nil ? check?.billingIssue : nil))
            }
            DispatchQueue.main.async { self?.next() }
        }
        if billing {
            probe.onBilling = { verified = ($0, $1) }
        } else {
            probe.onPortrait = { portrait in
                BrowserSession.write(WorkspaceReply(kind: "avatar", profile: profile, email: portrait.email,
                                                    avatar: portrait.photo, badge: portrait.badge))
            }
        }
        check = probe
        probe.start()
    }
}

#if !WEB_OTP_CHECKS
@main
#endif
private enum AccountBrowserMain {
    @MainActor static func main() {
        let args = CommandLine.arguments
        if args.count == 1 || (args.count == 2 && args[1].hasPrefix("-psn_")) {
            let host = Bundle.main.bundleURL.deletingLastPathComponent()
                .deletingLastPathComponent().deletingLastPathComponent()
            guard Bundle(url: host)?.bundleIdentifier == "local.gpt20x.switcher" else { exit(2) }
            exit(NSWorkspace.shared.open(host) ? 0 : 1)
        }
        let app = NSApplication.shared
        let delegate: any NSApplicationDelegate
        if args.count == 2, args[1] == "--workspace" {
            delegate = WorkspaceSession()
        } else if args.count > 2, ["--restore-portraits", "--check-billing"].contains(args[1]) {
            let profiles = args.dropFirst(2).compactMap(UUID.init(uuidString:))
            guard profiles.count == args.count - 2 else { exit(2) }
            delegate = ProfileRecovery(profiles: profiles, billing: args[1] == "--check-billing")
        } else {
            guard (2...3).contains(args.count), let profile = UUID(uuidString: args[1]),
                  args.count == 2 || args[2] == "--remove-profile" else { exit(2) }
            delegate = BrowserSession(profile: profile, removeProfile: args.count == 3)
        }
        app.setActivationPolicy(.accessory)
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}
