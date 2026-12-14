import Foundation

extension ActivityIndicator {
    static func resolve(_ tasks: DesktopActivity, accounts: [PanelSlot], current: Int?,
                        switching: Bool, now: Date = .now) -> Self {
        let active = accounts.first { $0.id == current }
        let expired = accounts.filter(\.authorizationExpired).count
        let reminders = accounts.filter { $0.subscriptionReminder(on: now) != nil }.count
        let web = accounts.filter { $0.webStatus.requiresLogin }.count
        if tasks.waiting > 0 {
            return Self(kind: .waiting, title: "待处理", count: tasks.waiting, waiting: tasks.waiting, running: tasks.running)
        }
        if tasks.running > 0 {
            let kind: Kind = tasks.executing > 0 ? .working : tasks.thinking > 0 ? .thinking : .reconnecting
            return Self(kind: kind, title: kind == .working ? "执行中" : kind == .thinking ? "思考中" : "重连中",
                        count: tasks.running, running: tasks.running)
        }
        if switching { return Self(kind: .switching, title: "切换中") }
        if active?.authorizationExpired == true { return Self(kind: .authorization, title: "授权失效", count: expired) }
        if active?.state == .exhausted { return Self(kind: .quota, title: "额度用尽") }
        if active == nil { return Self(kind: .login, title: "未登录") }
        if expired > 0 { return Self(kind: .authorization, title: "授权失效", count: expired) }
        if reminders > 0 { return Self(kind: .billing, title: "订阅提醒", count: reminders) }
        if web > 0 { return Self(kind: .login, title: "网页登录", count: web) }
        return Self(kind: .idle, title: "空闲")
    }
}

extension PanelSlot {
    func overviewRow(current: Bool, name: String, preferences: WorkspaceSettingsPreferences, now: Date) -> DashboardOverview.Account {
        func window(_ value: PanelQuota) -> DashboardOverview.Window {
            .init(label: value.window, remaining: value.remaining, reset: value.reset)
        }
        let period = QuotaPeriod(rawValue: preferences.quotaPeriod) ?? .automatic
        let credits = resetCreditsReadAt.map { now.timeIntervalSince($0) <= 300 } == true ? resetCredits : nil
        return .init(id: id, name: name, plan: preferences.showAccountPlan ? planLabel : "",
                     badge: preferences.hideAccountAddresses ? nil : webAvatarBadge,
                     current: current, expired: authorizationExpired,
                     subtitle: authorizationExpired ? "授权失效" : subtitle,
                     quota: quota(for: period).map(window), windows: [primary, secondary].compactMap { $0.map(window) },
                     day: subscriptionDay, dayTitle: subscriptionTitle(on: now), reminder: subscriptionReminder(on: now),
                     pending: subscriptionPending, credits: credits?.count(at: now), nextExpiry: credits?.nextExpiry(after: now),
                     updated: updatedAt, billingMessage: subscriptionPending ? billingState.message : nil)
    }
}

extension UsageDashboard {
    func overview(model: AppModel, preferences: WorkspaceSettingsPreferences, now: Date = .now) -> DashboardOverview {
        let slots = model.slots
        let groups = Dictionary(grouping: slots) { $0.displayName(hideAddress: preferences.hideAccountAddresses) }
        let order = preferences.currentAccountFirst ? slots.filter { $0.id == model.currentSlot } + slots.filter { $0.id != model.currentSlot } : slots
        let rows = order.map { slot in
            let base = slot.displayName(hideAddress: preferences.hideAccountAddresses)
            let name = (groups[base]?.count ?? 0) > 1 ? base + " · 账号 " + slot.number : base
            return slot.overviewRow(current: slot.id == model.currentSlot, name: name, preferences: preferences, now: now)
        }
        let period = QuotaPeriod(rawValue: preferences.quotaPeriod) ?? .automatic
        let windows = Set(rows.compactMap { $0.quota?.label })
        let title = period != .automatic ? period.title + "剩余" : windows.count == 1 ? (windows.first ?? "") + "剩余" : "额度剩余"
        return DashboardOverview(accounts: rows, status: .resolve(activity, accounts: slots, current: model.currentSlot,
                                                                  switching: model.isSwitching, now: now),
                                 rate: speed?.latestRate(now: now), estimated: speed?.mostRecent?.estimating == true,
                                 refreshing: model.refreshing, busy: model.busy,
                                 showAvatars: preferences.showAccountAvatars, showReset: preferences.showResetTime,
                                 showExpiry: preferences.showExpiryDate, quotaTitle: title)
    }
}
