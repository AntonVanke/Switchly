import AppKit
import SwiftUI

private extension NSView {
    func installWorkspacePage(_ page: NSView) {
        page.translatesAutoresizingMaskIntoConstraints = false
        addSubview(page)
        NSLayoutConstraint.activate([
            page.topAnchor.constraint(equalTo: topAnchor),
            page.bottomAnchor.constraint(equalTo: bottomAnchor),
            page.leadingAnchor.constraint(equalTo: leadingAnchor),
            page.trailingAnchor.constraint(equalTo: trailingAnchor)
        ])
        layoutSubtreeIfNeeded()
    }
}

@MainActor
private final class WorkspaceAuthorization: NSObject, NSToolbarDelegate {
    enum Step { case login, consent, reauthorize }
    let flow: UUID
    let profile: UUID
    let accountID: Int?
    let content = NSView()
    private let pageContainer = NSView()
    let toolbar = NSToolbar(identifier: "GPT20X.Authorization")
    let browser: BrowserSession
    var onPageChange: (() -> Void)?
    var navigationControls: NSView? { displayed?.navigationControls }
    var hasPopup: Bool { displayed != nil && displayed !== browser.main }
    private let titleLabel: NSTextField
    private let cancel: () -> Void
    private let authenticatorButton: (() -> NSToolbarItem?)?
    private(set) var displayed: BrowserPage?
    private var openers: [ObjectIdentifier: BrowserPage] = [:]
    private static let titleItem = NSToolbarItem.Identifier("authorizationTitle")
    private static let navigationItem = NSToolbarItem.Identifier("authorizationNavigation")
    private static let returnItem = NSToolbarItem.Identifier("closeAuthorizationPopup")
    private static let cancelItem = NSToolbarItem.Identifier("cancelAuthorization")

    init(flow: UUID, profile: UUID, title: String, step: Step, website: BrowserSession? = nil,
         accountID: Int? = nil, authenticatorButton: (() -> NSToolbarItem?)? = nil, cancel: @escaping () -> Void) {
        self.flow = flow
        self.profile = profile
        self.accountID = accountID
        self.authenticatorButton = authenticatorButton
        self.cancel = cancel
        titleLabel = NSTextField(labelWithString: title)
        browser = website ?? BrowserSession(profile: profile, embedded: true, emit: { _ in })
        super.init()
        titleLabel.lineBreakMode = .byTruncatingMiddle
        titleLabel.font = .systemFont(ofSize: NSFont.systemFontSize, weight: .medium)
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        let steps = Self.progressHeader(step)
        let divider = NSBox()
        divider.boxType = .separator
        for view in [steps, divider, pageContainer] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(view)
        }
        NSLayoutConstraint.activate([
            steps.topAnchor.constraint(equalTo: content.topAnchor, constant: 10),
            steps.centerXAnchor.constraint(equalTo: content.centerXAnchor),
            divider.topAnchor.constraint(equalTo: steps.bottomAnchor, constant: 10),
            divider.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            divider.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            pageContainer.topAnchor.constraint(equalTo: divider.bottomAnchor),
            pageContainer.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            pageContainer.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            pageContainer.bottomAnchor.constraint(equalTo: content.bottomAnchor)
        ])
        browser.showAuthorizationPopup = { [weak self] page, opener in
            self?.openers[ObjectIdentifier(page)] = opener
            self?.show(page)
        }
        browser.closeAuthorizationPage = { [weak self] page in self?.closed(page) }
        show(browser.main)
    }

    private static func progressHeader(_ step: Step) -> NSStackView {
        func stage(_ title: String, symbol: String, active: Bool) -> NSStackView {
            let icon = NSImageView()
            icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            icon.symbolConfiguration = .init(pointSize: 15, weight: .medium)
            icon.contentTintColor = active ? .controlAccentColor : .secondaryLabelColor
            let text = NSTextField(labelWithString: title)
            text.font = .systemFont(ofSize: 13, weight: active ? .semibold : .regular)
            text.textColor = active ? .labelColor : .secondaryLabelColor
            let row = NSStackView(views: [icon, text])
            row.spacing = 6
            return row
        }
        if step == .reauthorize { return stage("授权 Codex", symbol: "person.badge.key", active: true) }
        let first = step == .login
        let arrow = NSImageView()
        arrow.image = NSImage(systemSymbolName: "chevron.right", accessibilityDescription: nil)
        arrow.contentTintColor = .tertiaryLabelColor
        let header = NSStackView(views: [
            stage("登录 ChatGPT", symbol: first ? "1.circle.fill" : "checkmark.circle.fill", active: first),
            arrow,
            stage("授权 Codex", symbol: first ? "2.circle" : "2.circle.fill", active: !first)
        ])
        header.spacing = 14
        header.setAccessibilityElement(true)
        header.setAccessibilityLabel(first ? "第 1 步，共 2 步，登录 ChatGPT" : "第 2 步，共 2 步，授权 Codex")
        return header
    }

    func open(_ request: BrowserCommand) { browser.open(request) }

    private func show(_ page: BrowserPage) {
        displayed?.content.removeFromSuperview()
        displayed = page
        pageContainer.installWorkspacePage(page.content)
        if let nav = toolbar.items.first(where: { $0.itemIdentifier == Self.navigationItem }) {
            nav.view = page.navigationControls
        }
        let back = toolbar.items.firstIndex { $0.itemIdentifier == Self.returnItem }
        if page !== browser.main, back == nil, !toolbar.items.isEmpty {
            toolbar.insertItem(withItemIdentifier: Self.returnItem, at: toolbar.items.count - 1)
        } else if page === browser.main, let back { toolbar.removeItem(at: back) }
        content.window?.makeFirstResponder(page.web)
        onPageChange?()
    }

    private func closed(_ page: BrowserPage) {
        if page === browser.main {
            if let url = page.web.url, url.scheme == "http", browser.permits(url) { return }
            cancel()
            return
        }
        let opener = openers.removeValue(forKey: ObjectIdentifier(page)) ?? browser.main
        for (id, existing) in openers where existing === page { openers[id] = opener }
        page.detachAuthorizationPage()
        if displayed === page { show(opener) }
    }

    @objc func closePopup() {
        if let displayed, displayed !== browser.main { browser.closed(displayed) }
    }

    @objc private func cancelPressed() { cancel() }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [Self.titleItem, WorkspaceSession.authenticatorItem, .flexibleSpace, Self.navigationItem, Self.returnItem, Self.cancelItem]
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        let buttons = authenticatorButton == nil ? [] : [WorkspaceSession.authenticatorItem]
        return [Self.titleItem] + buttons + [.flexibleSpace, Self.navigationItem, Self.cancelItem]
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        let item = NSToolbarItem(itemIdentifier: id)
        switch id {
        case WorkspaceSession.authenticatorItem: return authenticatorButton?()
        case Self.titleItem:
            item.view = titleLabel
            item.label = titleLabel.stringValue
        case Self.navigationItem:
            item.view = displayed?.navigationControls
            item.label = "网页导航"
        case Self.returnItem, Self.cancelItem:
            let popup = id == Self.returnItem
            item.label = popup ? "返回授权页" : "取消授权"
            let button = NSButton(title: item.label, target: self, action: popup ? #selector(closePopup) : #selector(cancelPressed))
            button.bezelStyle = .rounded
            item.view = button
        default: return nil
        }
        return item
    }

    func dispose(keepingWebsite: Bool = false) {
        onPageChange = nil
        browser.releaseAuthorizationPages(keepingMain: keepingWebsite)
        displayed = nil
        openers.removeAll()
    }
}

@MainActor
private final class StatisticsSelection: ObservableObject {
    @Published var snapshot: UsagePresentation?
    @Published var photos = [Int: Data]()
    @Published var account: Int?
}

