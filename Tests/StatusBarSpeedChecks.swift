import Foundation

@main
enum StatusBarSpeedChecks {
    static func main() throws {
        let suite = "SwitchlyStatusBarChecks." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        var preferences = WorkspaceSettingsPreferences(defaults: defaults)
        precondition(preferences.statusBarContent == .account)
        let data = try JSONEncoder().encode(WorkspaceSettingChange.statusBarContent(.speed))
        let change = try JSONDecoder().decode(WorkspaceSettingChange.self, from: data)
        precondition(preferences.apply(change, savingTo: defaults))
        precondition(WorkspaceSettingsPreferences(defaults: defaults).statusBarContent == .speed)
        precondition(!preferences.apply(change, savingTo: defaults))
        precondition(preferences.apply(.statusBarContent(.account), savingTo: defaults))
        precondition(WorkspaceSettingsPreferences(defaults: defaults).statusBarContent == .account)

        precondition(preferences.apply(.statusBarContent(.activity), savingTo: defaults))
        precondition(StatusBarContent.read(from: defaults) == .activity)
        defaults.removeObject(forKey: "statusBarContent")
        defaults.set(true, forKey: "showStatusBarSpeed")
        precondition(StatusBarContent.read(from: defaults) == .speed)
        defaults.set(false, forKey: "showStatusBarSpeed")
        precondition(StatusBarContent.read(from: defaults) == .account)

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
        report = GenerationSpeed(hourStart: 0, labels: [], indexing: false, models: [])
        var history = StatusSpeedHistory()
        for i in 0..<16 {
            report.generated = [.init(id: "model", lastAt: Int64(99_000 + 50 * i), latest: Double(i))]
            let point = StatusBarSpeed(report, now: now)
            history.accept(point)
            history.accept(point)
        }
        precondition(history.rates == [9,10,11,12,13,14,15])
        precondition(history.heights.allSatisfy { (2.99...14.01).contains($0) })
        report.generated = [.init(id: "model", lastAt: 99_750, latest: 19)]
        history.accept(StatusBarSpeed(report, now: now))
        precondition(history.rates == [9,10,11,12,13,14,19])
        report.generated = [.init(id: "model-B", lastAt: 99_850, latest: 87.5)]
        history.accept(StatusBarSpeed(report, now: now))
        precondition(history.rates == [87.5] && history.heights.dropLast().allSatisfy { $0 == 0 })
        history.accept(StatusBarSpeed(report, now: now.addingTimeInterval(15)))
        precondition(history.rates.isEmpty)
    }
}
