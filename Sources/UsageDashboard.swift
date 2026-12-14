import AppKit
import Combine
import SwiftUI

struct UsageTarget: Equatable, Sendable {
    let id: Int
    let identity: UsageIdentity
    let home: URL?
    var fallback: URL? = nil
}

@MainActor
final class UsageDashboard: ObservableObject {
    private var visibleOnMac = false
    private var selectedTab: DashboardTab = .overview
    private var menuStatusVisible = false
    private let activityMonitor: DesktopMonitor
    private var activityTask: Task<Void, Never>?
    @Published private(set) var activity = DesktopActivity()
    @Published private(set) var reports: [Int: AccountUsage] = [:]
    @Published private(set) var failed = Set<Int>()
    @Published private(set) var loading = false
    private(set) var local: LocalUsageReading?
    @Published private(set) var targets: [UsageTarget] = []

    private let accounts: CodexAccounts
    private let meter: LocalUsageMeter
    let sessionMeter: SessionUsageMeter
    private var sessionTask: Task<Void, Never>?
    @Published private(set) var sessions: SessionUsageReport?
    private let speedMeter: GenerationSpeedMeter
    private var streams = GenerationStream()
    private var speedTask: Task<Void, Never>?
    private var lastRate: Double?
    var samplingSpeedOnMac: Bool { speedTask != nil }
    private(set) var speed: GenerationSpeed?
    private(set) var speedRevision = UUID().uuidString
    private let cacheURL: URL
    private var saved: [Int: AccountUsage]
    private var officialTask: Task<Void, Never>?
    private var localTask: Task<Void, Never>?
    private var generation = UUID()
    private var paused = false

    init(accounts: CodexAccounts, home: URL?, directory: URL) {
        self.accounts = accounts
        activityMonitor = DesktopMonitor(home: home ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex"))
        sessionMeter = SessionUsageMeter(home: home)
        meter = LocalUsageMeter(home: home, cacheURL: directory.appendingPathComponent("local-usage-v1.json"))
        local = meter.cachedReading
        speedMeter = GenerationSpeedMeter(home: home, cache: directory.appendingPathComponent("speed-v2.json"))
        cacheURL = directory.appendingPathComponent("usage-v1.json")
        saved = Self.loadCache(cacheURL)
    }

    private static func loadCache(_ url: URL) -> [Int: AccountUsage] {
        let fd = Darwin.open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return [:] }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var info = stat()
        let limit = 16 * 1024 * 1024
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_uid == getuid(),
              info.st_size <= limit, let bytes = try? handle.read(upToCount: limit + 1),
              bytes.count <= limit else { return [:] }
        return (try? JSONDecoder().decode([Int: AccountUsage].self, from: bytes)) ?? [:]
    }

    func cachedReports(for targets: [UsageTarget]) -> [Int:AccountUsage] {
        targets.reduce(into: [:]) { result, target in
            if let report = saved[target.id], target.identity.matches(report.identity) { result[target.id] = report }
        }
    }

    func trackGeneration(_ signal: GenerationStream.Signal) {
        streams.record(signal, at: Int64(Date().timeIntervalSince1970 * 1000))
    }

    func showMenuStatus(_ visible: Bool) {
        guard menuStatusVisible != visible else { return }
        menuStatusVisible = visible
        updateActivityMonitor()
    }

    private func updateActivityMonitor() {
        guard menuStatusVisible || (visibleOnMac && selectedTab == .overview) else {
            guard let task = activityTask else { return }
            task.cancel()
            activityTask = nil
            Task { [activityMonitor] in await activityMonitor.clearActivity() }
            return
        }
        guard activityTask == nil else { return }
        activityTask = Task(priority: .utility) { [weak self, activityMonitor] in
            while !Task.isCancelled {
                let summary = await activityMonitor.activity()
                guard !Task.isCancelled, self != nil else { return }
                if self?.activity != summary { self?.activity = summary }
                do { try await Task.sleep(for: .seconds(summary.total > 0 ? 1 : 3)) }
                catch { return }
            }
        }
    }

    @discardableResult
    func sampleSpeed() async -> GenerationSpeed {
        let report = await speedMeter.read()
        let reading = report.overlay(streams.latest(at: Int64(Date().timeIntervalSince1970 * 1000)))
        let rate = reading.latestRate()
        if visibleOnMac && ((selectedTab == .speed && speed != reading) ||
                            (selectedTab == .overview && (lastRate != rate ||
                                speed?.mostRecent?.estimating != reading.mostRecent?.estimating))) {
            objectWillChange.send()
        }
        lastRate = rate
        if speed != reading {
            speedRevision = UUID().uuidString
            speed = reading
        }
        return reading
    }

