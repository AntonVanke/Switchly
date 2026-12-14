import Charts
import SwiftUI

private typealias UsageState<T> = SwiftUI.State<T>

private enum UsageScope: Hashable { case all, account(Int) }

private enum ActivityMode: String, CaseIterable { case daily = "每日", weekly = "每周", cumulative = "区间累计" }

private func monthDay(_ key: String) -> String {
    String(key.suffix(5)).replacingOccurrences(of: "-", with: "/")
}

private func percentage(_ value: Double?, signed: Bool = false) -> String {
    guard let value else { return "-" }
    if value >= 100 { return "≥1 万%" }
    if value != 0 && abs(value) < 0.0005 { return signed ? "≈0%" : "<0.1%" }
    if !signed && value > 0.9995 && value < 1 { return ">99.9%" }
    let formatted = value.formatted(.percent.precision(.fractionLength(0...1)))
    return signed && value > 0 ? "+" + formatted : formatted
}

struct UsagePresentation: Codable, Equatable, Sendable {
    struct Values: Codable, Equatable, Sendable {
        let profileCount: Int
        let todayReportingProfiles: Int
        let reportedToday: Int64?
        let lifetimeTokens: Int64?
        let peakDailyTokens: Int64?
        let longestRunningTurnSec: Int64?
        let currentStreakDays: Int64?
        let longestStreakDays: Int64?
        let daily: [String: Int64]?
    }

    struct Account: Codable, Equatable, Sendable, Identifiable {
        let id: Int
        let name: String
        let subtitle: String
        let avatarURL: URL?
        var badge: WebAvatarBadge? = nil
        let included: Bool
        let fetchedAt: Date?
        let failed: Bool
        let values: Values
    }

    let today: String
    let loading: Bool
    let isSwitching: Bool
    let localTokens: Int64?
    let localHelp: String?
    let accounts: [Account]
    let all: Values
    let allSeries: [UsageAccountSeries]
    var currentAccountID: Int? = nil
    var speed: GenerationSpeed? = nil
    var sessions: SessionUsageReport? = nil
    var overview: DashboardOverview? = nil
}

@MainActor
struct UsagePresentationView: View {
    let snapshot: UsagePresentation
    let overviewPhotos: [Int: Data]
    let refresh: () -> Void
    private let account: Binding<Int?>?
    private let tabChanged: (DashboardTab) -> Void
    @UsageState private var scope: UsageScope? = .all
    @UsageState private var mode = ActivityMode.daily
    @UsageState private var period = 30
    @UsageState private var tab = DashboardTab.overview

    init(snapshot: UsagePresentation, overviewPhotos: [Int: Data] = [:], account: Binding<Int?>? = nil,
         tabChanged: @escaping (DashboardTab) -> Void = { _ in }, refresh: @escaping () -> Void) {
        self.tabChanged = tabChanged
        self.snapshot = snapshot
        self.overviewPhotos = overviewPhotos
        self.account = account
        self.refresh = refresh
    }

    private var selectedAccount: UsagePresentation.Account? {
        let id: Int?
        if let account { id = account.wrappedValue }
        else if case .account(let selected)? = scope { id = selected }
        else { id = nil }
        return id.flatMap { id in snapshot.accounts.first { $0.id == id } }
    }

