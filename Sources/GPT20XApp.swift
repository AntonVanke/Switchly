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
    private var deferredQuit: AnyCancellable?
    private var displayedAccount: PanelSlot?
    private var displayedURL: URL?
    private var displayedPhoto: NSImage?
    private var displayedBadge: WebAvatarBadge?
    private var webAlerts = 0
    private var expiryAlerts = 0
    private var renderedAlert = false
    private lazy var anchor = StatusPopoverAnchor(panel: panel) { [weak self] in self?.item?.button }
    private lazy var workspaceWindow = AccountWorkspaceWindow(model: model)

    func applicationDidFinishLaunching(_ notification: Notification) {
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
        model.$slots.combineLatest(model.$currentSlot).sink { [weak self] slots, current in
            self?.displayedAccount = slots.first { $0.id == current }
            self?.expiryAlerts = slots.filter { $0.subscriptionReminder(on: .now) != nil }.count
            self?.webAlerts = slots.filter { $0.webStatus.requiresLogin }.count
            self?.updateStatusItem()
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
            self?.openPanel()
            self?.workspaceWindow.requestInitialAccess()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        anchor.stop()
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
        let hidden = UserDefaults.standard.bool(forKey: "hideAccountAddresses")
        let accountName = displayedAccount?.displayName(hideAddress: hidden)
        var title = accountName.map { "Switchly · 当前账号 " + $0 } ?? "Switchly · 账号切换"
        let alert = webAlerts > 0 || expiryAlerts > 0
        if expiryAlerts > 0 { title += " · \(expiryAlerts) 个账号有订阅提醒" }
        if webAlerts > 0 { title += " · \(webAlerts) 个账号需处理网页登录" }
        if UserDefaults.standard.bool(forKey: "showStatusBarSpeed") {
            showStatusSpeed(item, button: button, title: title, alert: alert)
            return
        }
        let restoringIcon = statusSpeedTask != nil
        if restoringIcon {
            statusSpeedTask?.cancel()
            statusSpeedTask = nil
            item.length = NSStatusItem.squareLength
            button.title = ""
            button.imagePosition = .imageOnly
        }
        button.toolTip = title
        button.setAccessibilityLabel(title)
        let url = hidden ? nil : displayedAccount?.avatarURL
        let badge = hidden ? nil : displayedAccount?.webAvatarBadge
        let changedURL = displayedURL != url
        guard restoringIcon || changedURL || renderedAlert != alert || displayedBadge != badge else { return }
        renderedAlert = alert
        displayedBadge = badge
        if changedURL {
            avatarTask?.cancel()
            displayedURL = url
            displayedPhoto = AccountAvatars.shared.cachedImage(for: url)
        }
        button.image = AccountAvatars.shared.statusIcon(for: displayedPhoto ?? badge?.image(size: 19), webAlert: alert)
        guard changedURL, let url else { return }
        avatarTask = Task {
            let image = await AccountAvatars.shared.image(for: url)
            guard !Task.isCancelled else { return }
            displayedPhoto = image
            button.image = AccountAvatars.shared.statusIcon(for: image ?? displayedBadge?.image(size: 19), webAlert: webAlerts > 0 || expiryAlerts > 0)
            if image == nil { displayedURL = nil } // A future account refresh can retry after the image cache's backoff.
        }
    }

    private func showStatusSpeed(_ item: NSStatusItem, button: NSStatusBarButton, title: String, alert: Bool) {
        statusSummary = title
        let dashboard = model.makeUsageDashboard()
        if statusSpeedTask == nil || renderedAlert != alert {
            renderedAlert = alert
            let font = NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .medium)
            button.font = font
            button.image = alert ? NSImage(systemSymbolName: "exclamationmark.circle.fill", accessibilityDescription: "账号提醒") : nil
            button.imagePosition = alert ? .imageLeading : .noImage
            // Reserve three digits and a decimal so each sample leaves adjacent items in place.
            let width = ("≈000.0 t/s" as NSString).size(withAttributes: [.font: font]).width
            item.length = ceil(width) + 14 + (alert ? NSStatusBar.system.thickness : 0)
        }
        displaySpeed(StatusBarSpeed(dashboard.speed))
        guard statusSpeedTask == nil else { return }
        avatarTask?.cancel()
        displayedURL = nil
        displayedPhoto = nil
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
        if button.title != reading.title { button.title = reading.title }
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
