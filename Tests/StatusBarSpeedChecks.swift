import Foundation

@main
enum StatusBarSpeedChecks {
    static func main() throws {
        let suite = "SwitchlyStatusBarChecks." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        var preferences = WorkspaceSettingsPreferences(defaults: defaults)
        precondition(!preferences.showStatusBarSpeed)
        let data = try JSONEncoder().encode(WorkspaceSettingChange.showStatusBarSpeed(true))
        let change = try JSONDecoder().decode(WorkspaceSettingChange.self, from: data)
        precondition(preferences.apply(change, savingTo: defaults))
        precondition(WorkspaceSettingsPreferences(defaults: defaults).showStatusBarSpeed)
        precondition(!preferences.apply(change, savingTo: defaults))
        precondition(preferences.apply(.showStatusBarSpeed(false), savingTo: defaults))
        precondition(!WorkspaceSettingsPreferences(defaults: defaults).showStatusBarSpeed)

        let now = Date(timeIntervalSince1970: 100)
        let estimated = GenerationSpeed.Model(id: "model", lastAt: 100_000, latest: 45.26, estimating: true)
        var report = GenerationSpeed(hourStart: 0, labels: [], indexing: false, models: [estimated])
        let reading = StatusBarSpeed(report, now: now)
        precondition(reading.title == "≈45.3 t/s" && reading.description.contains("45.3 Token/s"))
        precondition(reading.sampleInterval == report.sampleInterval)
        precondition(StatusBarSpeed(report, now: now.addingTimeInterval(12.1)) == StatusBarSpeed(nil))
        precondition(StatusBarSpeed(nil).title == "– t/s")
        report.generated = [.init(id: "model", lastAt: 100_000, latest: 105.32)]
        precondition(StatusBarSpeed(report, now: now).title == "105.3 t/s")
        report.generated = [.init(id: "model", lastAt: 100_000, latest: 1_700)]
        precondition(StatusBarSpeed(report, now: now).title == "1.7k t/s")
    }
}
