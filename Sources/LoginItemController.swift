import AppKit
import ServiceManagement

@MainActor
protocol LoginItemService {
    var status: SMAppService.Status { get }
    func register() throws
    func unregister() throws
}

extension SMAppService: LoginItemService {}

@MainActor
final class LoginItemController {
    private static let initialSetup = "didConfigureLoginItem"
    private let service: any LoginItemService
    private let defaults: UserDefaults
    private let installed: Bool
    private let showSettings: () -> Void
    private(set) var state = LoginItemState(status: .unavailable)

    init(defaults: UserDefaults, service: any LoginItemService = SMAppService.mainApp,
         installed: Bool = LoginItemController.isInstalledApp(),
         showSettings: @escaping () -> Void = SMAppService.openSystemSettingsLoginItems) {
        self.defaults = defaults
        self.service = service
        self.installed = installed
        self.showSettings = showSettings
    }

    static func isInstalledApp(_ bundle: Bundle = .main) -> Bool {
        let app = bundle.bundleURL.resolvingSymlinksInPath()
        guard bundle.bundleIdentifier == "local.gpt20x.switcher", app.pathExtension == "app" else { return false }
        let folders = FileManager.default.urls(for: .applicationDirectory, in: [.localDomainMask, .userDomainMask])
        return folders.contains { app.path.hasPrefix($0.resolvingSymlinksInPath().path + "/") }
    }

    static func launchedAtLogin(_ event: NSAppleEventDescriptor?) -> Bool {
        guard let event, event.eventID == kAEOpenApplication else { return false }
        return event.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem ||
               event.paramDescriptor(forKeyword: keyAELaunchedAsLogInItem)?.booleanValue == true
    }

    func prepareAtLaunch() {
        refresh()
        // Only the first decision is local. macOS owns the setting after that.
        guard !defaults.bool(forKey: Self.initialSetup), state.status != .unavailable else { return }
        if state.status == .disabled { setEnabled(true) }
        else { defaults.set(true, forKey: Self.initialSetup) }
    }

    func refresh() {
        let status: LoginItemState.Status
        switch service.status {
        case .notRegistered: status = .disabled
        case .enabled: status = .enabled
        case .requiresApproval: status = .requiresApproval
        // Sonoma can report notFound until the installed main app registers for the first time.
        case .notFound: status = installed ? .disabled : .unavailable
        @unknown default: status = .unavailable
        }
        if state.status != status { state = LoginItemState(status: status) }
    }

    func openSettings() { showSettings() }

    func setEnabled(_ enabled: Bool) {
        refresh()
        defaults.set(true, forKey: Self.initialSetup)
        state.failure = nil
        switch (enabled, state.status) {
        case (true, .requiresApproval):
            openSettings()
            return
        case (true, .disabled), (false, .enabled), (false, .requiresApproval):
            break
        default: return
        }
        do {
            if enabled { try service.register() } else { try service.unregister() }
        } catch {
            let error = error as NSError
            NSLog("Switchly login item: %@ (%ld)", error.domain, error.code)
        }
        refresh()
        if enabled && state.status == .disabled {
            state.failure = "未能开启登录时自动启动，请重试或检查系统登录项。"
        } else if !enabled && (state.status == .enabled || state.status == .requiresApproval) {
            state.failure = "未能关闭登录时自动启动，请重试或检查系统登录项。"
        }
    }
}
