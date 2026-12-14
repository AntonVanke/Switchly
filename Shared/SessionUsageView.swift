import SwiftUI

private typealias SessionState<T> = SwiftUI.State<T>

private let sessionTint = Color(nsColor: NSColor(name: nil) { appearance in
    appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        ? NSColor(srgbRed: 0.32, green: 0.85, blue: 0.77, alpha: 1)
        : NSColor(srgbRed: 0.00, green: 0.47, blue: 0.42, alpha: 1)
})

private func sessionShare(_ value: Int64?, of total: Int64?) -> String {
    guard let value, let total, total > 0 else { return "-" }
    let ratio = Double(value) / Double(total)
    if ratio > 0 && ratio < 0.0005 { return "<0.1%" }
    if ratio < 1 && ratio > 0.9995 { return ">99.9%" }
    return ratio.formatted(.percent.precision(.fractionLength(0...1)))
}

private struct TokenReading: View {
    let value: Int64?

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            TokenAmount(value)
                .font(.system(size: 30, weight: .bold))
                .monospacedDigit()
            Text("Token").foregroundStyle(.secondary)
        }
        .lineLimit(1).minimumScaleFactor(0.6)
        .help(value.map { $0.formatted() + " Token" } ?? "-")
    }
}

private struct SessionPortion: Identifiable {
    let id: String
    let count: Int64?
    let color: Color

    static func breakdown(_ turns: [SessionUsageTurn]) -> [Self] {
        func sum(_ amount: (SessionUsageTurn) -> Int64?) -> Int64? {
            var total: Int64 = 0
            for turn in turns {
                guard let count = amount(turn) else { return nil }
                total += count
            }
            return total
        }
        let uncached = sum { turn in
            guard let input = turn.input, let cached = turn.cached, input >= cached else { return nil }
            return input - cached
        }
        return [
            Self(id: "缓存输入", count: sum(\.cached), color: sessionTint),
            Self(id: "未缓存输入", count: uncached, color: Color(red: 0.44, green: 0.62, blue: 0.95)),
            Self(id: "输出", count: sum(\.output), color: Color(red: 0.73, green: 0.58, blue: 0.92))
        ]
    }
}

private func shortDay(_ key: String) -> String {
    let parts = key.suffix(5).split(separator: "-").compactMap { Int($0) }
    return parts.map(String.init).joined(separator: "/")
}

private struct SessionPeriod {
    struct Entry: Identifiable {
        let session: SessionUsageRow
        let turns: [SessionUsageTurn]
        let total: Int64
        var id: String { session.id }
        var latest: Int64 { turns.first?.timestamp ?? 0 }
    }

    struct Bucket: Identifiable {
        let id: String
        let range: String
        let total: Int64?
    }

    let entries: [Entry]
    let buckets: [Bucket]
    let total: Int64?
    let turnCount: Int
    let range: String

    init(_ report: SessionUsageReport, today: Date, days: Int, project: String?, recent: Bool) {
        let dates = (1-days...0).map {
            UsageDay.key(today.addingTimeInterval(Double($0) * 86_400), timeZone: .gmt)
        }
        range = shortDay(dates[0]) + " – " + shortDay(report.today)
        var totals = [String: Int64]()
        var rows = [Entry]()
        for session in report.sessions where project == nil || session.project == project {
            let turns = session.turns.filter { dates[0] <= $0.day && $0.day <= report.today }
            if turns.isEmpty { continue }
            var amount: Int64 = 0
            for turn in turns {
                totals[turn.day, default: 0] += turn.tokens
                amount += turn.tokens
            }
            rows.append(Entry(session: session, turns: SessionUsageRow.combined(turns), total: amount))
        }
        entries = rows.sorted {
            if !recent && $0.total != $1.total { return $0.total > $1.total }
            if $0.latest != $1.latest { return $0.latest > $1.latest }
            return $0.id < $1.id
        }
        total = totals.isEmpty ? nil : totals.values.reduce(0, +)
        turnCount = rows.reduce(0) { $0 + $1.turns.count }
        let width = days == 7 ? 1 : days / 6
        buckets = stride(from: 0, to: days, by: width).map { index in
            let end = index + width - 1
            let amounts = dates[index...end].compactMap { totals[$0] }
            let start = shortDay(dates[index])
            let label = width == 1 ? start : start + "–" + shortDay(dates[end])
            return Bucket(id: start, range: label, total: amounts.isEmpty ? nil : amounts.reduce(0, +))
        }
    }
}