    var body: some View {
        VStack(spacing: 0) {
            GeometryReader { bounds in
                HStack(spacing: 0) {
                    header.frame(maxWidth: .infinity)
                    if tab == .sessions, bounds.size.width >= SessionUsageView.splitWidth,
                       snapshot.sessions?.sessions.isEmpty == false {
                        Divider()
                        Text("会话用量").font(.headline).frame(maxWidth: .infinity)
                    }
                }
                .frame(maxHeight: .infinity)
            }
            .frame(height: 72)
            Divider()
            switch tab {
            case .overview:
                if let overview = snapshot.overview {
                    AccountOverviewView(overview: overview, photos: overviewPhotos, showSpeed: { tab = .speed })
                } else {
                    ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            case .speed: GenerationSpeedView(report: snapshot.speed)
            case .usage: usage
            case .sessions: SessionUsageView(report: snapshot.sessions).equatable()
            }
        }
        .onChange(of: tab, initial: true) { _, selected in tabChanged(selected) }
    }

    private var header: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("仪表盘").font(.title2.bold())
                if tab == .speed {
                    Text("本机 · 全部账号").font(.callout).foregroundStyle(.secondary)
                }
            }
            Spacer()
            if tab == .overview {
                if snapshot.overview?.refreshing == true {
                    ProgressView().controlSize(.small).frame(width: 22).help("正在刷新账号")
                } else {
                    Button(action: refresh) {
                        Image(systemName: "arrow.clockwise").frame(width: 22, height: 22)
                    }
                    .buttonStyle(.borderless).help("刷新账号").accessibilityLabel("刷新账号")
                    .disabled(snapshot.overview?.busy != false)
                }
            }
            if tab == .speed && snapshot.speed?.indexing == true {
                ProgressView().controlSize(.small).help("正在统计生成速度")
            }
            Picker("仪表盘", selection: $tab) {
                ForEach(DashboardTab.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .labelsHidden().pickerStyle(.segmented).fixedSize()
        }
        .padding(.horizontal, 20)
    }