    @discardableResult
    func sampleLocal() async -> LocalUsageReading {
        let reading = await meter.sample()
        if local?.tokens != reading.tokens || local?.dayStart != reading.dayStart ||
            local?.isAvailable != reading.isAvailable || local?.isCatchingUp != reading.isCatchingUp ||
            local?.hasGaps != reading.hasGaps {
            if visibleOnMac && selectedTab == .usage { objectWillChange.send() }
            local = reading
        }
        return reading
    }

    func open(targets: [UsageTarget], isSwitching: Bool) {
        visibleOnMac = true
        configure(targets, isSwitching: isSwitching, force: true)
        showTab(selectedTab)
    }

    func showTab(_ tab: DashboardTab) {
        if visibleOnMac && selectedTab != tab { objectWillChange.send() }
        selectedTab = tab
        guard visibleOnMac else { return }
        updateActivityMonitor()
        if tab != .speed && tab != .overview { speedTask?.cancel(); speedTask = nil }
        if tab != .sessions { sessionTask?.cancel(); sessionTask = nil }
        if tab != .usage {
            localTask?.cancel()
            localTask = nil
            if officialTask != nil {
                officialTask?.cancel()
                officialTask = nil
                loading = false
            }
        }
        switch tab {
        case .speed, .overview:
            guard speedTask == nil else { return }
            speedTask = Task { [weak self] in
                while !Task.isCancelled, let reading = await self?.sampleSpeed() {
                    let interval: Duration = self?.selectedTab == .overview && !reading.indexing &&
                        reading.latestRate() == nil ? .seconds(1) : reading.sampleInterval
                    do { try await Task.sleep(for: interval) }
                    catch { return }
                }
            }
        case .sessions where sessionTask == nil:
            sessionTask = Task(priority: .utility) { [weak self, sessionMeter] in
                while !Task.isCancelled {
                    let report = await sessionMeter.sample().report
                    guard !Task.isCancelled else { return }
                    if self?.sessions != report { self?.sessions = report }
                    do { try await Task.sleep(for: .seconds(2)) }
                    catch { return }
                }
            }
        case .usage where localTask == nil:
            if officialTask == nil { refresh() }
            localTask = Task(priority: .utility) { [weak self] in
                while !Task.isCancelled, let reading = await self?.sampleLocal() {
                    do { try await Task.sleep(for: reading.isCatchingUp ? .milliseconds(500) : .seconds(3)) }
                    catch { return }
                }
            }
        default: break
        }
    }

    func configure(_ next: [UsageTarget], isSwitching: Bool, force: Bool = false) {
        guard force || targets != next || paused != isSwitching else { return }
        targets = next
        paused = isSwitching
        if visibleOnMac && selectedTab == .usage { refresh() }
    }

    func removeAccount(_ id: Int) {
        let hadReport = saved.removeValue(forKey: id) != nil
        configure(targets.filter { $0.id != id }, isSwitching: paused)
        if hadReport { saveReports() }
    }

    func refreshVisible(model: AppModel) {
        if selectedTab == .overview { model.refresh() }
        else if selectedTab == .usage { refresh() }
    }

    private func refresh() {
        officialTask?.cancel()
        officialTask = nil
        generation = UUID()
        reports = targets.reduce(into: [:]) { result, target in
            if let report = saved[target.id], target.identity.matches(report.identity) { result[target.id] = report }
        }
        failed.removeAll()
        let work = targets.filter { $0.home != nil }
        loading = !paused && !work.isEmpty
        guard loading else { return }
        let ticket = generation
        officialTask = Task { [weak self, accounts] in
            while !Task.isCancelled {
                self?.loading = true
                for start in stride(from: 0, to: work.count, by: 2) {
                    let batch = work[start..<min(start + 2, work.count)]
                    await withTaskGroup(of: (Int, AccountUsage?).self) { group in
                        for target in batch {
                            guard let home = target.home else { continue }
                            group.addTask {
                                if let report = try? await accounts.readUsage(home: home, expected: target.identity) {
                                    return (target.id, report)
                                }
                                guard !Task.isCancelled, let fallback = target.fallback else { return (target.id, nil) }
                                return (target.id, try? await accounts.readUsage(home: fallback, expected: target.identity))
                            }
                        }
                        for await (id, report) in group {
                            guard !Task.isCancelled, let self, self.generation == ticket else { continue }
                            if let report {
                                self.saved[id] = report
                                self.reports[id] = report
                                self.failed.remove(id)
                            } else { self.failed.insert(id) }
                        }
                    }
                    guard !Task.isCancelled, self?.generation == ticket else { return }
                }
                self?.loading = false
                self?.saveReports()
                do { try await Task.sleep(for: .seconds(300)) } catch { return }
            }
        }
    }