struct SessionUsageView: View, Equatable {
    static let splitWidth: CGFloat = 724
    let report: SessionUsageReport?

    var body: some View {
        if let report, let today = UsageDay.date(report.today) {
            SessionFilters(report: report, today: today)
        } else {
            ProgressView("正在统计会话用量…").frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

private struct SessionFilters: View {
    let report: SessionUsageReport
    let today: Date
    @SessionState private var days = 7
    @SessionState private var project: String?
    @SessionState private var recent = false

    var body: some View {
        let projects = Set(report.sessions.map(\.project)).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        let filter = project.flatMap { projects.contains($0) ? $0 : nil }
        let period = SessionPeriod(report, today: today, days: days, project: filter, recent: recent)
        SessionColumns(period: period, partial: report.partial, projects: projects,
                       days: $days, project: $project, recent: $recent)
            .onChange(of: projects) { project = filter }
    }
}

private struct SessionColumns: View {
    let period: SessionPeriod
    let partial: Bool
    let projects: [String]
    @Binding var days: Int
    @Binding var project: String?
    @Binding var recent: Bool
    @SessionState private var selection: String?

    var body: some View {
        let selected = period.entries.first { $0.id == selection }
        GeometryReader { bounds in
            let split = bounds.size.width >= SessionUsageView.splitWidth
            HStack(spacing: 0) {
                overview(current: split ? selected?.id ?? period.entries.first?.id : nil)
                    .frame(maxWidth: .infinity)
                    .opacity(!split && selected != nil ? 0 : 1)
                    .accessibilityHidden(!split && selected != nil)
                if split && !projects.isEmpty {
                    Divider()
                    if let entry = selected ?? period.entries.first {
                        SessionDetail(entry: entry, period: period)
                            .frame(maxWidth: .infinity).id(entry.id + period.range)
                    } else {
                        ContentUnavailableView("暂无会话明细", systemImage: "list.bullet.rectangle")
                            .frame(maxWidth: .infinity)
                    }
                }
            }
            .overlay {
                if !split, let selected {
                    SessionDetail(entry: selected, period: period) { selection = nil }
                }
            }
        }
        .onChange(of: days) { selection = nil }
        .onChange(of: project) { selection = nil }
    }

    private func overview(current: String?) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 0) {
                    Picker("会话统计范围", selection: $days) {
                        ForEach([7, 30, 90], id: \.self) { Text("近 \($0) 天").tag($0) }
                    }
                    .labelsHidden().pickerStyle(.segmented).fixedSize()
                    Spacer(minLength: 8)
                    Picker("项目", selection: $project) {
                        Text("全部项目").tag(nil as String?)
                        ForEach(projects, id: \.self) { Text($0).tag(Optional($0)) }
                    }
                    .labelsHidden().frame(minWidth: 90, maxWidth: 120, alignment: .trailing)
                    .help(project ?? "全部项目")
                }
                if partial {
                    Label("部分历史缺失，仅统计可核对的用量", systemImage: "info.circle")
                        .font(.callout).foregroundStyle(.secondary)
                }
                if period.entries.isEmpty {
                    ContentUnavailableView("所选范围暂无会话用量", systemImage: "chart.bar")
                } else {
                    SessionChart(period: period)
                        .id(period.range)
                    Divider()
                    HStack {
                        Text("会话排行").font(.title3.bold())
                        Spacer()
                        Picker("会话排序", selection: $recent) {
                            Text("用量从高到低").tag(false)
                            Text("最近活跃").tag(true)
                        }
                        .labelsHidden().fixedSize()
                    }
                    LazyVStack(spacing: 2) {
                        ForEach(Array(period.entries.enumerated()), id: \.element.id) { index, entry in
                            Button { selection = entry.id } label: {
                                ranking(entry, rank: index + 1, selected: current == entry.id)
                            }
                            .buttonStyle(.plain)
                            .help(entry.session.title + " · " + entry.total.formatted() + " Token")
                        }
                    }
                    .padding(.horizontal, -8)
                }
            }
            .padding(18)
        }
    }

    private func ranking(_ entry: SessionPeriod.Entry, rank: Int, selected: Bool) -> some View {
        HStack(spacing: 10) {
            Text(String(format: "%02d", rank)).monospacedDigit()
                .foregroundStyle(selected ? sessionTint : Color.secondary)
            VStack(spacing: 6) {
                HStack {
                    Text(entry.session.title).fontWeight(.medium)
                    Spacer(minLength: 4)
                    TokenAmount(entry.total).fontWeight(.semibold).fixedSize()
                }
                GeometryReader { bounds in
                    let ratio = Double(entry.total) / Double(max(1, period.total ?? 0))
                    Capsule().fill(.quaternary)
                        .overlay(alignment: .leading) {
                            Capsule().fill(sessionTint).frame(width: bounds.size.width * ratio).changingBar(ratio)
                        }
                }
                .frame(height: 4)
                HStack {
                    Text(entry.session.project)
                    Text("· \(entry.turns.count) 轮").changingNumber(entry.turns.count).fixedSize()
                    Spacer(minLength: 0)
                    Text(sessionShare(entry.total, of: period.total)).changingNumber(sessionShare(entry.total, of: period.total)).fixedSize()
                }
                .font(.callout).foregroundStyle(.secondary)
            }
            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
        }
        .lineLimit(1).padding(10).contentShape(Rectangle())
        .background(selected ? sessionTint.opacity(0.13) : .clear, in: .rect(cornerRadius: 12))
    }
}