    private var usage: some View {
        let selected = selectedAccount
        let usage = selected?.values ?? snapshot.all
        let targets = (selected.map { [$0] } ?? snapshot.accounts).filter(\.included)
        let series = selected.map { [UsageAccountSeries(id: $0.id, daily: $0.values.daily)] } ?? snapshot.allSeries
        let names = Dictionary(uniqueKeysWithValues: snapshot.accounts.map { ($0.id, $0.name) })
        let analysis = UsageAnalysis(today: snapshot.today, days: period, accounts: series)
        return HStack(spacing: 0) {
            if account == nil {
                accountSidebar
                Divider()
            }
            if account?.wrappedValue != nil && selected == nil {
                ProgressView("正在读取…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 22) {
                        todaySection(usage, accounts: series.count)
                        trendSection(analysis, series: series, names: names)
                            .zIndex(1)
                        if analysis.rankings.count > 1 && analysis.reportedDays > 0 {
                            UsageComparison(rows: analysis.rankings, names: names)
                        }
                        if period > 7 && analysis.reportedDays > 0 {
                            weekdaySection(analysis.weekdayAverages)
                        }
                        Divider()
                        profileSection(usage, targets: targets)
                        activitySection(usage, series: series, names: names)
                            .zIndex(1)
                    }
                    .frame(maxWidth: 1020, alignment: .leading)
                    .padding(.horizontal, 24)
                    .padding(.vertical, 20)
                    .frame(maxWidth: .infinity)
                }
            }
        }
        .frame(minWidth: account == nil ? 636 : 420, minHeight: 400)
        .onChange(of: snapshot.accounts.map(\.id)) { _, ids in
            if case .account(let id)? = scope, !ids.contains(id) { scope = .all }
        }
    }

    private var accountSidebar: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text("ChatGPT 账号")
                .font(.title3.weight(.semibold))
                .padding(.horizontal, 15)
                .padding(.top, 16)
            List(selection: $scope) {
                HStack(spacing: 8) {
                    Image(systemName: "person.2").frame(width: 28)
                    Text("全部账号").font(.body.weight(.medium))
                }
                .frame(minHeight: 32)
                .tag(UsageScope.all)
                ForEach(snapshot.accounts) { slot in
                    HStack(spacing: 8) {
                        #if ACCOUNT_BROWSER
                        Image(systemName: "person.crop.circle").frame(width: 28)
                        #else
                        AccountAvatar(url: slot.avatarURL, badge: slot.badge)
                        #endif
                        VStack(alignment: .leading, spacing: 2) {
                            Text(slot.name)
                                .font(.body.weight(.medium))
                                .lineLimit(1).truncationMode(.middle)
                            Text(slot.subtitle)
                                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                    .frame(minHeight: 36)
                    .tag(UsageScope.account(slot.id))
                    .help(slot.name)
                }
            }
            .listStyle(.sidebar)
            .scrollContentBackground(.hidden)
            .accessibilityLabel("统计账号")
        }
        .frame(width: 184)
        .background(.regularMaterial)
        .onChange(of: scope) { _, value in
            if value == nil { scope = .all }
        }
    }

    private func todaySection(_ usage: UsagePresentation.Values, accounts: Int) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text("今日用量").font(.title3.weight(.semibold))
                Spacer()
                if let account {
                    Picker("统计范围", selection: account) {
                        Text("全部账号").tag(nil as Int?)
                        ForEach(snapshot.accounts) { slot in
                            Text(slot.name + (snapshot.currentAccountID == slot.id ? " · 当前登录" : "")).tag(Optional(slot.id))
                        }
                    }
                    .pickerStyle(.menu).labelsHidden().controlSize(.small)
                    .lineLimit(1).truncationMode(.middle).frame(maxWidth: 220, alignment: .trailing)
                    .accessibilityLabel("统计范围").help("统计范围")
                }
                if snapshot.loading {
                    ProgressView().controlSize(.small).frame(width: 28, height: 28)
                } else {
                    Button { refresh() } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 14, weight: .medium))
                            .frame(width: 28, height: 28)
                    }
                    .buttonStyle(.borderless).foregroundStyle(.secondary)
                    .disabled(snapshot.isSwitching)
                    .accessibilityLabel("刷新官方统计").help("刷新官方统计")
                }
            }
            HStack(spacing: 18) {
                readout("官方已报 Token", value: tokenCount(usage.reportedToday),
                        help: "\(snapshot.today) · \(usage.todayReportingProfiles)/\(accounts) 个账号已上报")
                Divider().frame(height: 38)
                readout("本机估算 · 全账号", value: tokenCount(snapshot.localTokens),
                        help: snapshot.localHelp ?? "暂无本机任务记录")
            }
            .padding(.horizontal, 18).padding(.vertical, 14)
            .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 12))
        }
    }

    private func readout(_ label: String, value: String, help: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(label).font(.callout).foregroundStyle(.secondary)
            Text(value).font(.title.weight(.semibold)).changingNumber(value).lineLimit(1).minimumScaleFactor(0.75)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .help(help).accessibilityElement(children: .combine)
    }

    private func trendSection(_ data: UsageAnalysis, series: [UsageAccountSeries], names: [Int: String]) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Text("用量趋势").font(.title3.weight(.semibold)).fixedSize()
                if let start = data.points.first?.key, let end = data.points.last?.key {
                    ViewThatFits(in: .horizontal) {
                        Text("\(monthDay(start)) – \(monthDay(end))")
                            .font(.callout).foregroundStyle(.secondary).monospacedDigit().fixedSize()
                        Color.clear.frame(width: 0, height: 0)
                    }
                }
                Spacer(minLength: 0)
                Picker("统计区间", selection: $period) {
                    ForEach([7, 30, 90], id: \.self) { days in Text("近 \(days) 天").tag(days) }
                }
                .pickerStyle(.segmented).controlSize(.small).labelsHidden().fixedSize()
                .accessibilityIdentifier("switchly.usage.period")
            }
            if data.reportedDays > 0 {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) { trendMetrics(data) }.frame(minWidth: 575)
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), alignment: .leading), count: 3),
                              alignment: .leading, spacing: 12) { trendMetrics(data) }
                }
                UsageTrendChart(data: data, accounts: series, names: names)
                    .padding(.top, 4)
            } else {
                Text(snapshot.loading ? "正在读取…" : "这段时间暂无用量记录")
                    .font(.callout).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 90)
            }
        }
    }

    @ViewBuilder
    private func trendMetrics(_ data: UsageAnalysis) -> some View {
        metric(data.isPartial ? "已报合计" : "区间合计", tokenCount(data.total), help: data.total?.formatted())
        metric("环比", percentage(data.change, signed: true),
               help: "按同一账号两期均已上报的 \(data.comparableDays) 天对比，不含今天")
        metric("日均用量", tokenCount(data.average), help: "虚线为已上报的 \(data.reportedDays) 天的平均用量")
        metric("活跃天数", "\(data.activeDays) 天", help: "已上报 \(data.reportedDays) 天")
        metric(data.peak.map { "峰值 · " + monthDay($0.key) } ?? "单日峰值",
               tokenCount(data.peak?.total), help: data.peak?.total?.formatted())
    }

    private func weekdaySection(_ values: [Int64?]) -> some View {
        let labels = ["周一", "周二", "周三", "周四", "周五", "周六", "周日"]
        let peak = values.compactMap { $0 }.max() ?? 0
        let captions = values.map(tokenCount)
        let split = captions.contains { $0.count > 8 }
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Text("星期分布").font(.title3.weight(.semibold))
                Text("日均 Token").font(.callout).foregroundStyle(.secondary)
            }
            HStack(alignment: .bottom, spacing: 8) {
                ForEach(values.indices, id: \.self) { index in
                    let value = values[index]
                    VStack(spacing: 6) {
                        Group {
                            if split {
                                ViewThatFits(in: .horizontal) {
                                    Text(captions[index]).fixedSize().frame(minWidth: 74)
                                    VStack(spacing: 1) {
                                        ForEach(captions[index].split(separator: " "), id: \.self) { Text($0) }
                                    }
                                }
                            } else {
                                Text(captions[index])
                            }
                        }
                        .lineLimit(1).minimumScaleFactor(0.65)
                        .font(.callout.weight(.medium)).changingNumber(captions[index])
                        RoundedRectangle(cornerRadius: 3)
                            .fill(Color.teal.opacity(value == peak ? 1 : 0.52))
                            .frame(height: 38 * Double(value ?? 0) / Double(max(peak, 1)))
                            .changingBar(Double(value ?? 0) / Double(max(peak, 1)))
                        Text(labels[index]).font(.caption).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .help(value.map { $0.formatted() + " Token" } ?? "-")
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }

    private func profileSection(_ usage: UsagePresentation.Values, targets: [UsagePresentation.Account]) -> some View {
        let fetched = targets.compactMap(\.fetchedAt)
        return VStack(alignment: .leading, spacing: 13) {
            HStack(spacing: 7) {
                Text("个人资料").font(.title3.weight(.semibold)).foregroundStyle(.primary)
                Spacer()
                if let oldest = fetched.min() {
                    Text(oldest.formatted(.dateTime.month(.twoDigits).day(.twoDigits).hour().minute()))
                        .help("已显示资料中最早的同步时间")
                }
                if fetched.count < targets.count {
                    Text("\(fetched.count)/\(targets.count) 个账号")
                }
            }
            .font(.caption).foregroundStyle(.secondary)
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: 12) { metrics(usage) }.frame(minWidth: 590)
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), alignment: .leading), count: 3),
                          alignment: .leading, spacing: 12) { metrics(usage) }
            }
            if targets.contains(where: \.failed) {
                let cached = targets.contains { $0.failed && $0.fetchedAt != nil }
                Text(cached ? "部分账号显示上次同步值" : "部分账号读取失败").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private func metrics(_ usage: UsagePresentation.Values) -> some View {
        metric("累计 Token", tokenCount(usage.lifetimeTokens), help: usage.lifetimeTokens?.formatted())
        metric("单日峰值", tokenCount(usage.peakDailyTokens), help: usage.peakDailyTokens?.formatted())
        metric("最长任务", duration(usage.longestRunningTurnSec))
        metric("最长连续", days(usage.longestStreakDays))
        metric("当前连续", days(usage.currentStreakDays))
    }

    private func metric(_ label: String, _ value: String, help: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(label).font(.callout).foregroundStyle(.secondary)
            Text(value).font(.body.weight(.semibold)).changingNumber(value).minimumScaleFactor(0.8)
        }
        .lineLimit(1)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .help(help ?? "\(label) · \(value)")
    }

    private func activitySection(_ usage: UsagePresentation.Values, series: [UsageAccountSeries], names: [Int: String]) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Token 活动").font(.title3.weight(.semibold))
                Spacer()
                Picker("统计周期", selection: $mode) {
                    ForEach(ActivityMode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented).controlSize(.small).labelsHidden().fixedSize()
            }
            if let daily = usage.daily, !daily.isEmpty {
                UsageActivityChart(daily: daily, mode: mode, accounts: series, names: names, today: snapshot.today)
            } else {
                Text(snapshot.loading ? "正在读取…" : "暂无每日活动数据")
                    .font(.callout).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 90)
            }
        }
    }

    private func days(_ value: Int64?) -> String { value.map { "\($0) 天" } ?? "—" }
    private func duration(_ value: Int64?) -> String {
        guard let value else { return "—" }
        if value >= 3600 { return "\(value / 3600)小时\(value % 3600 / 60)分" }
        if value >= 60 { return "\(value / 60)分\(value % 60)秒" }
        return "\(value) 秒"
    }
}

