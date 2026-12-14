import SwiftUI

private typealias OverviewState<T> = SwiftUI.State<T>

private func overviewTime(_ date: Date) -> String {
    date.formatted(.verbatim("\(month: .twoDigits)/\(day: .twoDigits) \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits)",
                            timeZone: .current, calendar: Calendar(identifier: .gregorian)))
}

private struct OverviewPortrait: View, Equatable {
    let badge: WebAvatarBadge?
    let photo: Data?
    let size: CGFloat

    var body: some View {
        Group {
            if let image = photo.flatMap(NSImage.init(data:)) ?? badge?.image(size: size) {
                Image(nsImage: image).resizable().scaledToFill()
            } else {
                Image(systemName: "person.crop.circle.fill").resizable().foregroundStyle(.secondary)
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle()).accessibilityHidden(true)
    }
}

private struct OverviewPercent: View {
    let value: Int
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Text("\(value)%").monospacedDigit()
            .contentTransition(.numericText(value: Double(value)))
            .animation(reduceMotion ? nil : .easeOut(duration: 0.24), value: value)
    }
}

struct AccountOverviewView: View {
    let overview: DashboardOverview
    let photos: [Int: Data]
    let showSpeed: () -> Void
    @OverviewState private var expiredOnly = false
    private var expired: Int { overview.accounts.filter(\.expired).count }

