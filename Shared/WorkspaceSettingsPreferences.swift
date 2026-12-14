import Foundation

enum QuotaPeriod: String, CaseIterable, Sendable {
    case automatic, fiveHours, week, month

    var title: String {
        switch self {
        case .automatic: "自动"
        case .fiveHours: "5 小时"
        case .week: "7 天"
        case .month: "月度"
        }
    }

    func matches(_ minutes: Int?) -> Bool {
        switch self {
        case .automatic: true
        case .fiveHours: minutes == 5 * 60
        case .week: minutes == 7 * 1440
        case .month: (28 * 1440...31 * 1440).contains(minutes ?? 0)
        }
    }
}

enum WorkspaceSettingChange: Codable, Sendable {
    case showStatusBarSpeed(Bool)
    case quotaPeriod(String)
    case showResetTime(Bool)
    case showExpiryDate(Bool)
    case currentAccountFirst(Bool)
    case showAccountAvatars(Bool)
    case showAccountPlan(Bool)
    case hideAccountAddresses(Bool)
    case switchOnQuotaStop(Bool)
    case resumeAfterSwitch(Bool)
    case automaticallyCheckUpdates(Bool)
}

struct WorkspaceSettingsPreferences: Codable, Equatable, Sendable {
    var showStatusBarSpeed = false
    var quotaPeriod = QuotaPeriod.automatic.rawValue
    var showResetTime = true
    var showExpiryDate = true
    var currentAccountFirst = false
    var showAccountAvatars = true
    var showAccountPlan = true
    var hideAccountAddresses = false
    var switchOnQuotaStop = false
    var resumeAfterSwitch = false
    var automaticallyCheckUpdates = true

    init() {}

    init(defaults: UserDefaults) {
        showStatusBarSpeed = defaults.bool(forKey: "showStatusBarSpeed")
        if let raw = defaults.string(forKey: "quotaPeriod"), let period = QuotaPeriod(rawValue: raw) {
            quotaPeriod = period.rawValue
        }
        showResetTime = defaults.object(forKey: "showResetTime") as? Bool ?? showResetTime
        showExpiryDate = defaults.object(forKey: "showExpiryDate") as? Bool ?? showExpiryDate
        currentAccountFirst = defaults.object(forKey: "currentAccountFirst") as? Bool ?? currentAccountFirst
        showAccountAvatars = defaults.object(forKey: "showAccountAvatars") as? Bool ?? showAccountAvatars
        showAccountPlan = defaults.object(forKey: "showAccountPlan") as? Bool ?? showAccountPlan
        hideAccountAddresses = defaults.object(forKey: "hideAccountAddresses") as? Bool ?? hideAccountAddresses
        switchOnQuotaStop = defaults.bool(forKey: "switchOnQuotaStop")
        resumeAfterSwitch = defaults.bool(forKey: "resumeAfterSwitch")
        automaticallyCheckUpdates = defaults.object(forKey: "automaticallyCheckUpdates") as? Bool ?? automaticallyCheckUpdates
    }

    @discardableResult
    mutating func apply(_ change: WorkspaceSettingChange, savingTo defaults: UserDefaults? = nil) -> Bool {
        func set<T: Equatable>(_ field: inout T, _ value: T, _ key: String) -> Bool {
            guard field != value else { return false }
            field = value
            defaults?.set(value, forKey: key)
            return true
        }
        switch change {
        case .showStatusBarSpeed(let value): return set(&showStatusBarSpeed, value, "showStatusBarSpeed")
        case .quotaPeriod(let value):
            guard QuotaPeriod(rawValue: value) != nil else { return false }
            return set(&quotaPeriod, value, "quotaPeriod")
        case .showResetTime(let value): return set(&showResetTime, value, "showResetTime")
        case .showExpiryDate(let value): return set(&showExpiryDate, value, "showExpiryDate")
        case .currentAccountFirst(let value): return set(&currentAccountFirst, value, "currentAccountFirst")
        case .showAccountAvatars(let value): return set(&showAccountAvatars, value, "showAccountAvatars")
        case .showAccountPlan(let value): return set(&showAccountPlan, value, "showAccountPlan")
        case .hideAccountAddresses(let value): return set(&hideAccountAddresses, value, "hideAccountAddresses")
        case .switchOnQuotaStop(let value): return set(&switchOnQuotaStop, value, "switchOnQuotaStop")
        case .resumeAfterSwitch(let value): return set(&resumeAfterSwitch, value, "resumeAfterSwitch")
        case .automaticallyCheckUpdates(let value): return set(&automaticallyCheckUpdates, value, "automaticallyCheckUpdates")
        }
    }
}