private struct StatisticsPane: View {
    @ObservedObject var selection: StatisticsSelection
    let selectAccount: @MainActor @Sendable (Int?) -> Void
    let refresh: () -> Void

    var body: some View {
        if let snapshot = selection.snapshot {
            UsagePresentationView(snapshot: snapshot, overviewPhotos: selection.photos,
                                  account: Binding(get: { selection.account }, set: selectAccount),
                                  tabChanged: { BrowserSession.write(WorkspaceReply(kind: "dashboardTab", dashboardTab: $0)) },
                                  refresh: refresh)
        } else {
            ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

private enum WorkspacePage: String, CaseIterable, Identifiable {
    case statistics = "仪表盘"
    case website = "网页版"
    case verifier = "2FA 验证码"
    case settings = "设置"

    var id: Self { self }
    var symbol: String {
        switch self {
        case .statistics: "chart.bar"
        case .website: "globe"
        case .verifier: "key"
        case .settings: "gearshape"
        }
    }
}

@MainActor
private final class SidebarSelection: ObservableObject {
    @Published var page = WorkspacePage.statistics
}

private struct WorkspaceSidebar: View {
    @ObservedObject var selection: SidebarSelection
    let select: (WorkspacePage) -> Void

    var body: some View {
        List(selection: Binding<WorkspacePage?>(
            get: { selection.page },
            set: { if let page = $0, page != selection.page { select(page) } }
        )) {
            ForEach(WorkspacePage.allCases) { page in
                Label(page.rawValue, systemImage: page.symbol)
                    .font(.system(size: 15, weight: .medium))
                    .imageScale(.large)
                    .frame(maxWidth: .infinity, minHeight: 34, alignment: .leading)
                    .contentShape(Rectangle())
                    .tag(page)
            }
        }
        .listStyle(.sidebar)
        .accessibilityLabel("账号窗口导航")
    }
}

@MainActor
final class WorkspaceSession: NSObject, NSApplicationDelegate, NSWindowDelegate, NSToolbarDelegate, NSMenuItemValidation {
    private let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1020, height: 600),
                                  styleMask: [.titled, .closable, .miniaturizable, .resizable],
                                  backing: .buffered, defer: false)
    private let webAccountButton = NSPopUpButton(frame: .zero, pullsDown: false)
    private let warning = NSPopUpButton(frame: .zero, pullsDown: true)
    private let toolbar = NSToolbar(identifier: "GPT20X.Workspace")
    private static let accountsItem = NSToolbarItem.Identifier("accounts")
    private static let accountSessionItem = NSToolbarItem.Identifier("openAccountSession")
    private static let copyEmailItem = NSToolbarItem.Identifier("copyWebAccountEmail")
    fileprivate static let authenticatorItem = NSToolbarItem.Identifier("accountAuthenticator")
    private static let scanQRItem = NSToolbarItem.Identifier("scanAuthenticatorQR")
    private static let navigationItem = NSToolbarItem.Identifier("navigation")
    private static let warningItem = NSToolbarItem.Identifier("webLogin")
    private let content = NSView()
    private let navigation = SidebarSelection()
    private let split = NSSplitViewController()
    private let detail = NSViewController()
    private var detailPage: NSView?
    private lazy var emptyWebsite = NSHostingView(rootView:
        ContentUnavailableView {
            Label("尚无网页账号", systemImage: "globe")
        } actions: {
            Button("添加账号…") { BrowserSession.write(WorkspaceReply(kind: "addAccount")) }
        }
    )
    private let selection = StatisticsSelection()
    private lazy var statistics = NSHostingView(rootView: StatisticsPane(selection: selection, selectAccount: { [weak self] id in
        self?.setStatisticsScope(id)
    }) {
        BrowserSession.write(WorkspaceReply(kind: "refresh"))
    })
    private var profiles: [UUID: BrowserSession] = [:]
    private var accounts: [WorkspaceAccountItem] = []
    private var currentProfile: UUID?
    private var regularPage = WorkspacePage.statistics
    private let settingsModel = WorkspaceSettingsModel()
    private let verifier = WorkspaceVerifierModel()
    private lazy var verificationPage = NSHostingView(rootView:
        WorkspaceVerifierPage(settings: settingsModel, backup: verifier, chooseFile: { [weak self] action in
            guard let self else { return }
            verifier.chooseFile(for: action, in: window)
        }, selectAccount: { [weak self] entry in
            guard let self, visiblePage == .verifier, window.isVisible, !window.isMiniaturized,
                  !NSApp.isHidden, window.attachedSheet == nil,
                  accounts.contains(where: { $0.id == entry.id && $0.profile == entry.profile && $0.email == entry.email }) else { return }
            verifier.toggle(entry, title: settingsModel.displayName(for: entry), clipboard: codeClipboard) {
                BrowserSession.write(WorkspaceReply(kind: "authenticator", authenticator: $0))
            }
        }))
    private let codeClipboard = AuthenticatorClipboard()
    private var authenticator: (panel: NSPanel, model: AuthenticatorSheetModel)?
    private var qrPicker: AuthenticatorQRPicker?
    private lazy var otpFill = WebOTPAutofill(source: { [weak self] in self?.otpSource() }) {
        BrowserSession.write(WorkspaceReply(kind: "authenticator", authenticator: $0))
    }
    private var selectedWebsitePage: BrowserPage? {
        guard !showsAuthorization, regularPage == .website,
              let profile = selectedWebEntry?.profile, let page = profiles[profile]?.main,
              page.web.window === window else { return nil }
        return page
    }

    @objc private func openAccountSession() {
        guard window.attachedSheet == nil else { return }
        selectedWebsitePage?.openAccountSession()
    }
    private var webLocation: [NSKeyValueObservation] = []
    private lazy var settingsPage = NSHostingView(rootView: WorkspaceSettingsView(model: settingsModel))
    private var showsAuthorization: Bool {
        guard let pane = authorization else { return false }
        return detailPage === pane.content
    }
    private var visiblePage: WorkspacePage { showsAuthorization ? .website : regularPage }
    private var reportedVisible = false
    private var displayed: NSView?
    private var webCheck: BackgroundWebCheck?
    private var checkingProfile: UUID?
    private var lastChecked: [UUID: Date] = [:]
    private var observedStatuses: [UUID: WebSignInStatus] = [:]
    private var recheck: Task<Void, Never>?
    private var authorization: WorkspaceAuthorization?
    private var enrollment: WorkspaceAuthorization?
    private static let cancelEnrollmentItem = NSToolbarItem.Identifier("cancelWebEnrollment")
    private weak var responderBeforeAuthorization: NSView?
    private let defaults: UserDefaults
    private static let statisticsScopeKey = "workspace.statisticsAccount"
    private static let webAccountKey = "workspace.webAccount"
    private var preferredWebAccount: Int?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        preferredWebAccount = defaults.object(forKey: Self.webAccountKey) as? Int
        super.init()
        selection.account = defaults.object(forKey: Self.statisticsScopeKey) as? Int
    }