private struct UsageComparison: View {
    let rows: [UsageAnalysis.Ranking]
    let names: [Int: String]

    var body: some View {
        ViewThatFits(in: .horizontal) {
            table(compact: false).frame(minWidth: 572)
            table(compact: true)
        }
        .accessibilityIdentifier("switchly.usage.accounts")
    }

    private func table(compact: Bool) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                Text("账号对比").font(.title3.weight(.semibold)).foregroundStyle(.primary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if !compact { Text("活跃天数").frame(width: 70, alignment: .trailing) }
                Text("已报用量").frame(width: 86, alignment: .trailing)
                Text("占比").frame(width: compact ? 52 : 146, alignment: .trailing)
                Text("环比").frame(width: 66, alignment: .trailing)
                    .help("按同一账号两期均已上报的日期对比，不含今天")
            }
            .font(.callout).foregroundStyle(.secondary)
            ForEach(rows) { row in
                HStack(spacing: 12) {
                    Text(names[row.id] ?? "账号 \(row.id)").truncationMode(.middle)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .help(names[row.id] ?? "")
                    if !compact {
                        Text(row.reportedDays == 0 ? "-" : "\(row.activeDays) 天")
                            .changingNumber(row.activeDays).frame(width: 70, alignment: .trailing).help("已上报 \(row.reportedDays) 天")
                    }
                    TokenAmount(row.total).fontWeight(.medium).minimumScaleFactor(0.75)
                        .frame(width: 86, alignment: .trailing)
                        .help(row.total.map { $0.formatted() + " Token" } ?? "-")
                    HStack(spacing: 8) {
                        if !compact {
                            GeometryReader { frame in
                                Capsule().fill(.quaternary)
                                    .overlay(alignment: .leading) {
                                        Capsule().fill(Color.teal)
                                            .frame(width: frame.size.width * (row.share ?? 0)).changingBar(row.share)
                                    }
                            }
                            .frame(width: 86, height: 5)
                        }
                        Text(percentage(row.share)).changingNumber(row.share).frame(width: 52, alignment: .trailing)
                    }
                    Text(percentage(row.change, signed: true)).changingNumber(row.change).minimumScaleFactor(0.8)
                        .frame(width: 66, alignment: .trailing)
                        .help(row.change?.formatted(.percent.precision(.fractionLength(0...2))) ?? "-")
                }
                .accessibilityElement(children: .combine)
            }
        }
        .lineLimit(1).monospacedDigit()
    }
}

