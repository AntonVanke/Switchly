import Charts
import SwiftUI

private typealias UsageState<T> = SwiftUI.State<T>

private enum UsageScope: Hashable { case all, account(Int) }

private enum ActivityMode: String, CaseIterable { case daily = "每日", weekly = "每周", cumulative = "区间累计" }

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
}

@MainActor
struct UsagePresentationView: View {
    let snapshot: UsagePresentation
    let refresh: () -> Void
    private let account: Binding<Int?>?
    @UsageState private var scope: UsageScope? = .all
    @UsageState private var mode = ActivityMode.daily

    init(snapshot: UsagePresentation, account: Binding<Int?>? = nil, refresh: @escaping () -> Void) {
        self.snapshot = snapshot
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
        let selected = selectedAccount
        let usage = selected?.values ?? snapshot.all
        let targets = (selected.map { [$0] } ?? snapshot.accounts).filter(\.included)
        HStack(spacing: 0) {
            if account == nil {
                accountSidebar
                Divider()
            }
            if account?.wrappedValue != nil && selected == nil {
                ProgressView("正在读取…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        todaySection(usage, day: snapshot.today)
                        profileSection(usage, targets: targets)
                        Divider()
                        activitySection(usage, selected: selected)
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

    private func todaySection(_ usage: UsagePresentation.Values, day: String) -> some View {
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
                        help: "\(day) · \(usage.todayReportingProfiles)/\(usage.profileCount) 份资料已上报")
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
            Text(value).font(.title.weight(.semibold)).monospacedDigit()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .help(help).accessibilityElement(children: .combine)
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
            Text(value).font(.body.weight(.semibold)).monospacedDigit()
        }
        .lineLimit(1)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .help(help ?? "\(label) · \(value)")
    }

    private func activitySection(_ usage: UsagePresentation.Values, selected: UsagePresentation.Account?) -> some View {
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
                UsageActivityChart(daily: daily, mode: mode, accounts: selected.map { [UsageAccountSeries(id: $0.id, daily: daily)] } ?? snapshot.allSeries,
                                   names: Dictionary(uniqueKeysWithValues: snapshot.accounts.map { ($0.id, $0.name) }))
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

private struct UsageActivityChart: View {
    let daily: [String: Int64]
    let mode: ActivityMode
    let accounts: [UsageAccountSeries]
    let names: [Int: String]
    @UsageState private var hovered: DayCell?
    @UsageState private var dismissal: Task<Void, Never>?

    private struct DayCell: Equatable {
        let date: Date
        let key: String
        let column: Int
    }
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
        let end = max(UsageDay.date(UsageDay.key(.now))!, daily.keys.max().flatMap(UsageDay.date) ?? .distantPast)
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
                                    if hovered?.key == key {
                                        RoundedRectangle(cornerRadius: 2).strokeBorder(.primary, lineWidth: 1.5)
                                    }
                                }
                                .accessibilityLabel(description)
                                .accessibilityHidden(date > end)
                                .accessibilityAction {
                                    hovered = DayCell(date: date, key: key, column: column)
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
                                dismissal?.cancel()
                                let column = min(52, max(0, Int((point.x + 1) * 53 / (frame.size.width + 2))))
                                let row = min(6, max(0, Int((point.y + 1) * 7 / (frame.size.height + 2))))
                                let date = start.addingTimeInterval(Double(7 * column + row) * 86_400)
                                let cell = date <= end ? DayCell(date: date, key: UsageDay.key(date, timeZone: .gmt), column: column) : nil
                                if hovered != cell { hovered = cell }
                            case .ended:
                                dismissAfterExit()
                            }
                        }
                        .accessibilityHidden(true)
                        .overlay(alignment: .topLeading) {
                            if let cell = hovered {
                                let width = min(frame.size.width, 274)
                                let center = (CGFloat(cell.column) + 0.5) * (frame.size.width + 2) / 53 - 1
                                detail(for: cell)
                                    .frame(width: width)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .onHover { inside in
                                        if inside { dismissal?.cancel() } else { dismissAfterExit() }
                                    }
                                    .frame(height: 0, alignment: .bottom)
                                    .offset(x: max(0, min(center - width / 2, frame.size.width - width)), y: -3)
                            }
                        }
                }
            }
            .accessibilityIdentifier("gpt20x.usage.heatmap")
            .zIndex(1)
            .onDisappear { dismissal?.cancel(); hovered = nil }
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

    private func detail(for cell: DayCell) -> some View {
        let weekday = cell.date.formatted(Date.FormatStyle(locale: Locale(identifier: "zh_CN"), timeZone: .gmt).weekday(.wide))
        let partial = accounts.contains { $0.daily?[cell.key] == nil }
        let rows = VStack(spacing: 0) {
            ForEach(accounts) { account in
                HStack(spacing: 8) {
                    Text(names[account.id] ?? "账号 \(account.id)").lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 4)
                    if let tokens = account.daily?[cell.key] {
                        Text(tokenCount(tokens)).monospacedDigit()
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
                Text(cell.key).font(.headline)
                Spacer()
                Text(weekday).foregroundStyle(.secondary)
            }
            HStack {
                Text(partial ? "已报合计" : "当日合计").foregroundStyle(.secondary)
                Spacer()
                Text(daily[cell.key].map { tokenCount($0) + " Token" } ?? "-")
                    .help(daily[cell.key].map { $0.formatted() + " Token" } ?? "-")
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

    private func dismissAfterExit() {
        dismissal?.cancel()
        dismissal = Task { @MainActor in
            do { try await Task.sleep(for: .milliseconds(140)) } catch { return }
            hovered = nil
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