    private var selectedWebEntry: WorkspaceAccountItem? {
        guard let currentProfile else { return nil }
        return accounts.first { $0.profile == currentProfile }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NotificationCenter.default.addObserver(self, selector: #selector(otpWindowActivated),
                                               name: NSWindow.didBecomeKeyNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(otpWindowDeactivated),
                                               name: NSWindow.didResignKeyNotification, object: nil)
        let viewMenu = NSMenu(title: "显示")
        viewMenu.addItem(withTitle: "仪表盘", action: #selector(showStatisticsFromMenu), keyEquivalent: "1").target = self
        viewMenu.addItem(withTitle: "网页版", action: #selector(showWebsiteFromMenu), keyEquivalent: "2").target = self
        viewMenu.addItem(withTitle: "2FA 验证码", action: #selector(showVerifierFromMenu), keyEquivalent: "3").target = self
        viewMenu.addItem(.separator())
        let toggle = viewMenu.addItem(withTitle: "隐藏侧栏", action: #selector(toggleSidebar), keyEquivalent: "s")
        toggle.keyEquivalentModifierMask = [.command, .control]
        toggle.target = self
        installBrowserMenu(viewMenu: viewMenu)
        if let appMenu = NSApp.mainMenu?.items.first?.submenu {
            let settings = NSMenuItem(title: "设置…", action: #selector(showSettingsFromMenu), keyEquivalent: ",")
            settings.target = self
            appMenu.insertItem(settings, at: 0)
            appMenu.insertItem(.separator(), at: 1)
        }
        settingsModel.change = { BrowserSession.write(WorkspaceReply(kind: "setPreference", setting: $0)) }
        settingsModel.pairWatch = { BrowserSession.write(WorkspaceReply(kind: "pairWatch", relayHost: $0, relayToken: $1, watchCode: $2)) }
        settingsModel.approveWatch = { BrowserSession.write(WorkspaceReply(kind: "approveWatch", watchCode: $0)) }
        settingsModel.pair = { BrowserSession.write(WorkspaceReply(kind: "remotePair", relayHost: $0, relayToken: $1, remoteDevice: $2)) }
        settingsModel.revealRelayFile = { BrowserSession.write(WorkspaceReply(kind: "remoteRevealRelayFile")) }
        settingsModel.revoke = { BrowserSession.write(WorkspaceReply(kind: "remoteRevoke", remoteDevice: $0)) }
        settingsModel.rename = { BrowserSession.write(WorkspaceReply(kind: "remoteRename", remoteDevice: $0, deviceName: $1)) }
        settingsModel.setDesktopTasks = { BrowserSession.write(WorkspaceReply(kind: "remoteTasks", desktopTasksEnabled: $0)) }
        settingsModel.setDesktopAnswers = { BrowserSession.write(WorkspaceReply(kind: "remoteAnswers", desktopAnswersEnabled: $0)) }
        settingsModel.setLoginItem = { BrowserSession.write(WorkspaceReply(kind: "setLoginItem", loginItemEnabled: $0)) }
        settingsModel.showLoginItems = { BrowserSession.write(WorkspaceReply(kind: "showLoginItems")) }
        settingsModel.checkForUpdates = { BrowserSession.write(WorkspaceReply(kind: "checkForUpdates")) }
        settingsModel.installUpdate = { BrowserSession.write(WorkspaceReply(kind: "installUpdate")) }
        settingsModel.showAccessibility = { BrowserSession.write(WorkspaceReply(kind: "showAccessibility")) }
        settingsModel.remove = { BrowserSession.write(WorkspaceReply(kind: "removeAccount", account: $0)) }
        settingsModel.showAuthenticator = { [weak self] in self?.showAuthenticator(for: $0) }
        settingsModel.audit.activityChanged = { [weak self] in self?.scheduleChecks() }
        settingsModel.audit.isAuthorizing = { [weak self] in self?.authorization?.profile == $0 }
        settingsModel.audit.didCheck = { [weak self] id, profile, status, email, outcome in
            guard let self, let entry = accounts.first(where: { $0.id == id && $0.profile == profile }) else { return }
            let previous = self.status(of: entry)
            lastChecked[profile] = .now
            if let status, outcome == .online || outcome == .needsLogin {
                observedStatuses[profile] = status
                profiles[profile]?.lastStatus = status
                if status == .signedIn { profiles[profile]?.hadLogin = true }
                BrowserSession.write(WorkspaceReply(kind: "status", profile: profile, status: status))
            } else if previous.requiresLogin || outcome == .mismatch {
                observedStatuses[profile] = .unknown
                profiles[profile]?.lastStatus = .unknown
                if previous.requiresLogin {
                    BrowserSession.write(WorkspaceReply(kind: "invalidateWebLogin", profile: profile, status: previous))
                }
            }
            if let email, outcome == .online || outcome == .mismatch {
                BrowserSession.write(WorkspaceReply(kind: "checkedWebIdentity", profile: profile, email: email))
            }
            updateToolbar()
        }
        settingsModel.openWebAccount = { [weak self] entry, login in
            guard let self, authorization == nil, !settingsModel.busy,
                  accounts.contains(where: { $0.id == entry.id && $0.email == entry.email && $0.profile == entry.profile }) else { return }
            if login { openWebLogin(for: entry) }
            else { requestWebsite(for: entry.id) }
        }
        window.toolbarStyle = .unifiedCompact
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 660, height: 435)
        window.center()
        window.setFrameAutosaveName("GPT20XAccountWorkspace")
        let initialFrame = window.frame
        window.delegate = self

        webAccountButton.action = #selector(selectWebAccount)
        webAccountButton.setAccessibilityLabel("网页账号")
        webAccountButton.target = self
        webAccountButton.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        webAccountButton.cell?.lineBreakMode = .byTruncatingMiddle
        webAccountButton.widthAnchor.constraint(lessThanOrEqualToConstant: 240).isActive = true
        warning.setAccessibilityLabel("网页版登录提醒")
        let sidebar = NSHostingController(rootView: WorkspaceSidebar(selection: navigation) { [weak self] page in
            switch page {
            case .statistics: self?.showStatisticsFromMenu()
            case .website: self?.showWebsiteFromMenu()
            case .verifier: self?.showVerifierFromMenu()
            case .settings: self?.showSettingsFromMenu()
            }
        })
        let sidebarItem = NSSplitViewItem(sidebarWithViewController: sidebar)
        sidebarItem.minimumThickness = 168
        sidebarItem.maximumThickness = 300
        sidebarItem.preferredThicknessFraction = 0.20
        sidebarItem.canCollapse = true
        detail.view = NSView()
        let detailItem = NSSplitViewItem(viewController: detail)
        detailItem.minimumThickness = 420
        split.splitView.isVertical = true
        split.splitView.dividerStyle = .thin
        split.addSplitViewItem(sidebarItem)
        split.addSplitViewItem(detailItem)
        window.contentViewController = split
        showDetail(content)
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        toolbar.allowsUserCustomization = false
        window.toolbar = toolbar
        window.setFrame(initialFrame, display: false)
        let initialWidth = min(224, max(184, initialFrame.width * sidebarItem.preferredThicknessFraction))
        split.splitView.setPosition(initialWidth.rounded(), ofDividerAt: 0)
        updateToolbar()
        Task.detached { [weak self] in
            while let line = readLine() {
                if let command = try? JSONDecoder().decode(WorkspaceDisplayCommand.self, from: Data(line.utf8)) {
                    await self?.receive(command)
                }
            }
            await MainActor.run { NSApp.terminate(nil) }
        }
    }

    private func receive(_ command: WorkspaceDisplayCommand) {
        switch command.kind {
        case "verificationBackup":
            if let result = command.backup { verifier.receive(result) }
        case "authenticator":
            if let result = command.authenticator {
                authenticator?.model.receive(result)
                verifier.expanded?.receive(result)
                otpFill.receive(result)
            }
        case "enrollWeb":
            beginWebEnrollment(command)
        case "authorize":
            beginAuthorization(command)
        case "endAuthorization":
            guard let flow = command.flow, let profile = command.profile else { return }
            if authorization?.flow == flow, authorization?.profile == profile {
                releaseAuthorization(refreshProfile: command.afterAuthorization == true ? profile : nil,
                                     registeredAccount: command.account)
            }
            BrowserSession.write(WorkspaceReply(kind: "authorizationEnded", flow: flow, profile: profile))
        case "settingsState":
            if let preferences = command.preferences {
                if preferences.hideAccountAddresses != settingsModel.preferences.hideAccountAddresses { verifier.collapse() }
                settingsModel.preferences = preferences
            }
            if let busy = command.settingsBusy { settingsModel.busy = busy }
            if let update = command.update { settingsModel.update = update }
            if let remote = command.remote { settingsModel.remote = remote }
            if let loginItem = command.loginItem { settingsModel.loginItem = loginItem }
            settingsModel.removalNotice = command.removalNotice
        case "snapshot":
            var update = command.snapshot
            if update?.sessions == nil { update?.sessions = selection.snapshot?.sessions }
            selection.snapshot = update
        case "accounts":
            guard let list = command.accounts else { return }
            let photos = Dictionary(uniqueKeysWithValues: list.compactMap { row in row.photo.map { (row.id, $0) } })
            if photos != selection.photos { selection.photos = photos }
            let retired = Set(accounts.compactMap(\.profile)).subtracting(list.compactMap(\.profile))
            if let expanded = verifier.expanded,
               accounts.first(where: \.current)?.id != list.first(where: \.current)?.id ||
                !list.contains(where: { expanded.matches($0) && settingsModel.displayName(for: $0) == expanded.title }) {
                verifier.collapse()
            }
            // The separate billing check can discover an expired session while this window stays open.
            for entry in list where entry.status.requiresLogin {
                if let profile = entry.profile, accounts.first(where: { $0.profile == profile })?.status == .signedIn {
                    observedStatuses[profile] = entry.status
                }
            }
            accounts = list
            settingsModel.accounts = list
            settingsModel.audit.reconcile(list)
            if let model = authenticator?.model,
               !list.contains(where: { model.matches($0) && settingsModel.displayName(for: $0) == model.title }) {
                closeAuthenticator()
            }
            let lostWebPage = regularPage == .website && currentProfile.map(retired.contains) == true
            if let currentProfile, retired.contains(currentProfile) {
                self.currentProfile = nil
                if lostWebPage {
                    regularPage = .statistics
                    attach(statistics)
                    reportVisibility()
                }
            }
            for profile in retired {
                observedStatuses.removeValue(forKey: profile)
                lastChecked.removeValue(forKey: profile)
                guard let browser = profiles.removeValue(forKey: profile) else { continue }
                browser.main.setActive(false)
                browser.closePopups()
            }
            if regularPage == .website, let currentProfile, let entry = list.first(where: { $0.profile == currentProfile }) {
                rememberWebAccount(entry.id)
                if requestedLoginAccount == entry.id {
                    requestedLoginAccount = nil
                    profiles[currentProfile]?.open(loginRequest)
                }
            }
            if let id = selection.account, !list.contains(where: { $0.id == id }) { setStatisticsScope(nil) }
            if let id = preferredWebAccount, !list.contains(where: { $0.id == id }) { rememberWebAccount(nil) }
            for entry in list {
                if let uuid = entry.profile, let browser = profiles[uuid] {
                    browser.lastStatus = observedStatuses[uuid] ?? entry.status
                    browser.hadLogin = browser.hadLogin || entry.wasSignedIn
                }
            }
            updateToolbar()
            scheduleChecks()
            if lostWebPage, !showsAuthorization, window.isKeyWindow, let entry = preferredWebEntry {
                requestWebsite(for: entry.id)
            }
        case "settings":
            showSettingsFromMenu()
        case "stats":
            showStatisticsFromMenu()
        case "web":
            if authorization != nil { showAuthorization(); return }
            guard let profile = command.profile, let title = command.title, let url = command.url else { return }
            let request = BrowserCommand(url: url, title: title)
            guard request.isStartPage else { return }
            let entry = accounts.first { $0.profile == profile }
            let reloadAfterAuthorization = command.afterAuthorization == true &&
                profiles[profile]?.lastStatus.needsAttention == true && profiles[profile]?.main.atChatGPT == true
            let browser: BrowserSession
            if let existing = profiles[profile] { browser = existing }
            else {
                browser = makeWebsite(profile: profile, entry: entry)
                profiles[profile] = browser
            }
            showWeb(profile: profile)
            if let requestedLoginAccount, requestedLoginAccount == entry?.id {
                self.requestedLoginAccount = nil
                browser.open(loginRequest)
            } else {
                if entry != nil { requestedLoginAccount = nil }
                if reloadAfterAuthorization { browser.main.web.reload() }
                else { browser.open(request) }
            }
        default:
            break
        }
    }

    private func showDetail(_ view: NSView) {
        guard detailPage !== view else { return }
        verifier.collapse()
        closeAuthenticator()
        detailPage?.removeFromSuperview()
        detailPage = view
        detail.view.installWorkspacePage(view)
    }

    private func attach(_ view: NSView) {
        guard displayed !== view else { return }
        verifier.collapse()
        closeAuthenticator()
        displayed?.removeFromSuperview()
        displayed = view
        content.installWorkspacePage(view)
    }

    private func present() {
        if NSApp.activationPolicy() != .regular { NSApp.setActivationPolicy(.regular) }
        if window.isMiniaturized { window.deminiaturize(nil) }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        reportVisibility()
    }

    private func makeWebsite(profile: UUID, entry: WorkspaceAccountItem? = nil) -> BrowserSession {
        BrowserSession(profile: profile, embedded: true, status: observedStatuses[profile] ?? entry?.status ?? .unknown,
                       hadLogin: entry?.wasSignedIn ?? false) { [weak self] event in
            guard let self else { return }
            if let site = enrollment, site.profile == profile {
                if event.status == .signedIn, authorization === site {
                    Task { [weak self, weak site] in
                        guard let site else { return }
                        let portrait = await WebProfilePortrait.read(from: site.browser.main.web)
                        guard self?.authorization === site, site.browser.lastStatus == .signedIn else { return }
                        BrowserSession.write(WorkspaceReply(kind: "webEnrollmentReady", flow: site.flow, profile: profile, email: portrait?.email))
                    }
                }
                return
            }
            guard profiles[profile] != nil else { return }
            BrowserSession.write(event)
            if let status = event.status {
                observedStatuses[profile] = status
                lastChecked[profile] = .now
                if let entry = accounts.first(where: { $0.profile == profile }) {
                    settingsModel.audit.refreshAfterLoginChange(entry)
                }
            }
            updateToolbar()
        }
    }

    private func beginWebEnrollment(_ command: WorkspaceDisplayCommand) {
        guard let flow = command.flow, let profile = command.profile else { return }
        if enrollment?.flow == flow, enrollment?.profile == profile { showAuthorization(); return }
        if authorization != nil { cancelAuthorization() }
        responderBeforeAuthorization = window.firstResponder as? NSView
        if let currentProfile { profiles[currentProfile]?.main.setActive(false) }
        let pane = WorkspaceAuthorization(flow: flow, profile: profile, title: command.title ?? "添加账号", step: .login,
                                          website: makeWebsite(profile: profile)) { [weak self] in self?.cancelAuthorization() }
        enrollment = pane
        authorization = pane
        settingsModel.audit.authorizationStarted(for: profile)
        pane.onPageChange = { [weak self] in self?.updateToolbar() }
        showAuthorization()
        pane.open(loginRequest)
    }

    private func beginAuthorization(_ command: WorkspaceDisplayCommand) {
        guard let flow = command.flow, let profile = command.profile, let url = command.url else { return }
        let request = BrowserCommand(url: url, title: command.title ?? "账号授权")
        guard request.isStartPage else {
            if authorization?.flow == flow, authorization?.profile == profile { cancelAuthorization(); return }
            BrowserSession.write(WorkspaceReply(kind: "cancelAuthorization", flow: flow, profile: profile))
            BrowserSession.write(WorkspaceReply(kind: "authorizationEnded", flow: flow, profile: profile))
            return
        }
        var presentNextStep = true
        if let current = authorization, current.flow == flow, current.profile == profile {
            guard current === enrollment else { return }
            presentNextStep = showsAuthorization
            current.browser.main.setActive(false)
        } else {
            if authorization != nil { cancelAuthorization() }
            responderBeforeAuthorization = window.firstResponder as? NSView
            if let currentProfile { profiles[currentProfile]?.main.setActive(false) }
        }
        let knownAccount = enrollment == nil ? command.account : nil
        let pane = WorkspaceAuthorization(flow: flow, profile: profile, title: request.title,
                                          step: enrollment == nil ? .reauthorize : .consent, accountID: knownAccount,
                                          authenticatorButton: knownAccount == nil ? nil : { [weak self] in
                                              self?.makeAuthenticatorItem()
                                          }) { [weak self] in
            self?.cancelAuthorization()
        }
        authorization = pane
        settingsModel.audit.authorizationStarted(for: profile)
        pane.onPageChange = { [weak self] in self?.updateToolbar() }
        if presentNextStep { showAuthorization() }
        pane.open(request)
    }

    private func releaseAuthorization(refreshProfile: UUID? = nil, registeredAccount: Int? = nil, restore: Bool = true) {
        guard let pane = authorization else { return }
        let site = enrollment
        let wasPresented = showsAuthorization
        let keepWebsite = site != nil && site?.profile == refreshProfile && restore
        if pane !== site { pane.dispose() }
        site?.dispose(keepingWebsite: keepWebsite)
        enrollment = nil
        authorization = nil
        guard restore else { return }
        if let entry = accounts.first(where: { $0.profile == pane.profile }) {
            settingsModel.audit.refreshAfterLoginChange(entry)
        }
        showDetail(content)
        window.toolbar = toolbar
        if keepWebsite, let site {
            profiles[site.profile] = site.browser
            observedStatuses[site.profile] = site.browser.lastStatus
            lastChecked[site.profile] = .now
            BrowserSession.write(WorkspaceReply(kind: "status", profile: site.profile, status: site.browser.lastStatus))
            responderBeforeAuthorization = nil
            if wasPresented { showWeb(profile: site.profile) } else { updateToolbar() }
            site.browser.main.republishPortrait()
            return
        }
        if displayed == nil { attach(statistics) }
        if let profile = refreshProfile {
            lastChecked.removeValue(forKey: profile)
            if let browser = profiles[profile], let url = browser.main.web.url,
               WebSignInEvidence.navigation(url) == .guest {
                browser.open(BrowserCommand(url: URL(string: "https://chatgpt.com/")!, title: "ChatGPT"))
            }
        }
        if regularPage == .website, let currentProfile { profiles[currentProfile]?.main.setActive(!window.isMiniaturized) }
        updateToolbar()
        if wasPresented, let view = responderBeforeAuthorization, view.window === window { window.makeFirstResponder(view) }
        responderBeforeAuthorization = nil
        reportVisibility()
        if wasPresented, site != nil, let registeredAccount { requestWebsite(for: registeredAccount) }
    }

    private func cancelAuthorization(restore: Bool = true) {
        guard let flow = authorization?.flow, let profile = authorization?.profile else { return }
        BrowserSession.write(WorkspaceReply(kind: "cancelAuthorization", flow: flow, profile: profile))
        releaseAuthorization(restore: restore)
        BrowserSession.write(WorkspaceReply(kind: "authorizationEnded", flow: flow, profile: profile))
    }

    private func updateEnrollmentToolbar(for pane: WorkspaceAuthorization) {
        setToolbarItem(Self.accountsItem, visible: true, at: 0)
        webAccountButton.removeAllItems()
        webAccountButton.addItem(withTitle: "添加账号")
        webAccountButton.isEnabled = false
        setToolbarItem(Self.copyEmailItem, visible: false, at: 0)
        setToolbarItem(Self.accountSessionItem, visible: false, at: 0)
        setToolbarItem(Self.authenticatorItem, visible: false, at: 0)
        setToolbarItem(Self.scanQRItem, visible: false, at: 0)
        setToolbarItem(Self.warningItem, visible: false, at: 0)
        setToolbarItem(Self.navigationItem, visible: true, at: 2)
        toolbar.items.first(where: { $0.itemIdentifier == Self.navigationItem })?.view = pane.navigationControls
        setToolbarItem(Self.cancelEnrollmentItem, visible: true, at: toolbar.items.count)
        let actions = toolbar.items.first(where: { $0.itemIdentifier == Self.cancelEnrollmentItem })?.view as? NSStackView
        actions?.arrangedSubviews.first?.isHidden = !pane.hasPopup
    }

    private func enrollmentCancelItem() -> NSToolbarItem {
        let item = NSToolbarItem(itemIdentifier: Self.cancelEnrollmentItem)
        let back = NSButton(title: "返回", target: self, action: #selector(closeEnrollmentPopup))
        let cancel = NSButton(title: "取消", target: self, action: #selector(cancelEnrollment))
        back.bezelStyle = .rounded
        cancel.bezelStyle = .rounded
        item.label = "取消添加账号"
        let actions = NSStackView(views: [back, cancel])
        actions.spacing = 4
        item.view = actions
        return item
    }

    @objc private func closeEnrollmentPopup() { authorization?.closePopup() }
    @objc private func cancelEnrollment() { cancelAuthorization() }

    private func showAuthorization() {
        guard let pane = authorization else { return }
        showDetail(pane.content)
        window.toolbar = enrollment == nil ? pane.toolbar : toolbar
        updateToolbar()
        present()
        if pane === enrollment { pane.browser.main.setActive(true) }
    }

    private func showPage(_ page: WorkspacePage, contentView: NSView) {
        requestedLoginAccount = nil
        if let currentProfile { profiles[currentProfile]?.main.setActive(false) }
        if enrollment === authorization { enrollment?.browser.main.setActive(false) }
        regularPage = page
        showDetail(content)
        if window.toolbar !== toolbar { window.toolbar = toolbar }
        attach(contentView)
        updateToolbar()
        present()
    }

    private func showWeb(profile: UUID) {
        guard let page = profiles[profile]?.main else { return }
        if let currentProfile, currentProfile != profile { profiles[currentProfile]?.main.setActive(false) }
        regularPage = .website
        showDetail(content)
        currentProfile = profile
        webLocation = [
            page.web.observe(\.url, options: [.new]) { [weak self] _, _ in
                Task { @MainActor in self?.updateToolbar() }
            },
            page.web.observe(\.isLoading, options: [.new]) { [weak self] _, _ in
                Task { @MainActor in self?.updateToolbar() }
            }
        ]
        if let entry = accounts.first(where: { $0.profile == profile }) { rememberWebAccount(entry.id) }
        attach(page.content)
        updateToolbar()
        present()
        page.setActive(true)
    }

    private func requestWebsite(for id: Int) {
        if let entry = accounts.first(where: { $0.id == id }), let profile = entry.profile, profiles[profile] != nil {
            showWeb(profile: profile)
        } else { BrowserSession.write(WorkspaceReply(kind: "openAccount", account: id)) }
    }

    @objc private func showStatisticsFromMenu() {
        showPage(.statistics, contentView: statistics)
    }

    @objc private func showSettingsFromMenu() {
        BrowserSession.write(WorkspaceReply(kind: "refreshLoginItem"))
        showPage(.settings, contentView: settingsPage)
    }

    @objc private func showVerifierFromMenu() {
        showPage(.verifier, contentView: verificationPage)
    }

    @objc private func showWebsiteFromMenu() {
        if authorization != nil { showAuthorization(); return }
        if let entry = preferredWebEntry {
            requestWebsite(for: entry.id)
        } else {
            if let currentProfile { profiles[currentProfile]?.main.setActive(false) }
            currentProfile = nil
            showPage(.website, contentView: emptyWebsite)
        }
    }

    @objc private func toggleSidebar() {
        split.toggleSidebar(nil)
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(toggleSidebar) {
            menuItem.title = split.splitViewItems.first?.isCollapsed == true ? "显示侧栏" : "隐藏侧栏"
            return true
        }
        let page: WorkspacePage
        switch menuItem.action {
        case #selector(showStatisticsFromMenu): page = .statistics
        case #selector(showWebsiteFromMenu): page = .website
        case #selector(showVerifierFromMenu): page = .verifier
        case #selector(showSettingsFromMenu): return true
        default: return true
        }
        menuItem.state = visiblePage == page ? .on : .off
        return true
    }

    private var preferredWebEntry: WorkspaceAccountItem? {
        accounts.first(where: { $0.id == preferredWebAccount }) ?? accounts.first(where: { $0.current }) ?? accounts.first
    }

    private func setStatisticsScope(_ id: Int?) {
        guard selection.account != id else { return }
        selection.account = id
        defaults.set(id, forKey: Self.statisticsScopeKey)
        updateToolbar()
    }

    @objc private func selectWebAccount() {
        requestedLoginAccount = nil
        if let id = webAccountButton.selectedItem?.representedObject as? Int { requestWebsite(for: id) }
        else if webAccountButton.selectedItem?.identifier == Self.addAccountMenuItem {
            BrowserSession.write(WorkspaceReply(kind: "addAccount"))
        }
        updateToolbar()
    }

    private static let addAccountMenuItem = NSUserInterfaceItemIdentifier("addWebAccount")

    private var toolbarAuthenticatorAccount: WorkspaceAccountItem? {
        if showsAuthorization {
            guard let id = authorization?.accountID else { return nil }
            return accounts.first { $0.id == id }
        }
        return regularPage == .website ? selectedWebEntry : nil
    }

    private func otpSource() -> WebOTPAutofill.Source? {
        guard NSApp.isActive, !NSApp.isHidden, visiblePage == .website, qrPicker == nil, authenticator == nil,
              window.isVisible, !window.isMiniaturized, window.attachedSheet == nil,
              let active = NSApp.keyWindow, active.isVisible, !active.isMiniaturized, active.attachedSheet == nil,
              let account = toolbarAuthenticatorAccount, let email = account.email, !email.isEmpty else { return nil }
        let page: BrowserPage
        let profile: UUID
        let flow: UUID?
        if showsAuthorization {
            guard enrollment == nil, let pane = authorization, let current = pane.displayed,
                  pane.accountID == account.id, account.profile == nil || account.profile == pane.profile,
                  active === window, current.web.window === active else { return nil }
            (page, profile, flow) = (current, pane.profile, pane.flow)
        } else {
            guard let selected = account.profile, currentProfile == selected, let browser = profiles[selected],
                  let current = active === window ? browser.main : browser.popup(in: active),
                  current.web.window === active else { return nil }
            (page, profile, flow) = (current, selected, nil)
        }
        guard !page.web.isHiddenOrHasHiddenAncestor else { return nil }
        if AccountQRCode.allows(page.web.url), account.webIdentityMismatch == true { return nil }
        return .init(page: page, profile: profile, account: account.id, email: email, flow: flow,
                     displayName: settingsModel.displayName(for: account))
    }

    @objc private func otpWindowActivated(_ notification: Notification) {
        Task { @MainActor [weak self] in self?.otpFill.refresh() }
    }

    @objc private func otpWindowDeactivated(_ notification: Notification) { otpFill.stop() }

    private func makeAuthenticatorItem() -> NSToolbarItem {
        let item = NSToolbarItem(itemIdentifier: Self.authenticatorItem)
        item.label = "账号验证码"
        item.toolTip = item.label
        item.image = NSImage(systemSymbolName: "key", accessibilityDescription: item.label)
        item.target = self
        item.action = #selector(showToolbarAuthenticator)
        item.autovalidates = false
        item.isEnabled = toolbarAuthenticatorAccount != nil
        return item
    }

    @objc private func showToolbarAuthenticator() {
        if let entry = toolbarAuthenticatorAccount { showAuthenticator(for: entry) }
    }

    private func qrPage(for entry: WorkspaceAccountItem) -> BrowserPage? {
        guard !showsAuthorization, regularPage == .website,
              let selected = selectedWebEntry, selected.id == entry.id, selected.profile == entry.profile,
              let email = entry.email, !email.isEmpty, selected.email == email,
              let profile = selected.profile, let browser = profiles[profile], browser.lastStatus == .signedIn,
              browser.main.web.window === window, !browser.main.web.isLoading,
              AccountQRCode.allows(browser.main.web.url) else { return nil }
        return browser.main
    }

    private func selectQRCode(for entry: WorkspaceAccountItem, page: BrowserPage, source: URL) {
        guard let email = entry.email, qrPage(for: entry) === page, page.web.url == source else { return }
        qrPicker?.cancel()
        qrPicker = AuthenticatorQRPicker(web: page.web, email: email, stillCurrent: { [weak self, weak page] in
            guard let self, let page else { return false }
            return self.qrPage(for: entry) === page && page.web.url == source
        }) { [weak self, weak page] result in
            guard let self else { return }
            qrPicker = nil
            guard let result, let page, qrPage(for: entry) === page, page.web.url == source else { return }
            switch result {
            case .success(let qr): showAuthenticator(for: entry, pickedCode: qr)
            case .failure(let reason): showAuthenticator(for: entry, scanNotice: reason.localizedDescription)
            }
        }
        qrPicker?.scanSetupOnce()
    }

    @objc private func scanWebQRCode() {
        guard window.attachedSheet == nil, let entry = selectedWebEntry,
              let page = qrPage(for: entry), let source = page.web.url else { return }
        selectQRCode(for: entry, page: page, source: source)
    }

    private func showAuthenticator(for entry: WorkspaceAccountItem, pickedCode: AccountQRCode? = nil, scanNotice: String? = nil) {
        guard window.attachedSheet == nil, accounts.contains(where: { $0.id == entry.id && $0.email == entry.email }) else { return }
        qrPicker?.cancel()
        let page = qrPage(for: entry)
        let source = page?.web.url
        let model = AuthenticatorSheetModel(account: entry, title: settingsModel.displayName(for: entry), clipboard: codeClipboard,
                                           pickedCode: pickedCode, scanNotice: scanNotice,
                                           scanStillCurrent: { [weak self, weak page] in
            guard let self, let page else { return false }
            return self.qrPage(for: entry) === page && page.web.url == source
        }) {
            BrowserSession.write(WorkspaceReply(kind: "authenticator", authenticator: $0))
        }
        let pick: (() -> Void)? = page == nil ? nil : { [weak self] in self?.closeAuthenticator(pickQR: true) }
        let host = NSHostingController(rootView: AuthenticatorSheet(model: model, returnToLoginAfterCopy: visiblePage == .website, pickQRCode: pick) {
            [weak self] in self?.closeAuthenticator()
        })
        let panel = NSPanel(contentViewController: host)
        panel.styleMask = [.titled]
        panel.isReleasedWhenClosed = false
        authenticator = (panel, model)
        window.beginSheet(panel) { [weak self, weak model, weak page] reply in
            model?.dismiss()
            if self?.authenticator?.model === model { self?.authenticator = nil }
            if reply == .continue, let page, let source { self?.selectQRCode(for: entry, page: page, source: source) }
        }
        model.request(.read)
    }

    private func closeAuthenticator(pickQR: Bool = false) {
        qrPicker?.cancel()
        guard let sheet = authenticator else { return }
        authenticator = nil
        sheet.model.dismiss()
        if let confirmation = sheet.panel.attachedSheet { sheet.panel.endSheet(confirmation, returnCode: .cancel) }
        window.endSheet(sheet.panel, returnCode: pickQR ? .continue : .cancel)
    }

    @objc private func copyWebAccountEmail() {
        guard authorization == nil, regularPage == .website, let email = selectedWebEntry?.email, !email.isEmpty else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        guard pasteboard.setString(email, forType: .string) else { return }
        showWebFeedback("邮箱已复制", email: true)
    }

    private func showWebFeedback(_ message: String, email: Bool = false) {
        guard currentProfile != nil, visiblePage == .website, !showsAuthorization else { return }
        copiedEmail = email
        emailFeedbackProfile = currentProfile
        feedbackLabel.stringValue = message
        updateCopyEmailItem()
        if emailFeedback.superview == nil {
            content.addSubview(emailFeedback)
            NSLayoutConstraint.activate([
                emailFeedback.topAnchor.constraint(equalTo: content.topAnchor, constant: 14),
                emailFeedback.centerXAnchor.constraint(equalTo: content.centerXAnchor)
            ])
        }
        NSAccessibility.post(element: window, notification: .announcementRequested, userInfo: [
            .announcement: message, .priority: NSAccessibilityPriorityLevel.medium.rawValue
        ])
        emailFeedbackTask?.cancel()
        emailFeedbackTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(1.5)) } catch { return }
            self?.clearEmailFeedback()
        }
    }

    private var copiedEmail = false
    private let feedbackLabel = NSTextField(labelWithString: "")
    private var emailFeedbackProfile: UUID?
    private var emailFeedbackTask: Task<Void, Never>?
    private lazy var emailFeedback: NSVisualEffectView = {
        let feedback = NSVisualEffectView()
        feedback.translatesAutoresizingMaskIntoConstraints = false
        feedback.material = .popover
        feedback.blendingMode = .withinWindow
        feedback.wantsLayer = true
        feedback.layer?.cornerRadius = 16
        feedbackLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        let row = NSStackView(views: [feedbackLabel])
        row.translatesAutoresizingMaskIntoConstraints = false
        row.spacing = 6
        feedback.addSubview(row)
        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: feedback.topAnchor, constant: 8),
            row.bottomAnchor.constraint(equalTo: feedback.bottomAnchor, constant: -8),
            row.leadingAnchor.constraint(equalTo: feedback.leadingAnchor, constant: 14),
            row.trailingAnchor.constraint(equalTo: feedback.trailingAnchor, constant: -14)
        ])
        return feedback
    }()