@MainActor @Observable
private final class UsageDayHover {
    private(set) var key: String?
    private(set) var column = 0
    private var dismissal: Task<Void, Never>?

    func select(_ key: String?, column: Int = 0) {
        dismissal?.cancel()
        if self.key == key && self.column == column { return }
        self.key = key
        self.column = column
    }

    func overDetail(_ inside: Bool) {
        dismissal?.cancel()
        if !inside {
            dismissal = Task { [weak self] in
                do { try await Task.sleep(for: .milliseconds(140)) } catch { return }
                self?.key = nil
            }
        }
    }
}

private struct UsageTrendChart: View {
    let data: UsageAnalysis
    let accounts: [UsageAccountSeries]
    let names: [Int: String]
    @UsageState private var hover = UsageDayHover()

    var body: some View {
        let keys = data.points.map(\.key)
        let labels = Set(ticks(keys))
        Chart {
            ForEach(data.points) { point in
                if let total = point.total {
                    if total == 0 {
                        PointMark(x: .value("日期", point.key), y: .value("Token", 0.0))
                            .symbolSize(10).foregroundStyle(Color.teal)
                    } else {
                        BarMark(x: .value("日期", point.key), y: .value("Token", Double(total)), width: .ratio(0.74))
                            .cornerRadius(2)
                            .foregroundStyle(Color.teal.gradient)
                            .opacity(hover.key == nil || point.key == hover.key ? 1 : 0.46)
                    }
                }
            }
            if let value = data.average, value > 0 {
                RuleMark(y: .value("日均用量", Double(value)))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 4]))
                    .foregroundStyle(Color.secondary.opacity(0.8))
            }
        }
        .chartXScale(domain: keys)
        .chartYScale(domain: 0...max(1, Double(data.points.compactMap(\.total).max() ?? 0) * 1.05))
        .chartXAxis {
            AxisMarks { mark in
                if let key = mark.as(String.self), labels.contains(key) {
                    AxisValueLabel { Text(monthDay(key)).monospacedDigit() }
                }
            }
        }
        .chartYAxis {
            AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { mark in
                AxisGridLine()
                if let value = mark.as(Double.self), let count = Int64(exactly: value) {
                    AxisValueLabel { Text(tokenCount(count)).monospacedDigit() }
                }
            }
        }
        .chartOverlay { proxy in
            GeometryReader { geometry in
                if let frame = proxy.plotFrame {
                    let plot = geometry[frame]
                    Rectangle().fill(.clear).contentShape(Rectangle())
                        .onContinuousHover { phase in
                            if case .active(let position) = phase, plot.contains(position) {
                                hover.select(proxy.value(atX: position.x - plot.minX, as: String.self))
                            } else {
                                hover.overDetail(false)
                            }
                        }
                    if let key = hover.key, let x = proxy.position(forX: key),
                       let point = data.points.first(where: { $0.key == key }) {
                        let width = min(274, geometry.size.width)
                        let interactive = accounts.count > 6
                        let left = plot.minX + x + (interactive ? -width / 2 : x < plot.width / 2 ? 12 : -width - 12)
                        Rectangle().fill(.secondary.opacity(0.6))
                            .frame(width: 1, height: plot.height).offset(x: plot.minX + x, y: plot.minY)
                            .allowsHitTesting(false)
                        UsageDayDetail(key: key, total: point.total, accounts: accounts, names: names)
                            .frame(width: width)
                            .fixedSize(horizontal: false, vertical: true)
                            .onHover(perform: hover.overDetail)
                            .frame(height: interactive ? 0 : plot.height, alignment: .bottom)
                            .offset(x: max(0, min(left, geometry.size.width - width)), y: plot.minY)
                            .allowsHitTesting(interactive)
                    }
                }
            }
        }
        .frame(height: 142)
        .accessibilityIdentifier("switchly.usage.trend")
        .onChange(of: keys) { hover.select(nil) }
        .onDisappear { hover.select(nil) }
    }

    private func ticks(_ keys: [String]) -> [String] {
        let intervals = min(6, keys.count - 1)
        guard intervals > 0 else { return keys }
        return (0...intervals).map { keys[$0 * (keys.count - 1) / intervals] }
    }
}