private struct SessionChart: View {
    let period: SessionPeriod
    @SessionState private var selected: String?

    var body: some View {
        let current = period.buckets.first { $0.id == selected } ?? period.buckets.last
        let peak = Double(max(1, period.buckets.compactMap(\.total).max() ?? 0))
        VStack(spacing: 12) {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("会话总用量").foregroundStyle(.secondary)
                    TokenReading(value: period.total)
                }
                Spacer(minLength: 0)
                VStack(alignment: .trailing, spacing: 6) {
                    Text("\(period.entries.count) 个会话 · \(period.turnCount) 轮").changingNumber(period.turnCount)
                        .font(.callout).foregroundStyle(.secondary)
                    if let current {
                        Text(current.range + " · " + tokenCount(current.total))
                            .changingNumber(tokenCount(current.total))
                            .foregroundStyle(sessionTint).fontWeight(.semibold)
                    }
                }
                .lineLimit(1).minimumScaleFactor(0.75)
            }
            HStack(alignment: .bottom, spacing: 0) {
                ForEach(period.buckets) { bucket in
                    let active = bucket.id == current?.id
                    let label = bucket.range + " · " + (bucket.total?.formatted() ?? "-") + " Token"
                    Button { selected = bucket.id } label: {
                        VStack(spacing: 6) {
                            GeometryReader { bounds in
                                let ratio = Double(bucket.total ?? 0) / peak
                                UnevenRoundedRectangle(topLeadingRadius: 5, bottomLeadingRadius: 1,
                                                       bottomTrailingRadius: 1, topTrailingRadius: 5)
                                    .fill(sessionTint.opacity(active ? 0.95 : 0.46))
                                    .frame(width: bounds.size.width * 0.6,
                                           height: ratio == 0 ? 0 : max(2, bounds.size.height * ratio))
                                    .changingBar(ratio)
                                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                            }
                            .frame(height: 82)
                            Text(bucket.id).font(.caption).lineLimit(1)
                                .foregroundStyle(active ? sessionTint : Color.secondary)
                                .fontWeight(active ? .bold : .regular)
                                .minimumScaleFactor(0.75)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).help(label).accessibilityLabel(label)
                }
            }
            .background(alignment: .top) {
                VStack(spacing: 0) {
                    Divider()
                    Spacer()
                    Divider()
                    Spacer()
                    Divider()
                }
                .frame(height: 82)
            }
        }
    }
}

private struct SessionDetail: View {
    let entry: SessionPeriod.Entry
    let period: SessionPeriod
    var back: (() -> Void)? = nil

