import AppKit
import Combine
import SwiftUI

@MainActor
final class GPT20XDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    private let model = AppModel()
    private let panel = NSPopover()
    private var item: NSStatusItem?
    private var subscriptions = Set<AnyCancellable>()
    private var avatarTask: Task<Void, Never>?
    private var statusSpeedTask: Task<Void, Never>?
    private var statusSummary = ""
    private var speedView: StatusSpeedView?
    private var deferredQuit: AnyCancellable?
    private var displayedAccount: PanelSlot?
    private var displayedURL: URL?
    private var displayedPhoto: NSImage?
    private var infoView: StatusInfoView?
    private var webAlerts = 0
    private var expiryAlerts = 0
    private var renderedAlert = false
    private lazy var anchor = StatusPopoverAnchor(panel: panel) { [weak self] in self?.item?.button }
    private lazy var workspaceWindow = AccountWorkspaceWindow(model: model)

    func applicationDidFinishLaunching(_ notification: Notification) {
        let launchedAtLogin = LoginItemController.launchedAtLogin(NSAppleEventManager.shared().currentAppleEvent)
        model.prepareWebStatusesForThisMac()
        DockShortcuts.repairInstalledLinks()
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        self.item = item
        if let button = item.button {
            button.image = AccountAvatars.shared.statusIcon(for: nil)
            button.imagePosition = .imageOnly
            button.target = self
            button.action = #selector(togglePanel)
            button.toolTip = "Switchly · 账号切换"
            button.setAccessibilityLabel("Switchly 账号切换")
        }
        panel.behavior = .transient
        panel.delegate = self
        panel.animates = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        model.authorizationWindow = workspaceWindow
        workspaceWindow.loginItem.prepareAtLaunch()
        model.presentWebsite = { [weak self] profile, id, url, afterAuthorization in
            guard let self else { return }
            try workspaceWindow.showWebsite(profile: profile, account: id, url: url, afterAuthorization: afterAuthorization)
            panel.performClose(nil)
        }
        let controller = NSHostingController(rootView: SwitchPanel(model: model, updater: model.updater, showUsage: { [weak self] in
            guard let self else { return }
            do {
                try workspaceWindow.showStats()
                panel.performClose(nil)
            } catch { model.workspaceFailed() }
        }, showSettings: { [weak self] in
            guard let self else { return }
            do {
                try workspaceWindow.showSettings()
                panel.performClose(nil)
            } catch { model.workspaceFailed() }
        }))
        controller.sizingOptions = [.preferredContentSize]
        panel.contentViewController = controller
        model.$slots.combineLatest(model.$currentSlot)
            .receive(on: RunLoop.main).sink { [weak self] slots, current in
                self?.displayedAccount = slots.first { $0.id == current }
                self?.expiryAlerts = slots.filter { $0.subscriptionReminder(on: .now) != nil }.count
                self?.webAlerts = slots.filter { $0.webStatus.requiresLogin }.count
                self?.updateStatusItem()
            }.store(in: &subscriptions)
        model.makeUsageDashboard().$activity.combineLatest(model.$isSwitching)
            .receive(on: RunLoop.main).sink { [weak self] _, _ in
                if StatusBarContent.read(from: .standard) == .activity { self?.updateStatusItem() }
            }.store(in: &subscriptions)
        NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)
            .receive(on: RunLoop.main).sink { [weak self] _ in
                self?.updateStatusItem()
                self?.workspaceWindow.restoreMissingPortraits()
            }
            .store(in: &subscriptions)
        NotificationCenter.default.publisher(for: .NSCalendarDayChanged)
            .merge(with: NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange))
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.model.systemDidWake(); self?.refreshExpiryReminders() }
            .store(in: &subscriptions)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(didWake),
                                                          name: NSWorkspace.didWakeNotification, object: nil)
        model.startMonitoring()
        model.remote.restore()
        model.updater.scheduleChecks()
        workspaceWindow.restoreMissingPortraits()
        // AppKit attaches the status button to its window after finishing launch.
        DispatchQueue.main.async { [weak self] in
            guard !launchedAtLogin else { return }
            self?.openPanel()
            self?.workspaceWindow.requestInitialAccess()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        anchor.stop()
        model.makeUsageDashboard().showMenuStatus(false)
        avatarTask?.cancel()
        statusSpeedTask?.cancel()
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        model.stopMonitoring()
        model.remote.shutdown()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if model.updater.state.installing { return .terminateCancel }
        if model.busy && (!model.isSwitching || model.waitingForTask) { model.cancelOperation() }
        guard model.busy || model.pendingWebReleases > 0 else { return .terminateNow }
        if deferredQuit == nil {
            deferredQuit = model.$busy.combineLatest(model.$pendingWebReleases)
                .filter { !$0 && $1 == 0 }.first().receive(on: RunLoop.main)
                .sink { _ in sender.reply(toApplicationShouldTerminate: true) }
        }
        return .terminateLater
    }

    @objc private func didWake() { model.systemDidWake(); refreshExpiryReminders() }

    private func refreshExpiryReminders() {
        expiryAlerts = model.slots.filter { $0.subscriptionReminder(on: .now) != nil }.count
        updateStatusItem()
    }

    private func updateStatusItem() {
        guard let item, let button = item.button else { return }
        let settings = WorkspaceSettingsPreferences(defaults: .standard)
        let dashboard = model.makeUsageDashboard()
        let mode = settings.statusBarContent
        dashboard.showMenuStatus(mode == .activity)
        let accountName = displayedAccount?.displayName(hideAddress: settings.hideAccountAddresses)
        var title = accountName.map { "Switchly · 当前账号 " + $0 } ?? "Switchly · 账号切换"
        let expired = model.slots.filter(\.authorizationExpired).count
        let alert = webAlerts > 0 || expiryAlerts > 0 || expired > 0
        if expired > 0 { title += " · \(expired) 个账号授权失效" }
        if expiryAlerts > 0 { title += " · \(expiryAlerts) 个账号有订阅提醒" }
        if webAlerts > 0 { title += " · \(webAlerts) 个账号需处理网页登录" }
        if mode != .account {
            avatarTask?.cancel()
            displayedURL = nil
            displayedPhoto = nil
        }
        if mode == .speed {
            infoView?.removeFromSuperview()
            infoView = nil
            showStatusSpeed(item, button: button, title: title, alert: alert)
            return
        }
        statusSpeedTask?.cancel()
        statusSpeedTask = nil
        speedView?.removeFromSuperview()
        speedView = nil
        let badge: StatusInfoBadge
        if mode == .activity {
            let status = ActivityIndicator.resolve(dashboard.activity, accounts: model.slots,
                                                   current: model.currentSlot, switching: model.isSwitching)
            title += " · " + status.title
            if status.running + status.waiting > 0 { title += " · " + status.caption }
            badge = StatusInfoBadge(content: .activity(status))
        } else {
            let period = QuotaPeriod(rawValue: settings.quotaPeriod) ?? .automatic
            let quota = displayedAccount?.authorizationExpired == true ? nil : displayedAccount?.quota(for: period)
            if let quota { title += " · \(quota.window)剩余 \(quota.remaining)%" }
            else if displayedAccount != nil { title += " · 暂无额度数据" }
            let showPhoto = settings.showAccountAvatars && !settings.hideAccountAddresses
            let url = showPhoto ? displayedAccount?.avatarURL : nil
            if displayedURL != url {
                avatarTask?.cancel()
                displayedURL = url
                displayedPhoto = AccountAvatars.shared.cachedImage(for: url)
                if let url, displayedPhoto == nil {
                    avatarTask = Task { [weak self] in
                        let image = await AccountAvatars.shared.image(for: url)
                        guard !Task.isCancelled, let self, displayedURL == url else { return }
                        displayedPhoto = image
                        if image == nil { displayedURL = nil }
                        else { updateStatusItem() }
                    }
                }
            }
            let photo = displayedPhoto ?? (showPhoto ? displayedAccount?.webAvatarBadge?.image(size: 19) : nil)
            let icon = AccountAvatars.shared.statusIcon(for: photo, webAlert: alert)
            badge = StatusInfoBadge(content: .account(icon, quota?.remaining))
        }
        if let infoView {
            infoView.rootView = badge
        } else {
            button.image = nil
            button.title = ""
            button.imagePosition = .noImage
            let view = StatusInfoView(rootView: badge)
            view.sizingOptions = []
            view.autoresizingMask = [.width, .height]
            view.frame = button.bounds
            button.addSubview(view)
            infoView = view
        }
        if item.length != badge.width { item.length = badge.width }
        button.toolTip = title
        button.setAccessibilityLabel(title)
    }

    private func showStatusSpeed(_ item: NSStatusItem, button: NSStatusBarButton, title: String, alert: Bool) {
        statusSummary = title
        let dashboard = model.makeUsageDashboard()
        renderedAlert = alert
        if speedView == nil {
            button.image = nil
            button.title = ""
            button.imagePosition = .noImage
            let view = StatusSpeedView(rootView: StatusSpeedBadge(alert: alert))
            view.sizingOptions = []
            view.autoresizingMask = [.width, .height]
            view.frame = button.bounds
            button.addSubview(view)
            speedView = view
        }
        let width = StatusSpeedBadge(alert: alert).width
        if item.length != width { item.length = width }
        displaySpeed(StatusBarSpeed(dashboard.speed))
        guard statusSpeedTask == nil else { return }
        statusSpeedTask = Task { [weak self, model] in
            while !Task.isCancelled {
                let report: GenerationSpeed?
                if model.panelVisible || dashboard.samplingSpeedOnMac {
                    report = dashboard.speed
                } else {
                    report = await dashboard.sampleSpeed()
                }
                guard !Task.isCancelled else { return }
                let reading = StatusBarSpeed(report)
                self?.displaySpeed(reading)
                try? await Task.sleep(for: reading.sampleInterval)
            }
        }
    }

    private func displaySpeed(_ reading: StatusBarSpeed) {
        guard let button = item?.button else { return }
        if let speedView, speedView.rootView.history.reading != reading || speedView.rootView.alert != renderedAlert {
            var badge = speedView.rootView
            badge.alert = renderedAlert
            badge.history.accept(reading)
            speedView.rootView = badge
        }
        let title = statusSummary + " · " + reading.description
        if button.toolTip != title {
            button.toolTip = title
            button.setAccessibilityLabel(title)
        }
    }

    func popoverDidClose(_ notification: Notification) {
        anchor.stop()
        model.panelClosed()
    }

    @objc private func togglePanel() {
        if panel.isShown { panel.performClose(nil) } else { openPanel() }
    }

    @objc private func openPanel() {
        guard item?.button?.window != nil else { return }
        NSApp.activate(ignoringOtherApps: true)
        anchor.show()
        panel.contentViewController?.view.window?.makeKey()
        model.panelOpened()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        openPanel()
        return true
    }
}

@main
enum GPT20XMain {
    @MainActor static func main() {
        let application = NSApplication.shared
        application.setActivationPolicy(.accessory)
        let delegate = GPT20XDelegate()
        application.delegate = delegate
        withExtendedLifetime(delegate) { application.run() }
    }
}