    var body: some View {
        GeometryReader { bounds in
            let compact = bounds.size.width < 575
            let padding: CGFloat = compact ? 14 : 22
            let reset = overview.showReset && (bounds.size.width >= 620 || !overview.showExpiry && !compact)
            let expiry = overview.showExpiry && bounds.size.width >= 495
            let quotaWidth: CGFloat = compact ? 89 : bounds.size.width < 690 ? 100 : 136
            ScrollView {
                VStack(alignment: .leading, spacing: 17) {
                    summary(compact: compact)
                    HStack(spacing: 8) {
                        Text("账号").font(.headline)
                        Text("\(overview.accounts.count)").foregroundStyle(.secondary).monospacedDigit()
                        Spacer()
                        if expired > 0 {
                            Button {
                                expiredOnly.toggle()
                            } label: {
                                Label(expiredOnly ? "显示全部" : "\(expired) 个账号授权失效", systemImage: expiredOnly ? "list.bullet" : "exclamationmark.triangle.fill")
                                    .font(.callout.weight(.medium))
                                    .foregroundStyle(expiredOnly ? Color.accentColor : .red)
                            }.buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 2)
                    if overview.accounts.isEmpty {
                        ContentUnavailableView("暂无账号", systemImage: "person.crop.circle")
                    } else {
                        VStack(spacing: 6) {
                            HStack(spacing: 12) {
                                Text("ChatGPT").frame(maxWidth: .infinity, alignment: .leading)
                                Text(overview.quotaTitle).frame(width: quotaWidth, alignment: .leading)
                                if reset { Text("下次重置").frame(width: 88, alignment: .leading) }
                                if expiry { Text("订阅日期").frame(width: 90, alignment: .leading) }
                                Color.clear.frame(width: 12, height: 1)
                            }.font(.caption).foregroundStyle(.secondary).padding(.horizontal, 12)
                            LazyVStack(spacing: 4) {
                                ForEach(overview.accounts) { row in
                                    if !expiredOnly || expired == 0 || row.expired {
                                        OverviewAccountRow(row: row, photo: photos[row.id], showAvatar: overview.showAvatars,
                                                           reset: reset, expiry: expiry, quotaWidth: quotaWidth)
                                            .equatable()
                                    }
                                }
                            }
                        }
                    }
                }
                .frame(maxWidth: 1020, alignment: .leading)
                .padding(.horizontal, padding)
                .padding(.vertical, 18)
                .frame(maxWidth: .infinity)
            }
        }
        .onChange(of: expired) { _, count in if count == 0 { expiredOnly = false } }
    }

    private func summary(compact: Bool) -> some View {
        Group {
            if compact {
                VStack(alignment: .leading, spacing: 12) {
                    account
                    Divider()
                    HStack(spacing: 16) {
                        status.frame(maxWidth: .infinity, alignment: .leading)
                        Divider().frame(height: 42)
                        speed.frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            } else {
                HStack(spacing: 18) {
                    account.frame(maxWidth: .infinity, alignment: .leading)
                    Divider().frame(height: 48)
                    status.frame(width: 130, alignment: .leading)
                    Divider().frame(height: 48)
                    speed.frame(width: 128, alignment: .leading)
                }
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 15)
        .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 14))
    }

    private var account: some View {
        HStack(spacing: 11) {
            if let row = overview.current, overview.showAvatars {
                OverviewPortrait(badge: row.badge, photo: photos[row.id], size: 38).equatable()
            }
            VStack(alignment: .leading, spacing: 5) {
                Text("当前账号").font(.callout).foregroundStyle(.secondary)
                if let row = overview.current {
                    Text(row.name).font(.headline).lineLimit(1).truncationMode(.middle).help(row.name)
                    HStack(spacing: 4) {
                        if !row.plan.isEmpty { Text(row.plan).lineLimit(1) }
                        if row.expired {
                            Text("授权失效").foregroundStyle(.red)
                        } else if let quota = row.quota {
                            Text("\(quota.label)剩余")
                            OverviewPercent(value: quota.remaining).fontWeight(.semibold)
                        } else { Text("额度未知") }
                    }.font(.callout).foregroundStyle(.secondary).lineLimit(1)
                } else { Text("未登录").font(.headline) }
            }
        }
    }

    private var status: some View {
        let state = overview.status
        return VStack(alignment: .leading, spacing: 4) {
            Text("当前状态").font(.callout).foregroundStyle(.secondary)
            HStack(spacing: 6) {
                Image(systemName: state.kind.symbol).foregroundStyle(state.kind.tint)
                Text(state.title)
            }.font(.title3.weight(.semibold))
            Text(state.caption).font(.caption).monospacedDigit().foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.84)
        }
    }

    private var speed: some View {
        Button(action: showSpeed) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Text("实时速率")
                    Image(systemName: "chevron.right").font(.caption2.weight(.bold))
                }.font(.callout).foregroundStyle(.secondary)
                HStack(alignment: .firstTextBaseline, spacing: 3) {
                    if overview.estimated && overview.rate != nil { Text("≈").foregroundStyle(.secondary) }
                    SpeedReading(value: overview.rate).font(.system(size: 22, weight: .bold, design: .rounded))
                    Text("t/s").font(.callout).foregroundStyle(.secondary)
                }
                .lineLimit(1).minimumScaleFactor(0.75)
            }.contentShape(Rectangle())
        }.buttonStyle(.plain).help("查看生成速度")
    }
}