    var body: some View {
        VStack(spacing: 0) {
            if let back {
                Text("会话用量").font(.headline)
                    .frame(maxWidth: .infinity).frame(height: 44)
                    .overlay(alignment: .leading) {
                        Button(action: back) {
                            Label("会话排行", systemImage: "chevron.left")
                        }
                        .buttonStyle(.plain).foregroundStyle(sessionTint).padding(.leading, 18)
                    }
                Divider()
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(entry.session.title).font(.title2.bold()).lineLimit(3).help(entry.session.title)
                        HStack {
                            Label(entry.session.project, systemImage: "folder")
                                .lineLimit(1).help(entry.session.project)
                            Text("·  \(period.range)  ·  \(entry.turns.count) 轮").changingNumber(entry.turns.count).fixedSize()
                        }
                        .font(.callout).foregroundStyle(.secondary)
                    }
                    summary
                    HStack {
                        Text("每轮用量").font(.title3.bold())
                        Spacer()
                        Text("最近优先").font(.callout).foregroundStyle(.secondary)
                    }
                    LazyVStack(spacing: 0) {
                        ForEach(Array(entry.turns.enumerated()), id: \.element.id) { index, turn in
                            SessionTurnRow(turn: turn, number: entry.turns.count - index, first: index == 0)
                            Divider()
                        }
                    }
                    Text("依据 Mac 本地记录统计，缺失数据用「-」显示。")
                        .font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity)
                }
                .padding(18)
            }
        }
    }

    private var summary: some View {
        let portions = SessionPortion.breakdown(entry.turns)
        let average = Int64((Double(entry.total) / Double(entry.turns.count)).rounded())
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("本会话用量").foregroundStyle(.secondary)
                Spacer()
                Text("占所选范围 " + sessionShare(entry.total, of: period.total))
                    .changingNumber(sessionShare(entry.total, of: period.total)).foregroundStyle(sessionTint)
            }
            TokenReading(value: entry.total)
            GeometryReader { bounds in
                HStack(spacing: 0) {
                    ForEach(portions) { part in
                        if let count = part.count, count > 0 {
                            let ratio = Double(count) / Double(max(entry.total, 1))
                            Rectangle().fill(part.color)
                                .frame(width: bounds.size.width * ratio).changingBar(ratio)
                        }
                    }
                }
            }
            .frame(height: 11).background(.quaternary).clipShape(.rect(cornerRadius: 4))
            ForEach(portions) { part in
                HStack {
                    RoundedRectangle(cornerRadius: 3).fill(part.color).frame(width: 9, height: 9)
                    Text(part.id)
                    Spacer(minLength: 2)
                    TokenAmount(part.count).fontWeight(.semibold)
                    Text(sessionShare(part.count, of: entry.total))
                        .changingNumber(sessionShare(part.count, of: entry.total))
                        .foregroundStyle(.secondary).frame(width: 55, alignment: .trailing)
                }
            }
            Divider()
            HStack {
                Text("每轮平均用量")
                Spacer()
                TokenAmount(average, unit: true).fontWeight(.semibold)
            }
            .foregroundStyle(.secondary)
        }
        .monospacedDigit().lineLimit(1).minimumScaleFactor(0.75)
        .padding(15).background(.quaternary.opacity(0.6), in: .rect(cornerRadius: 14))
    }
}

private struct SessionTurnRow: View {
    let turn: SessionUsageTurn
    let number: Int
    let first: Bool
    @SessionState private var expanded: Bool?

    var body: some View {
        let open = expanded ?? first
        let stamp = Date(timeIntervalSince1970: Double(turn.timestamp) / 1_000)
        let time = shortDay(turn.day) + " " + stamp.formatted(date: .omitted, time: .shortened)
        VStack(alignment: .leading, spacing: 10) {
            Button { expanded = !open } label: {
                HStack {
                    Text(String(format: "%02d", number)).monospacedDigit().font(.caption)
                        .foregroundStyle(.secondary).padding(.horizontal, 5).padding(.vertical, 3)
                        .background(.quaternary, in: .rect(cornerRadius: 5))
                    Text(turn.title.isEmpty ? time : turn.title).lineLimit(1)
                    Spacer(minLength: 4)
                    TokenAmount(turn.tokens).fontWeight(.semibold).fixedSize()
                    Image(systemName: open ? "chevron.up" : "chevron.down")
                        .font(.caption).foregroundStyle(.secondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help([time, turn.title, turn.tokens.formatted() + " Token"].filter { !$0.isEmpty }.joined(separator: " · "))
            .accessibilityValue(open ? "已展开" : "已折叠")
            if open {
                let parts = SessionPortion.breakdown([turn])
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) {
                        ForEach(parts) { part in
                            HStack(spacing: 4) {
                                Circle().fill(part.color).frame(width: 6, height: 6)
                                Text(part.id)
                                TokenAmount(part.count).fontWeight(.medium)
                            }.fixedSize()
                        }
                    }
                    VStack(spacing: 5) {
                        ForEach(parts) { part in
                            HStack {
                                Circle().fill(part.color).frame(width: 6, height: 6)
                                Text(part.id)
                                Spacer()
                                TokenAmount(part.count).fontWeight(.medium)
                            }
                        }
                    }
                }
                .padding(.leading, 30).font(.callout).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 10)
    }
}