private struct UsageActivityChart: View {
    let daily: [String: Int64]
    let mode: ActivityMode
    let accounts: [UsageAccountSeries]
    let names: [Int: String]
    let today: String
    @UsageState private var hover = UsageDayHover()

    private var calendar: Calendar {
        var result = Calendar(identifier: .iso8601)
        result.timeZone = .gmt
        return result
    }

    var body: some View {
        if mode == .daily {
            heatmap
        } else {
            let data = points
            Chart(data, id: \.day) { point in
                if mode == .weekly {
                    BarMark(x: .value("日期", point.date), y: .value("Token", point.tokens))
                } else {
                    LineMark(x: .value("日期", point.date), y: .value("Token", point.tokens))
                }
            }
            .foregroundStyle(Color.teal)
            .chartXAxis { AxisMarks(values: .automatic(desiredCount: 5)) { AxisGridLine(); AxisValueLabel(format: Date.FormatStyle(timeZone: .gmt).month(.twoDigits).day(.twoDigits)) } }
            .chartYAxis { AxisMarks(values: .automatic(desiredCount: 4)) { mark in
                AxisGridLine(); if let value = mark.as(Double.self), value >= 0, value < Double(Int64.max) { AxisValueLabel(tokenCount(Int64(value))) }
            } }
            .frame(height: 139)
        }
    }