private struct OverviewAccountRow: View, Equatable {
    let row: DashboardOverview.Account
    let photo: Data?
    let showAvatar: Bool
    let reset: Bool
    let expiry: Bool
    let quotaWidth: CGFloat
    @OverviewState private var expanded = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.row == rhs.row && lhs.photo == rhs.photo && lhs.showAvatar == rhs.showAvatar &&
            lhs.reset == rhs.reset && lhs.expiry == rhs.expiry && lhs.quotaWidth == rhs.quotaWidth
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.16)) { expanded.toggle() }
            } label: {
                HStack(spacing: 12) {
                    identity.frame(maxWidth: .infinity, alignment: .leading)
                    quota.frame(width: quotaWidth, alignment: .leading)
                    if reset {
                        Text(row.expired ? "–" : row.quota?.reset.map(overviewTime) ?? "–")
                            .frame(width: 88, alignment: .leading)
                    }
                    if expiry { date.frame(width: 90, alignment: .leading) }
                    Image(systemName: "chevron.right").font(.caption.weight(.semibold))
                        .rotationEffect(.degrees(expanded ? 90 : 0))
                        .foregroundStyle(.secondary).frame(width: 12)
                }
                .font(.callout).monospacedDigit().lineLimit(1)
                .padding(.horizontal, 12).padding(.vertical, 10).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint(expanded ? "收起账号明细" : "展开账号明细")
            if expanded {
                Divider().padding(.horizontal, 12)
                details.padding(.horizontal, 12).padding(.vertical, 11)
            }
        }
        .background((row.expired ? Color.red : row.current ? .accentColor : .primary)
            .opacity(row.expired || row.current ? 0.09 : expanded ? 0.055 : 0.025), in: RoundedRectangle(cornerRadius: 10))
        .overlay { if row.current { RoundedRectangle(cornerRadius: 10).strokeBorder(Color.accentColor.opacity(0.35), lineWidth: 1) } }
    }

    private var identity: some View {
        HStack(spacing: 9) {
            if showAvatar {
                OverviewPortrait(badge: row.badge, photo: photo, size: 30).equatable()
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(row.name).font(.body.weight(row.current ? .semibold : .medium))
                    .truncationMode(.middle).help(row.name)
                HStack(spacing: 5) {
                    if row.current { CurrentAccountBadge() }
                    let text = [row.plan, row.expired ? "请重新授权" : row.subtitle].filter { !$0.isEmpty }.joined(separator: " · ")
                    Text(text).font(.caption).foregroundStyle(.secondary).help(text)
                }
            }
        }
    }

    @ViewBuilder private var date: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(row.day ?? (row.pending ? "待核对" : "–"))
                .foregroundStyle(row.day == nil ? .secondary : .primary)
            if let message = row.reminder { Text(message).font(.caption).foregroundStyle(.orange) }
            else if row.day != nil && row.dayTitle == "订阅续费" { Text("续费日").font(.caption).foregroundStyle(.secondary) }
        }
        .help(row.dayTitle + " " + (row.day ?? (row.pending ? "待核对" : "–")))
    }

    @ViewBuilder private var quota: some View {
        if row.expired {
            Label("授权失效", systemImage: "exclamationmark.triangle.fill")
                .font(.callout.weight(.semibold)).foregroundStyle(.red)
        } else if let value = row.quota {
            VStack(spacing: 5) {
                HStack {
                    OverviewPercent(value: value.remaining).fontWeight(.semibold)
                    Spacer(minLength: 3)
                    Text(value.label).font(.caption).foregroundStyle(.secondary)
                }
                GeometryReader { bounds in
                    Capsule().fill(.quaternary)
                        .overlay(alignment: .leading) {
                            Capsule().fill(value.remaining < 10 ? Color.orange : .teal)
                                .frame(width: bounds.size.width * CGFloat(value.remaining) / 100)
                                .animation(reduceMotion ? nil : .easeOut(duration: 0.24), value: value.remaining)
                        }
                }.frame(height: 4)
            }
        } else { Text("–").foregroundStyle(.secondary) }
    }

    private var details: some View {
        Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 7) {
            GridRow {
                Text(row.dayTitle).foregroundStyle(.secondary)
                Text(row.day ?? (row.pending ? "待核对" : "–"))
                if let reminder = row.reminder { Text(reminder).foregroundStyle(.orange) }
            }
            if !row.expired {
                ForEach(row.windows.indices, id: \.self) { i in
                    let window = row.windows[i]
                    GridRow {
                        Text("\(window.label)剩余").foregroundStyle(.secondary)
                        OverviewPercent(value: window.remaining)
                        if let date = window.reset { Text(overviewTime(date) + " 重置") }
                    }
                }
                if let credits = row.credits {
                    GridRow {
                        Text("可用重置").foregroundStyle(.secondary)
                        Text("\(credits) 次")
                        if let date = row.nextExpiry { Text("最早到期 " + overviewTime(date)) }
                    }
                }
                if let date = row.updated {
                    GridRow {
                        Text("额度更新").foregroundStyle(.secondary)
                        Text(overviewTime(date))
                    }
                }
            }
        }
        .font(.callout).monospacedDigit()
    }
}