    private func clearEmailFeedback() {
        emailFeedbackTask?.cancel()
        emailFeedbackTask = nil
        emailFeedbackProfile = nil
        emailFeedback.removeFromSuperview()
        updateCopyEmailItem()
    }

    private func updateCopyEmailItem() {
        guard let item = toolbar.items.first(where: { $0.itemIdentifier == Self.copyEmailItem }) else { return }
        item.isEnabled = selectedWebEntry?.email?.isEmpty == false
        let copied = copiedEmail && emailFeedbackProfile != nil && emailFeedbackProfile == currentProfile
        item.toolTip = copied ? "邮箱已复制" : item.label
        item.image = NSImage(systemSymbolName: copied ? "checkmark" : "doc.on.doc", accessibilityDescription: item.toolTip)
    }

    private func rememberWebAccount(_ id: Int?) {
        guard preferredWebAccount != id else { return }
        preferredWebAccount = id
        defaults.set(id, forKey: Self.webAccountKey)
    }

    private func label(for entry: WorkspaceAccountItem) -> String {
        if accounts.contains(where: { $0.id != entry.id && $0.title == entry.title }) {
            return entry.title + " · " + String(format: "%02d", entry.id)
        }
        return entry.title
    }

    private func status(of entry: WorkspaceAccountItem) -> WebSignInStatus {
        if let uuid = entry.profile, let observed = observedStatuses[uuid] { return observed }
        if let uuid = entry.profile, let page = profiles[uuid] { return page.lastStatus }
        return entry.status
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [Self.accountsItem, Self.copyEmailItem, Self.accountSessionItem, Self.authenticatorItem, Self.scanQRItem, .flexibleSpace, Self.navigationItem, Self.warningItem, Self.cancelEnrollmentItem]
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.flexibleSpace]
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        let item = NSToolbarItem(itemIdentifier: id)
        switch id {
        case Self.accountsItem: item.view = webAccountButton; item.label = "网页账号"
        case Self.accountSessionItem:
            item.label = "账号Session"
            let button = NSButton(title: item.label, target: self, action: #selector(openAccountSession))
            button.bezelStyle = .rounded
            item.view = button
            item.menuFormRepresentation = NSMenuItem(title: item.label, action: #selector(openAccountSession), keyEquivalent: "")
            item.menuFormRepresentation?.target = self
            item.visibilityPriority = .high
        case Self.authenticatorItem: return makeAuthenticatorItem()
        case Self.scanQRItem:
            item.label = "扫描验证器二维码"
            item.toolTip = "扫描当前安全设置中的验证器二维码"
            item.image = NSImage(systemSymbolName: "qrcode.viewfinder", accessibilityDescription: item.label)
            item.target = self
            item.action = #selector(scanWebQRCode)
            item.autovalidates = false
        case Self.copyEmailItem:
            item.label = "复制账号邮箱"
            item.target = self
            item.action = #selector(copyWebAccountEmail)
            item.autovalidates = false
        case Self.cancelEnrollmentItem: return enrollmentCancelItem()
        case Self.navigationItem:
            item.view = currentProfile.flatMap { profiles[$0]?.main.navigationControls }
            item.label = "网页导航"
            item.visibilityPriority = .high
        case Self.warningItem:
            item.view = warning
            item.label = "网页版登录提醒"
            item.visibilityPriority = .high
        default: return nil
        }
        return item
    }

    private func setToolbarItem(_ id: NSToolbarItem.Identifier, visible: Bool, at index: Int) {
        if let existing = toolbar.items.firstIndex(where: { $0.itemIdentifier == id }) {
            if !visible { toolbar.removeItem(at: existing) }
        } else if visible {
            toolbar.insertItem(withItemIdentifier: id, at: min(index, toolbar.items.count))
        }
    }

    private func sizeWarning() {
        warning.imagePosition = regularPage == .website && window.frame.width < 820 ? .imageOnly : .imageLeading
    }

    func windowDidResize(_ notification: Notification) {
        sizeWarning()
        window.contentView?.layoutSubtreeIfNeeded()
    }

    private func updateWindowTitle() {
        if let emailFeedbackProfile, showsAuthorization || visiblePage != .website || currentProfile != emailFeedbackProfile {
            clearEmailFeedback()
        }
        let page = visiblePage
        if navigation.page != page { navigation.page = page }
        let title: String
        if showsAuthorization {
            title = enrollment == nil ? "账号授权" : "添加账号"
        } else {
            title = page == .website ? "ChatGPT 网页版" : page.rawValue
        }
        window.title = "Switchly · " + title
        window.titleVisibility = page == .website ? .hidden : .visible
    }

    private func updateToolbar() {
        otpFill.refresh()
        updateWindowTitle()
        if showsAuthorization, let pane = authorization {
            if enrollment != nil { updateEnrollmentToolbar(for: pane) }
            pane.toolbar.items.first { $0.itemIdentifier == Self.authenticatorItem }?.isEnabled = toolbarAuthenticatorAccount != nil
            return
        }
        setToolbarItem(Self.cancelEnrollmentItem, visible: false, at: 0)
        webAccountButton.isEnabled = true
        setToolbarItem(Self.accountsItem, visible: regularPage == .website && !accounts.isEmpty, at: 0)
        setToolbarItem(Self.copyEmailItem, visible: regularPage == .website && selectedWebEntry != nil, at: 1)
        setToolbarItem(Self.accountSessionItem, visible: selectedWebsitePage != nil, at: 2)
        setToolbarItem(Self.authenticatorItem, visible: toolbarAuthenticatorAccount != nil, at: 3)
        setToolbarItem(Self.scanQRItem, visible: selectedWebEntry.flatMap(qrPage(for:)) != nil, at: 4)
        updateCopyEmailItem()
        let chooser = webAccountButton
        chooser.removeAllItems()
        for entry in accounts {
            let title = label(for: entry) + (entry.current ? " · 当前登录" : "")
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            if let icon = entry.photo.flatMap(NSImage.init(data:)) ?? entry.badge?.image(size: 16) {
                icon.size = NSSize(width: 16, height: 16)
                item.image = icon
            }
            item.representedObject = entry.id
            chooser.menu?.addItem(item)
        }
        if !accounts.isEmpty { chooser.menu?.addItem(.separator()) }
        let addAccount = NSMenuItem(title: "添加账号…", action: nil, keyEquivalent: "")
        addAccount.identifier = Self.addAccountMenuItem
        addAccount.image = NSImage(systemSymbolName: "plus", accessibilityDescription: nil)
        chooser.menu?.addItem(addAccount)
        if let id = selectedWebEntry?.id, let index = chooser.itemArray.firstIndex(where: { ($0.representedObject as? Int) == id }) {
            chooser.selectItem(at: index)
        } else { chooser.select(nil) }
        chooser.toolTip = selectedWebEntry?.current == true ? "网页账号 · 当前本机登录账号" : "网页账号"
        let relevant = accounts.filter { entry in
            switch regularPage {
            case .statistics: return selection.account == nil || selection.account == entry.id
            case .website: return currentProfile != nil && entry.profile == currentProfile
            case .settings, .verifier: return false
            }
        }
        let affected = relevant.filter { status(of: $0).requiresLogin }
        let navigationIndex = toolbar.items.firstIndex { $0.itemIdentifier == .flexibleSpace }.map { $0 + 1 } ?? toolbar.items.count
        setToolbarItem(Self.navigationItem, visible: regularPage == .website && currentProfile != nil, at: navigationIndex)
        if regularPage == .website, let currentProfile, let page = profiles[currentProfile]?.main,
           let item = toolbar.items.first(where: { $0.itemIdentifier == Self.navigationItem }), item.view !== page.navigationControls {
            item.view = page.navigationControls
        }
        setToolbarItem(Self.warningItem, visible: !affected.isEmpty, at: toolbar.items.count)
        warning.removeAllItems()
        warning.isEnabled = authorization == nil
        guard let first = affected.first else { return }
        let title = affected.count == 1 ? status(of: first).label : "\(affected.count) 个网页版账号需登录"
        warning.addItem(withTitle: title)
        warning.item(at: 0)?.image = NSImage(systemSymbolName: "exclamationmark.circle", accessibilityDescription: nil)
        warning.toolTip = title
        sizeWarning()
        for entry in affected {
            let status = status(of: entry)
            let item = NSMenuItem(title: "\(label(for: entry)) · \(status.label)", action: #selector(resolve(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = entry.id
            warning.menu?.addItem(item)
        }
    }

    private var loginRequest: BrowserCommand {
        BrowserCommand(url: URL(string: "https://chatgpt.com/auth/login")!, title: "ChatGPT")
    }

    private var requestedLoginAccount: Int?

    @objc private func resolve(_ item: NSMenuItem) {
        guard let id = item.representedObject as? Int, let account = accounts.first(where: { $0.id == id }) else { return }
        openWebLogin(for: account)
    }

    private func openWebLogin(for account: WorkspaceAccountItem) {
        if let profile = account.profile, let page = profiles[profile] {
            showWeb(profile: profile)
            page.open(loginRequest)
        } else {
            requestedLoginAccount = account.id
            requestWebsite(for: account.id)
        }
    }

    private func reportVisibility() {
        let visible = !showsAuthorization && regularPage == .statistics && window.isVisible && !window.isMiniaturized && !NSApp.isHidden
        guard visible != reportedVisible else { return }
        reportedVisible = visible
        BrowserSession.write(WorkspaceReply(kind: "visibility", visible: visible))
        scheduleChecks()
    }

    private func stopChecks() {
        recheck?.cancel()
        recheck = nil
        webCheck?.cancel()
        webCheck = nil
        checkingProfile = nil
    }

    private func scheduleChecks() {
        recheck?.cancel()
        recheck = nil
        guard reportedVisible, !settingsModel.audit.running else { stopChecks(); return }
        let candidates = accounts.filter { $0.profile != nil }
        if let checkingProfile {
            if candidates.contains(where: { $0.profile == checkingProfile }) { return }
            stopChecks()
        }
        let cooldown: TimeInterval = 15 * 60
        let now = Date()
        for entry in candidates {
            guard let profile = entry.profile, (lastChecked[profile] ?? .distantPast).addingTimeInterval(cooldown) <= now else { continue }
            checkingProfile = profile
            let known = status(of: entry)
            let initial: WebSignInStatus = known == .unknown && entry.wasSignedIn ? .signedIn : known
            let check = BackgroundWebCheck(profile: profile, initial: initial) { [weak self] observed in
                guard let self, checkingProfile == profile else { return }
                webCheck = nil
                checkingProfile = nil
                lastChecked[profile] = .now
                if let observed, observed != .unknown, accounts.contains(where: { $0.profile == profile }) {
                    observedStatuses[profile] = observed
                    if let browser = profiles[profile] {
                        browser.lastStatus = observed
                        if observed == .signedIn { browser.hadLogin = true }
                    }
                    BrowserSession.write(WorkspaceReply(kind: "status", profile: profile, status: observed))
                    updateToolbar()
                }
                scheduleChecks()
            }
            check.onPortrait = { [weak self] portrait in
                guard self?.accounts.contains(where: { $0.profile == profile }) == true else { return }
                BrowserSession.write(WorkspaceReply(kind: "avatar", profile: profile, email: portrait.email,
                                                    avatar: portrait.photo, badge: portrait.badge))
            }
            webCheck = check
            check.start()
            return
        }
        if let due = candidates.compactMap({ $0.profile.flatMap { lastChecked[$0] } }).min() {
            recheck = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(max(1, due.addingTimeInterval(cooldown).timeIntervalSinceNow))) }
                catch { return }
                self?.scheduleChecks()
            }
        }
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        otpFill.refresh()
        if regularPage == .settings { BrowserSession.write(WorkspaceReply(kind: "refreshLoginItem")) }
    }
    func applicationDidResignActive(_ notification: Notification) {
        otpFill.stop()
        verifier.collapse()
    }
    func applicationDidHide(_ notification: Notification) {
        verifier.collapse()
        closeAuthenticator()
        reportVisibility()
    }
    func applicationDidUnhide(_ notification: Notification) { reportVisibility() }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        present()
        return false
    }

    func windowDidMiniaturize(_ notification: Notification) {
        verifier.collapse()
        closeAuthenticator()
        enrollment?.browser.main.setActive(false)
        if let currentProfile { profiles[currentProfile]?.main.setActive(false) }
        reportVisibility()
    }

    func windowDidDeminiaturize(_ notification: Notification) {
        if showsAuthorization, let enrollment, authorization === enrollment { enrollment.browser.main.setActive(true) }
        if !showsAuthorization, regularPage == .website, let currentProfile { profiles[currentProfile]?.main.setActive(true) }
        reportVisibility()
    }

    func windowWillClose(_ notification: Notification) {
        settingsModel.audit.activityChanged = nil
        settingsModel.audit.stop()
        otpFill.stop()
        verifier.collapse()
        closeAuthenticator()
        codeClipboard.clear()
        NSApp.setActivationPolicy(.accessory)
        cancelAuthorization(restore: false)
        stopChecks()
        if reportedVisible { BrowserSession.write(WorkspaceReply(kind: "visibility", visible: false)) }
        for browser in profiles.values { browser.main.setActive(false); browser.closePopups() }
        NSApp.terminate(nil)
    }

    func applicationWillTerminate(_ notification: Notification) {
        settingsModel.audit.activityChanged = nil
        settingsModel.audit.stop()
        verifier.collapse()
        codeClipboard.clear()
    }
}