    private var heatmap: some View {
        let cal = calendar
        let end = UsageDay.date(today) ?? .now
        let week = cal.dateInterval(of: .weekOfYear, for: end)!.start
        let start = cal.date(byAdding: .weekOfYear, value: -52, to: week)!
        let peak = Double(daily.values.max() ?? 0)
        return VStack(alignment: .leading, spacing: 7) {
            Grid(horizontalSpacing: 2, verticalSpacing: 2) {
                ForEach(0..<7, id: \.self) { weekday in
                    GridRow {
                        ForEach(0..<53, id: \.self) { column in
                            let date = start.addingTimeInterval(Double(7 * column + weekday) * 86_400)
                            let key = UsageDay.key(date, timeZone: .gmt)
                            let value = daily[key]
                            let description = key + " · " + (value.map { tokenCount($0) + " Token" } ?? "无记录")
                            RoundedRectangle(cornerRadius: 2)
                                .fill(value.map { $0 > 0 ? Color.teal.opacity(0.24 + 0.76 * sqrt(Double($0) / max(1, peak))) : .secondary.opacity(0.18) } ?? Color.secondary.opacity(0.09))
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                                .opacity(date > end ? 0 : 1)
                                .overlay {
                                    if hover.key == key {
                                        RoundedRectangle(cornerRadius: 2).strokeBorder(.primary, lineWidth: 1.5)
                                    }
                                }
                                .accessibilityLabel(description)
                                .accessibilityHidden(date > end)
                                .accessibilityAction {
                                    hover.select(key, column: column)
                                }
                        }
                    }
                }
            }
            .aspectRatio(53.0 / 7.0, contentMode: .fit)
            .overlay {
                GeometryReader { frame in
                    Color.clear
                        .contentShape(Rectangle())
                        .onContinuousHover { phase in
                            switch phase {
                            case .active(let point):
                                let column = min(52, max(0, Int((point.x + 1) * 53 / (frame.size.width + 2))))
                                let row = min(6, max(0, Int((point.y + 1) * 7 / (frame.size.height + 2))))
                                let date = start.addingTimeInterval(Double(7 * column + row) * 86_400)
                                hover.select(date <= end ? UsageDay.key(date, timeZone: .gmt) : nil, column: column)
                            case .ended:
                                hover.overDetail(false)
                            }
                        }
                        .accessibilityHidden(true)
                        .overlay(alignment: .topLeading) {
                            if let key = hover.key {
                                let width = min(frame.size.width, 274)
                                let center = (CGFloat(hover.column) + 0.5) * (frame.size.width + 2) / 53 - 1
                                UsageDayDetail(key: key, total: daily[key], accounts: accounts, names: names)
                                    .frame(width: width)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .onHover(perform: hover.overDetail)
                                    .frame(height: 0, alignment: .bottom)
                                    .offset(x: max(0, min(center - width / 2, frame.size.width - width)), y: -3)
                            }
                        }
                }
            }
            .accessibilityIdentifier("gpt20x.usage.heatmap")
            .zIndex(1)
            .onDisappear { hover.select(nil) }
            GeometryReader { geometry in
                ForEach(0..<52, id: \.self) { column in
                    let weekStart = start.addingTimeInterval(Double(7 * column) * 86_400)
                    let weekEnd = weekStart.addingTimeInterval(6 * 86_400)
                    if cal.component(.day, from: weekStart) == 1 ||
                       cal.component(.month, from: weekStart) != cal.component(.month, from: weekEnd) {
                        Text("\(cal.component(.month, from: weekEnd))月")
                            .font(.caption2).foregroundStyle(.secondary)
                            .offset(x: (geometry.size.width + 2) * CGFloat(column) / 53)
                    }
                }
            }
            .frame(height: 12).accessibilityHidden(true)
        }
    }