    private func saveReports() {
        // The account manager owns this directory and stores personal metadata in it.
        guard let bytes = try? JSONEncoder().encode(saved) else { return }
        let fm = FileManager.default
        let directory = cacheURL.deletingLastPathComponent()
        let temp = directory.appendingPathComponent(".usage-" + UUID().uuidString)
        do {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            guard fm.createFile(atPath: temp.path, contents: bytes, attributes: [.posixPermissions: 0o600]) else { return }
            defer { try? fm.removeItem(at: temp) }
            _ = rename(temp.path, cacheURL.path)
        } catch { return } // A failed optional cache write leaves the live report usable.
    }

    func stop() {
        visibleOnMac = false
        updateActivityMonitor()
        sessionTask?.cancel()
        sessionTask = nil
        speedTask?.cancel()
        speedTask = nil
        generation = UUID()
        officialTask?.cancel()
        localTask?.cancel()
        Task { [meter] in await meter.saveProgress() }
        officialTask = nil
        localTask = nil
        loading = false
    }
}

private extension UsagePresentation.Values {
    init(_ usage: UsageAggregate) {
        self.init(profileCount: usage.profileCount, todayReportingProfiles: usage.todayReportingProfiles,
                  reportedToday: usage.reportedToday, lifetimeTokens: usage.lifetimeTokens,
                  peakDailyTokens: usage.peakDailyTokens, longestRunningTurnSec: usage.longestRunningTurnSec,
                  currentStreakDays: usage.currentStreakDays, longestStreakDays: usage.longestStreakDays,
                  daily: usage.daily)
    }
}

extension UsageDashboard {
    func presentation(model: AppModel) -> UsagePresentation {
        presentation(model: model, hideAddresses: UserDefaults.standard.bool(forKey: "hideAccountAddresses"))
    }

    fileprivate func presentation(model: AppModel, hideAddresses: Bool) -> UsagePresentation {
        let today = UsageDay.key(.now)
        if selectedTab == .overview {
            var preferences = WorkspaceSettingsPreferences(defaults: .standard)
            preferences.hideAccountAddresses = hideAddresses
            return UsagePresentation(today: today, loading: false, isSwitching: model.isSwitching,
                                     localTokens: nil, localHelp: nil, accounts: [],
                                     all: .init(UsageAggregate(accounts: [], today: today)), allSeries: [],
                                     currentAccountID: model.currentSlot, overview: overview(model: model, preferences: preferences))
        }
        let inputs: [UsageAggregate.Account] = targets.map { ($0.id, $0.identity, reports[$0.id]) }
        let combined = UsageAggregate(accounts: inputs, today: today)
        let targetsByID = Dictionary(uniqueKeysWithValues: targets.map { ($0.id, $0) })
        let labels = Dictionary(grouping: model.slots) { $0.displayName(hideAddress: hideAddresses) }
        let rows = model.slots.map { slot in
            let target = targetsByID[slot.id]
            let report = target.flatMap { reports[$0.id] }
            let account = target.map { [($0.id, $0.identity, report)] } ?? []
            let usage = UsageAggregate(accounts: account, today: today)
            let base = slot.displayName(hideAddress: hideAddresses)
            let name = (labels[base]?.count ?? 0) > 1 ? base + " · 账号 " + slot.number : base
            let subtitle = slot.id == model.currentSlot ? slot.planLabel + " · 当前登录" : slot.planLabel
            let avatar = slot.avatarURL.flatMap { CodexAccountSnapshot.isUsableAvatarURL($0) ? $0 : nil }
            return UsagePresentation.Account(id: slot.id, name: name, subtitle: subtitle,
                                             avatarURL: hideAddresses ? nil : avatar,
                                             badge: hideAddresses ? nil : slot.webAvatarBadge,
                                             included: target != nil, fetchedAt: report?.fetchedAt,
                                             failed: failed.contains(slot.id) || target?.home == nil,
                                             values: .init(usage))
        }
        let reading = local.flatMap { $0.isAvailable && $0.dayStart == Calendar.current.startOfDay(for: .now) ? $0 : nil }
        let localHelp = reading.map {
            $0.isCatchingUp ? "统计中" : $0.hasGaps ? "部分本机记录" : "更新于 " + $0.updatedAt.formatted(date: .omitted, time: .standard)
        }
        return UsagePresentation(today: today, loading: loading, isSwitching: model.isSwitching,
                                 localTokens: reading?.tokens, localHelp: localHelp, accounts: rows,
                                 all: .init(combined), allSeries: combined.series, currentAccountID: model.currentSlot, speed: speed, sessions: sessions)
    }
}

@MainActor
struct UsageDashboardView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var dashboard: UsageDashboard
    @AppStorage("hideAccountAddresses") private var hidden = false

    var body: some View {
        UsagePresentationView(snapshot: dashboard.presentation(model: model, hideAddresses: hidden),
                              tabChanged: dashboard.showTab, refresh: { dashboard.refreshVisible(model: model) })
    }
}
