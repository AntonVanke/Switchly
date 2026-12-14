import AppKit
import ServiceManagement

@main
struct LoginItemChecks {
    private final class Preferences: UserDefaults {
        private var values: [String: Bool] = [:]
        override func bool(forKey key: String) -> Bool { values[key] ?? false }
        override func set(_ value: Bool, forKey key: String) { values[key] = value }
    }

    @MainActor private final class Service: LoginItemService {
        var status = SMAppService.Status.notRegistered
        var onRegistration = SMAppService.Status.enabled
        var fail = false
        var actions: [String] = []

        func register() throws {
            actions.append("register")
            if fail { throw CocoaError(.fileWriteNoPermission) }
            status = onRegistration
        }

        func unregister() throws {
            actions.append("unregister")
            if fail { throw CocoaError(.fileWriteNoPermission) }
            status = .notRegistered
        }

        func controller(_ defaults: Preferences, installed: Bool = false) -> LoginItemController {
            LoginItemController(defaults: defaults, service: self, installed: installed) { self.actions.append("settings") }
        }
    }

    @MainActor static func main() throws {
        let service = Service()
        let defaults = Preferences()
        let item = service.controller(defaults)
        item.prepareAtLaunch()
        precondition(item.state.status == .enabled && service.actions == ["register"])
        item.prepareAtLaunch()
        item.setEnabled(true)
        item.setEnabled(false)
        item.setEnabled(false)
        let reopened = service.controller(defaults)
        reopened.prepareAtLaunch()
        precondition(reopened.state.status == .disabled && service.actions == ["register", "unregister"])
        reopened.setEnabled(true)
        precondition(reopened.state.status == .enabled)

        for initial in [SMAppService.Status.enabled, .requiresApproval] {
            let existing = Service()
            existing.status = initial
            let preferences = Preferences()
            let instance = existing.controller(preferences)
            instance.prepareAtLaunch()
            precondition(existing.actions.isEmpty)
            existing.status = .notRegistered
            existing.controller(preferences).prepareAtLaunch()
            precondition(existing.actions.isEmpty)
        }

        let approval = Service()
        approval.onRegistration = .requiresApproval
        let pending = approval.controller(Preferences())
        pending.prepareAtLaunch()
        precondition(pending.state.status == .requiresApproval && pending.state.message != nil)
        pending.setEnabled(true)
        precondition(approval.actions == ["register","settings"])
        approval.status = .enabled
        pending.refresh()
        precondition(pending.state.status == .enabled && pending.state.message == nil)
        approval.status = .requiresApproval
        pending.refresh()
        pending.setEnabled(false)
        precondition(pending.state.status == .disabled && approval.actions.last == "unregister")

        let unavailable = Service()
        unavailable.status = .notFound
        let missing = unavailable.controller(Preferences())
        missing.prepareAtLaunch()
        precondition(missing.state.status == .unavailable && missing.state.message != nil && unavailable.actions.isEmpty)

        precondition(!LoginItemController.isInstalledApp())
        let fresh = Service()
        let newMac = Preferences()
        fresh.status = .notFound
        fresh.controller(newMac).prepareAtLaunch()
        let installed = fresh.controller(newMac, installed: true)
        installed.prepareAtLaunch()
        precondition(installed.state.status == .enabled && fresh.actions == ["register"])
        installed.setEnabled(false)
        fresh.status = .notFound
        let restarted = fresh.controller(newMac, installed: true)
        restarted.prepareAtLaunch()
        precondition(restarted.state.status == .disabled && fresh.actions == ["register", "unregister"])
        fresh.fail = true
        restarted.setEnabled(true)
        precondition(restarted.state.failure != nil && fresh.actions.last == "register")

        let denied = Service()
        denied.fail = true
        let attempted = Preferences()
        let failure = denied.controller(attempted)
        failure.prepareAtLaunch()
        precondition(failure.state.status == .disabled && failure.state.failure != nil)
        failure.refresh()
        precondition(failure.state.failure != nil)
        denied.controller(attempted).prepareAtLaunch()
        precondition(denied.actions == ["register"])
        denied.fail = false
        failure.setEnabled(true)
        precondition(failure.state.status == .enabled && failure.state.failure == nil)
        denied.fail = true
        failure.setEnabled(false)
        precondition(failure.state.status == .enabled && failure.state.failure != nil)
        let data = try JSONEncoder().encode(failure.state)
        let snapshot = try JSONDecoder().decode(LoginItemState.self, from: data)
        precondition(snapshot == failure.state)

        let event = NSAppleEventDescriptor(eventClass: kCoreEventClass, eventID: kAEOpenApplication,
                                           targetDescriptor: nil, returnID: -1, transactionID: 0)
        precondition(!LoginItemController.launchedAtLogin(nil) && !LoginItemController.launchedAtLogin(event))
        event.setParam(NSAppleEventDescriptor(enumCode: keyAELaunchedAsLogInItem), forKeyword: keyAEPropData)
        precondition(LoginItemController.launchedAtLogin(event))
        print("Login item checks passed with an in-memory service and preferences")
    }
}