    private struct Point { let date: Date; let day: String; let tokens: Double }
    private var points: [Point] {
        var values: [Date: Double] = [:]
        var running = 0.0
        for key in daily.keys.sorted() {
            guard let day = UsageDay.date(key), let value = daily[key] else { continue }
            if mode == .weekly, let week = calendar.dateInterval(of: .weekOfYear, for: day)?.start {
                values[week, default: 0] += Double(value)
            } else {
                running += Double(value)
                values[day] = running
            }
        }
        return values.keys.sorted().map { Point(date: $0, day: UsageDay.key($0, timeZone: .gmt), tokens: values[$0]!) }
    }
}

private struct UsageDayDetail: View {
    let key: String
    let total: Int64?
    let accounts: [UsageAccountSeries]
    let names: [Int: String]

    var body: some View {
        let weekday = UsageDay.date(key)?.formatted(Date.FormatStyle(locale: Locale(identifier: "zh_CN"), timeZone: .gmt).weekday(.wide)) ?? ""
        let partial = accounts.contains { $0.daily?[key] == nil }
        let rows = VStack(spacing: 0) {
            ForEach(accounts) { account in
                HStack(spacing: 8) {
                    Text(names[account.id] ?? "账号 \(account.id)").lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 4)
                    if let tokens = account.daily?[key] {
                        TokenAmount(tokens)
                            .help(tokens.formatted() + " Token")
                    } else {
                        Text("-").foregroundStyle(.secondary)
                    }
                }
                .frame(height: 21)
                .accessibilityElement(children: .combine)
            }
        }
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(key).font(.headline)
                Spacer()
                Text(weekday).foregroundStyle(.secondary)
            }
            HStack {
                Text(partial ? "已报合计" : "当日合计").foregroundStyle(.secondary)
                Spacer()
                TokenAmount(total, unit: true)
                    .help(total.map { $0.formatted() + " Token" } ?? "-")
                    .fontWeight(.semibold).monospacedDigit()
            }
            Divider()
            if accounts.count > 6 {
                ScrollView { rows }.frame(height: 126)
            } else {
                rows
            }
        }
        .font(.callout)
        .padding(10)
        .frame(maxWidth: .infinity)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
        .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(.quaternary) }
        .shadow(color: .black.opacity(0.14), radius: 5, y: 2)
        .accessibilityIdentifier("gpt20x.usage.dayDetail")
    }
}
