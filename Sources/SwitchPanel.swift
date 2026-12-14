import AppKit
import SwiftUI
import UniformTypeIdentifiers

private struct AccountDrag: Codable, Transferable {
    let id: Int
    static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: UTType(exportedAs: "local.switchly.account-row", conformingTo: .data))
            .visibility(.ownProcess)
    }
}

// Use the standard State property wrapper on Command Line Tools installations that
// ship the SwiftUI SDK without the optional SwiftUIMacros compiler plug-in.
private typealias PanelState<Value> = SwiftUI.State<Value>

enum PanelSlotState: Equatable {
    case ready, exhausted, unknown, expired
}

struct PanelQuota: Equatable {
    var remaining: Int
    var window: String
    var reset: Date? = nil
    var minutes: Int? = nil
}

struct PanelSlot: Identifiable, Equatable {
    let id: Int
    var pinned = false
    var email: String? = nil
    var subtitle: String = ""
    var primary: PanelQuota? = nil
    var secondary: PanelQuota? = nil
    var state: PanelSlotState = .unknown
    var hasAuthorization = false
    var authorizationExpired: Bool { hasAuthorization && state == .expired }
    var avatarURL: URL? = nil
    var webAvatarBadge: WebAvatarBadge? = nil
    var webStatus: WebSignInStatus = .unknown
    var subscriptionExpiresAt: Date? = nil
    var subscriptionExpiryIsManual = false
    var subscriptionIsRenewal = false
    var subscriptionPending = false
    var billingState: BillingStatus = .pending
    var plan: String? = nil
    var updatedAt: Date? = nil
    var resetCredits: CodexResetCredits?
    var resetCreditsReadAt: Date?

    var number: String { String(format: "%02d", id) }
    func quota(for period: QuotaPeriod) -> PanelQuota? {
        [primary, secondary].compactMap { $0 }.first { period.matches($0.minutes) }
    }

    var planLabel: String {
        guard let raw = plan?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return "档位未知" }
        switch raw.lowercased() {
        case "free": return "免费"
        case "go": return "Go"
        case "plus": return "Plus"
        case "prolite": return "10X"
        case "pro": return "20X"
        case "promax": return "50X"
        case "team": return "Team"
        case "business": return "Business"
        case "self_serve_business_prolite": return "Self Serve Business ProLite"
        case "self_serve_business_usage_based": return "Self Serve Business Usage Based"
        case "edu", "education": return "Edu"
        case "edu_plus": return "Edu Plus"
        case "edu_pro": return "Edu Pro"
        case "enterprise", "ent26", "hc": return "Enterprise"
        case "enterprise_cbp_automation": return "Enterprise (Automation)"
        case "enterprise_cbp_usage_based": return "Enterprise CBP Usage Based"
        case "sci": return "Academic Researchers"
        case "sci_plus": return "Academic Researchers Plus"
        case "unknown": return "档位未知"
        default: return raw
        }
    }

    func subscriptionTitle(on now: Date) -> String {
        if subscriptionPending { return "订阅日期" }
        if subscriptionIsRenewal { return "订阅续费" }
        guard subscriptionExpiresAt != nil, !subscriptionExpiryIsManual else { return "订阅到期" }
        return isPreviousSubscriptionPeriod(on: now) ? "上期有效至" : "本期有效至"
    }

    func isPreviousSubscriptionPeriod(on now: Date) -> Bool {
        guard let date = subscriptionExpiresAt else { return false }
        return !subscriptionExpiryIsManual && !subscriptionIsRenewal && date < Calendar.current.startOfDay(for: now)
    }

    func subscriptionReminder(on now: Date, calendar: Calendar = .current) -> String? {
        guard let date = subscriptionExpiresAt,
              let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now),
                                                 to: calendar.startOfDay(for: date)).day,
              (0...3).contains(days) else { return nil }
        let when = days == 0 ? "今天" : days == 1 ? "明天" : "\(days) 天后"
        return when + (subscriptionIsRenewal ? "续费" : "到期")
    }

    var subscriptionDay: String? {
        subscriptionExpiresAt?.formatted(.verbatim("\(year: .defaultDigits)-\(month: .twoDigits)-\(day: .twoDigits)",
                                                  timeZone: .current, calendar: Calendar(identifier: .gregorian)))
    }

    func displayName(hideAddress: Bool, abbreviate: Bool = false) -> String {
        guard !hideAddress, let email, let separator = email.lastIndex(of: "@"),
              separator != email.startIndex else { return "账号 " + number }
        if !abbreviate { return email }
        let name = email[..<separator]
        return String(name.prefix(name.count > 2 ? 2 : 1)) + "••" + String(email[separator...])
    }
}

@MainActor
struct SwitchPanel: View {
    @ObservedObject var model: AppModel
    @ObservedObject var updater: SwitchlyUpdater
    var showUsage: () -> Void = {}
    var showSettings: () -> Void = {}
    @PanelState private var rate: Double?
    @PanelState private var sampleStamp: Int64?
    @PanelState private var estimating = false
    @AppStorage("hideAccountAddresses") private var hideAccountAddresses = false
    @AppStorage("quotaPeriod") private var period = QuotaPeriod.automatic
    @AppStorage("showResetTime") private var showResetTime = true
    @AppStorage("showExpiryDate") private var showExpiryDate = true
    @AppStorage("currentAccountFirst") private var currentFirst = false
    private var quotaWidth: CGFloat { showResetTime ? 126 : 82 }
    private var dateWidth: CGFloat { showExpiryDate ? 82 : 0 }
    private var orderedSlots: [PanelSlot] {
        guard currentFirst, let current = model.slots.first(where: { $0.id == model.currentSlot }) else { return model.slots }
        return [current] + model.slots.filter { $0.id != current.id }
    }

    @PanelState private var collapsedSlot: Int?
    @PanelState private var dropTarget: Int?
    @PanelState private var removal: AccountRemovalTarget?

    private var expired: [PanelSlot] { orderedSlots.filter(\.authorizationExpired) }

    @ViewBuilder private var expirationNotice: some View {
        if let first = expired.first {
            Button {
                let index = expired.firstIndex { $0.id == model.selectedSlot }
                let slot = index.map { expired[($0 + 1) % expired.count] } ?? first
                collapsedSlot = nil
                model.selectSlot(slot.id)
            } label: {
                HStack {
                    Label("\(expired.count) 个账号授权失效", systemImage: "exclamationmark.triangle.fill")
                        .font(.callout.bold())
                    Spacer()
                    Text("查看账号").font(.caption)
                    Image(systemName: "chevron.right").font(.caption)
                }
                .foregroundStyle(.red).padding(.horizontal, 10).padding(.vertical, 7)
                .background(.red.opacity(0.09), in: RoundedRectangle(cornerRadius: 8))
            }
            .buttonStyle(.plain).disabled(model.busy)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            header
            if model.slots.isEmpty {
                emptyState
            } else {
                expirationNotice
                if let recommendation = model.recommendation,
                   let slot = model.slots.first(where: { $0.id == recommendation.accountID }) {
                    recommendationButton(recommendation, slot: slot)
                }
                accountList
            }
            if let notice = model.notice, !notice.isEmpty {
                Label {
                    Text(notice).textSelection(.enabled).lineLimit(5).help(notice)
                } icon: {
                    Image(systemName: "info.circle")
                }
                .font(.callout)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 4)
            }
            Divider()
            if let issue = model.removalNotice {
                Text(issue).foregroundStyle(.red).font(.caption).lineLimit(3)
            }
            footer
        }
        .padding(13)
        .frame(width: 486)
        .fixedSize(horizontal: false, vertical: true)
        .background(PanelKeyboardInput { handleKey($0) }.frame(width: 0, height: 0))
        .onChange(of: model.selectedSlot) { _, _ in collapsedSlot = nil }
        .accessibilityIdentifier("gpt20x.switchPanel")
        .alert("从 Switchly 删除账号？", isPresented: Binding(
            get: { removal != nil }, set: { if !$0 { removal = nil } }
        ), presenting: removal) { target in
            Button("取消", role: .cancel) {}
            Button("删除", role: .destructive) {
                guard model.removalTarget(target.id) == target else { return }
                model.removeAccount(target.id)
            }.disabled(model.busy || model.removalTarget(target.id) != target)
        } message: { target in
            let name = model.slots.first { $0.id == target.id }?.displayName(hideAddress: hideAccountAddresses)
            Text("将删除 \(name ?? "该账号") 在 Switchly 中的授权、网页数据、用量缓存和验证器密钥。请先备份验证器密钥。不会注销 ChatGPT 账号或关闭双重验证。")
        }
    }

    private var header: some View {
        HStack(spacing: 3) {
            Text("Switchly · 账号切换").font(.title3.weight(.semibold))
            Spacer()
            let due = model.slots.filter { $0.subscriptionReminder(on: .now) != nil }
                .sorted { ($0.subscriptionExpiresAt ?? .distantFuture) < ($1.subscriptionExpiresAt ?? .distantFuture) }
            let webAlerts = model.slots.filter { $0.webStatus.requiresLogin }
            if !due.isEmpty || !webAlerts.isEmpty {
                Menu {
                    if !due.isEmpty {
                        Section("订阅提醒") {
                            ForEach(due) { slot in
                                Button(slot.displayName(hideAddress: hideAccountAddresses) + " · " + (slot.subscriptionReminder(on: .now) ?? "")) {
                                    model.selectSlot(slot.id)
                                    collapsedSlot = nil
                                }.disabled(model.busy)
                            }
                        }
                    }
                    if !webAlerts.isEmpty {
                        Section("网页版登录") {
                            ForEach(webAlerts) { slot in
                                Button(slot.displayName(hideAddress: hideAccountAddresses) + " · " + slot.webStatus.label) {
                                    model.openAccountWebsite(slot.id, login: true)
                                }
                            }
                        }
                    }
                } label: {
                    Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.orange)
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .accessibilityLabel("账号提醒").help("账号提醒")
            }
            Button(action: showUsage) {
                HStack(spacing: 5) {
                    Image(systemName: "chart.bar").font(.system(size: 14, weight: .medium))
                        .overlay(alignment: .topTrailing) {
                            if let sampleStamp {
                                SpeedSignal(sample: sampleStamp, active: true).scaleEffect(0.74).offset(x: 2, y: -3)
                            }
                        }
                    if estimating { Text("≈").font(.caption) }
                    SpeedReading(value: rate, placeholder: "–")
                        .font(.callout.weight(.semibold)).monospacedDigit()
                    Text("Token/s").font(.caption).foregroundStyle(Color(nsColor: .secondaryLabelColor))
                }
                .padding(.horizontal, 7).frame(height: 26)
                .background(.quaternary, in: Capsule())
            }
            .buttonStyle(.plain)
            .foregroundStyle(rate == nil ? Color.secondary : Color.accentColor)
            .accessibilityLabel("仪表盘")
            .accessibilityValue(rate.map { (estimating ? "约 " : "") + String(format: "%.1f Token/s", $0) } ?? "暂无采样")
            .help(estimating ? "正文流速估算 · 打开仪表盘" : "最近生成速度 · 打开仪表盘")
            .task(id: model.panelVisible) {
                guard model.panelVisible else { rate = nil; sampleStamp = nil; estimating = false; return }
                let dashboard = model.makeUsageDashboard()
                while !Task.isCancelled {
                    let report: GenerationSpeed
                    if dashboard.samplingSpeedOnMac, let latest = dashboard.speed {
                        report = latest
                    } else { report = await dashboard.sampleSpeed() }
                    guard !Task.isCancelled else { return }
                    rate = report.latestRate()
                    estimating = rate != nil && report.mostRecent?.estimating == true
                    sampleStamp = report.mostRecent?.pulseStamp()
                    try? await Task.sleep(for: report.sampleInterval)
                }
            }
            if model.refreshing {
                ProgressView().controlSize(.small).frame(width: 28, height: 28).help("正在刷新额度")
            } else {
                symbolButton("arrow.clockwise", label: "核对本机 Codex 登录与额度") { model.refresh() }
                    .disabled(model.busy)
                    .keyboardShortcut("r", modifiers: .command)
            }
            Menu {
                Button("设置…", action: showSettings).keyboardShortcut(",", modifiers: .command)
                Button("检查更新", action: updater.check)
                    .disabled(updater.state.checking || updater.state.installing)
                Divider()
                Button("刷新账号与额度", action: model.refresh)
                    .disabled(model.busy || model.refreshing)
                Divider()
                Button("退出 Switchly") { NSApp.terminate(nil) }
                    .keyboardShortcut("q")
                    .disabled(model.isSwitching || updater.state.installing)
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.system(size: 16, weight: .medium))
                    .frame(width: 28, height: 28)
            }
            .menuIndicator(.hidden)
            .menuStyle(.borderlessButton)
            .fixedSize()
            .accessibilityLabel("更多操作")
            .help("更多操作")
        }
        .padding(.horizontal, 4)
    }

    private func symbolButton(_ symbol: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .medium))
                .frame(width: 28, height: 28)
        }
        .buttonStyle(.borderless)
        .foregroundStyle(.secondary)
        .accessibilityLabel(label)
        .help(label)
    }

    private var emptyState: some View {
        VStack(spacing: 6) {
            Image(systemName: "person.crop.circle")
                .font(.system(size: 31, weight: .light))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text("尚无账号").font(.headline)
            Text("本机 Codex 登录后，账号会自动出现在这里。")
                .font(.callout).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 20)
    }

    private var quotaTitle: String {
        if period != .automatic { return period.title + "剩余" }
        let labels = Set(model.slots.compactMap { $0.quota(for: .automatic)?.window }.filter { !$0.isEmpty })
        if labels.count == 1, let label = labels.first { return label + "剩余" }
        return "额度剩余"
    }

    private func recommendationButton(_ recommendation: AccountRecommendation, slot: PanelSlot) -> some View {
        let name = slot.displayName(hideAddress: hideAccountAddresses)
        let reason: String
        switch recommendation.reason {
        case .remaining(let percent):
            reason = percent.map { "可用额度剩余 \($0)%" } ?? "已确认有可用额度"
        case .resetCredit(let count, let expiry):
            let credits = "有 \(count) 次可用重置"
            reason = expiry.map { credits + " · 最早到期 " + Self.monthDayTime($0) } ?? credits
        case .scheduled(let date):
            reason = "预计最早恢复 · " + Self.monthDayTime(date)
        }
        return Button {
            collapsedSlot = nil
            model.selectSlot(slot.id)
        } label: {
            HStack(spacing: 9) {
                Image(systemName: "lightbulb").foregroundStyle(Color.accentColor)
                VStack(alignment: .leading, spacing: 2) {
                    Text("推荐账号 · " + name).font(.callout.weight(.semibold))
                    Text(model.quotaStoppedConversation ? "当前任务因额度用尽停止 · " + reason : reason)
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 9).padding(.vertical, 6)
            .background(.quaternary, in: RoundedRectangle(cornerRadius: 7))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(model.busy)
        .accessibilityHint("展开推荐账号详情")
        .help("查看推荐账号")
    }

    fileprivate static func monthDayTime(_ date: Date) -> String {
        date.formatted(.verbatim("\(month: .twoDigits)/\(day: .twoDigits) \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits)",
                                 timeZone: .current, calendar: Calendar(identifier: .gregorian)))
    }

    @ViewBuilder
    private var accountList: some View {
        let title = quotaTitle
        if model.slots.count > 6 {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 2, pinnedViews: [.sectionHeaders]) {
                        Section {
                            rows(quotaTitle: title)
                        } header: {
                            columnTitles(title).background(.regularMaterial)
                        }
                    }
                }
                .frame(height: 370)
                .onAppear {
                    if let selected = model.selectedSlot { proxy.scrollTo(selected) }
                }
                .onChange(of: model.selectedSlot) { _, selection in
                    if let selection { proxy.scrollTo(selection) }
                }
            }
        } else {
            VStack(spacing: 2) {
                columnTitles(title)
                rows(quotaTitle: title)
            }
        }
    }

    private func columnTitles(_ quotaTitle: String) -> some View {
        HStack(spacing: 9) {
            Text("账号（\(model.slots.count)）").changingNumber(model.slots.count).frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 0) {
                Text(quotaTitle)
                if showResetTime {
                    Spacer(minLength: 2)
                    Text("下次重置")
                }
            }.frame(width: quotaWidth, alignment: .leading)
            if showExpiryDate { Text("到期日期").frame(width: dateWidth, alignment: .leading) }
            Color.clear.frame(width: 16, height: 1)
        }
        .lineLimit(2)
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 9)
        .padding(.top, 3)
        .padding(.bottom, 2)
    }

    private func rows(quotaTitle: String) -> some View {
        ForEach(orderedSlots) { slot in
            let followsLogin = currentFirst && slot.id == model.currentSlot
            let pinned = slot.pinned || followsLogin
            AccountRow(
                slot: slot,
                pinned: pinned,
                current: model.currentSlot == slot.id,
                selected: model.selectedSlot == slot.id,
                expanded: model.selectedSlot == slot.id && collapsedSlot != slot.id,
                hideAddress: hideAccountAddresses,
                quota: slot.quota(for: period),
                showResetTime: showResetTime,
                quotaWidth: quotaWidth,
                dateWidth: dateWidth,
                showQuotaPeriod: quotaTitle == "额度剩余",
                browsers: model.loginBrowsers,
                activate: { activate(slot.id) },
                saveExpiry: { date, renewal in model.setManualExpiry(date, for: slot.id, renewal: renewal) },
                authorize: { model.authorizeAccount(slot.id, using: $0) },
                openWebsite: { model.openAccountWebsite(slot.id, login: slot.subscriptionPending && slot.billingState == .login) },
                switchAccount: { model.switchAccount(slot.id, waitForTask: $0) }
            )
            .contextMenu {
                Button {
                    if followsLogin { currentFirst = false }
                    if !followsLogin || slot.pinned { model.setPinned(!pinned, for: slot.id) }
                } label: {
                    Label(pinned ? "取消置顶" : "置顶", systemImage: pinned ? "pin.slash" : "pin")
                }
                Divider()
                Button(role: .destructive) { removal = model.removalTarget(slot.id) } label: {
                    Label("从 Switchly 删除…", systemImage: "trash")
                }
            }
            .dropDestination(for: AccountDrag.self) { payload, _ in
                guard let id = payload.first?.id, id != slot.id, !followsLogin,
                      !(currentFirst && model.currentSlot == id),
                      model.slots.first(where: { $0.id == id })?.pinned == slot.pinned else { return false }
                model.moveAccount(id, to: slot.id)
                return true
            } isTargeted: { over in
                if over && !followsLogin { dropTarget = slot.id }
                else if dropTarget == slot.id { dropTarget = nil }
            }
            .overlay {
                if dropTarget == slot.id {
                    RoundedRectangle(cornerRadius: 9).strokeBorder(Color.accentColor, lineWidth: 1.5)
                        .allowsHitTesting(false)
                }
            }
            .disabled(model.busy)
        }
    }

    private var footer: some View {
        HStack(spacing: 8) {
            if model.busy {
                ProgressView().controlSize(.small)
                Text(model.isSwitching ? model.switchProgress : "正在授权账号…").font(.callout).foregroundStyle(.secondary)
                Spacer()
                if model.waitingForTask {
                    Button("取消等待", action: model.cancelOperation)
                } else if !model.isSwitching {
                    if model.canShareLoginLink {
                        Button("复制链接") { model.useLoginLink(.copyLink) }
                            .help("复制本次登录链接")
                        Menu("用浏览器打开") {
                            BrowserCommands(browsers: model.loginBrowsers, use: model.useLoginLink)
                        }
                        .fixedSize()
                        .help("在所选浏览器打开本次登录链接")
                    }
                    Button("取消", action: model.cancelOperation).keyboardShortcut(.cancelAction)
                }
            } else if updater.state.installing {
                symbolButton("gearshape", label: "设置…", action: showSettings)
                UpdateProgressView(update: updater.state)
            } else {
                symbolButton("gearshape", label: "设置…", action: showSettings)
                if updater.showFeedback, let message = updater.state.message {
                    if updater.state.checking {
                        ProgressView().controlSize(.small)
                    }
                    Text(message).font(.callout).foregroundStyle(.secondary).lineLimit(2)
                } else if let version = updater.state.availableVersion {
                    Button("更新至 \(version) 并重启", action: updater.install)
                        .buttonStyle(.borderedProminent)
                        .disabled(updater.state.checking)
                }
                Spacer()
                LoginMenu(title: "添加账号…", symbol: "plus", browsers: model.loginBrowsers,
                          defaultShortcut: KeyboardShortcut("n", modifiers: .command)) { destination in
                    model.addAccount(using: destination)
                }
            }
        }
        .padding(.horizontal, 4)
    }

    private func activate(_ id: Int) {
        if model.selectedSlot == id { collapsedSlot = collapsedSlot == id ? nil : id }
        model.activate(id)
    }

    private func handleKey(_ event: NSEvent) -> Bool {
        guard !model.busy else { return false }
        let disallowed: NSEvent.ModifierFlags = [.command, .control, .option, .shift]
        let modifiers = event.modifierFlags.intersection(disallowed)
        if modifiers == .command, event.charactersIgnoringModifiers == "," {
            showSettings()
            return true
        }
        if modifiers == .command, event.charactersIgnoringModifiers?.lowercased() == "n" {
            model.addAccount()
            return true
        }
        guard modifiers.isEmpty else { return false }
        let options = orderedSlots
        guard !options.isEmpty else { return false }
        switch event.keyCode {
        case 36, 76:
            guard let selected = model.selectedSlot, options.contains(where: { $0.id == selected }) else { return false }
            activate(selected)
            return true
        case 125, 126:
            let delta = event.keyCode == 125 ? 1 : -1
            let index = options.firstIndex { $0.id == model.selectedSlot } ?? (delta == 1 ? -1 : 0)
            let next = (index + delta + options.count) % options.count
            model.selectSlot(options[next].id)
            return true
        default:
            guard let key = event.charactersIgnoringModifiers, key.count == 1,
                  let digit = Int(key), options.indices.contains(digit - 1) else { return false }
            model.selectSlot(options[digit - 1].id)
            return true
        }
    }
}

private struct BrowserCommands: View {
    let browsers: [LoginBrowser]
    var defaultShortcut: KeyboardShortcut? = nil
    let use: (LoginDestination) -> Void

    var body: some View {
        Button("内置浏览器") { use(.builtIn) }
            .keyboardShortcut(defaultShortcut)
        Button("系统默认浏览器") { use(.systemDefault) }
        ForEach(browsers, id: \.id) { browser in
            Button(browser.name) { use(.browser(browser)) }
        }
    }
}

private struct LoginMenu: View {
    let title: String
    let symbol: String
    let browsers: [LoginBrowser]
    var defaultShortcut: KeyboardShortcut? = nil
    let use: (LoginDestination) -> Void

    @ViewBuilder private var choices: some View {
        BrowserCommands(browsers: browsers, defaultShortcut: defaultShortcut, use: use)
        Divider()
        Button { use(.copyLink) } label: { Label("复制登录链接", systemImage: "doc.on.doc") }
    }

    var body: some View {
        Menu { choices } label: { Label(title, systemImage: symbol) } primaryAction: { use(.builtIn) }
        .fixedSize()
        .help("在网页版打开，或从菜单选择浏览器")
    }
}

private struct AccountRow: View {
    let slot: PanelSlot
    let pinned: Bool
    let current: Bool
    let selected: Bool
    let expanded: Bool
    let hideAddress: Bool
    let quota: PanelQuota?
    let showResetTime: Bool
    let quotaWidth: CGFloat
    let dateWidth: CGFloat
    let showQuotaPeriod: Bool
    let browsers: [LoginBrowser]
    let activate: () -> Void
    let saveExpiry: (Date?, Bool) -> Void
    let authorize: (LoginDestination) -> Void
    let openWebsite: () -> Void
    let switchAccount: (Bool) -> Void
    @PanelState private var confirmingSwitch = false
    @PanelState private var hovered = false
    @AppStorage("showAccountAvatars") private var showAvatars = true
    @AppStorage("showAccountPlan") private var showPlan = true
    @Environment(\.colorSchemeContrast) private var contrast

    private var metadata: String {
        let access = current || slot.authorizationExpired ? "" : slot.hasAuthorization ? "已授权" : "已记录"
        let status = switch slot.state {
        case .exhausted: "额度用尽"
        case .expired: "请重新授权"
        default: slot.subtitle == "可用" ? "" : slot.subtitle
        }
        return [showPlan ? slot.planLabel : "", access, status].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private var identity: some View {
        HStack(spacing: 8) {
            if showAvatars {
                AccountAvatar(url: hideAddress ? nil : slot.avatarURL, badge: hideAddress ? nil : slot.webAvatarBadge)
            }
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Text(slot.displayName(hideAddress: hideAddress))
                        .font(.body.weight(current ? .bold : .medium)).lineLimit(1).minimumScaleFactor(0.8).truncationMode(.middle)
                        .help(slot.displayName(hideAddress: hideAddress))
                    if pinned {
                        Image(systemName: "pin.fill").font(.caption2).foregroundStyle(.secondary).help("已置顶")
                    }
                }
                HStack(spacing: 5) {
                    if current { CurrentAccountBadge() }
                    if !metadata.isEmpty {
                        Text(metadata).font(.caption).foregroundStyle(.secondary).lineLimit(1).help(metadata)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var spokenDetails: String {
        var parts = [String]()
        if slot.authorizationExpired { parts.append("授权失效") }
        for value in [slot.primary, slot.secondary].compactMap({ $0 }) {
            parts.append("\(value.window)剩余 \(value.remaining)%")
            if let reset = value.reset { parts.append("重置于 " + SwitchPanel.monthDayTime(reset)) }
        }
        parts.append(slot.subscriptionTitle(on: .now) + "，" + (slot.subscriptionDay ?? (slot.subscriptionPending ? slot.billingState.message : "未提供")))
        return parts.joined(separator: "，")
    }

    @ViewBuilder private var quotaStatus: some View {
        if slot.authorizationExpired {
            Label("授权失效", systemImage: "exclamationmark.triangle.fill")
                .font(.caption.bold()).foregroundStyle(.red).fixedSize()
        } else {
            QuotaCell(quota: quota, showPeriod: showQuotaPeriod, showResetTime: showResetTime, updatedAt: slot.updatedAt)
        }
    }

    private var rowBackground: Color {
        if slot.authorizationExpired { return Color.red.opacity(selected ? 0.12 : 0.065) }
        if selected { return Color.accentColor.opacity(0.10) }
        if hovered { return Color.secondary.opacity(0.09) }
        return current ? Color.green.opacity(0.075) : .clear
    }

    var body: some View {
        VStack(spacing: 0) {
            Button(action: activate) {
                HStack(spacing: 9) {
                    identity
                    quotaStatus.frame(width: quotaWidth, alignment: .leading)
                    if dateWidth > 0 { subscriptionCell.frame(width: dateWidth, alignment: .leading) }
                    Image(systemName: expanded ? "chevron.down" : "chevron.right")
                        .font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                        .frame(width: 16)
                }
                .padding(.horizontal, 9)
                .frame(minHeight: 45)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .draggable(AccountDrag(id: slot.id)) { identity.padding(8).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 9)) }
            .onHover { hovered = $0 }
            .accessibilityLabel((pinned ? "已置顶，" : "") + (current ? "当前登录，" : "") + slot.displayName(hideAddress: hideAddress) + "，" + metadata)
            .accessibilityValue(spokenDetails)
            .accessibilityAddTraits(selected ? .isSelected : [])
            .accessibilityHint(expanded ? "收起账号详情" : "展开账号详情")
            if expanded {
                Divider().padding(.horizontal, 10)
                VStack(alignment: .leading, spacing: 8) {
                    AccountDetails(slot: slot, saveExpiry: saveExpiry)
                    actions.onDisappear { confirmingSwitch = false }
                }
                .padding(.horizontal, 12).padding(.vertical, 8)
            }
        }
        .background(rowBackground, in: RoundedRectangle(cornerRadius: 9))
        .overlay {
            if selected {
                RoundedRectangle(cornerRadius: 9)
                    .strokeBorder(Color.accentColor.opacity(contrast == .increased ? 0.9 : 0.35))
                    .allowsHitTesting(false)
            }
        }
    }

    @ViewBuilder
    private var actions: some View {
        let authorized = slot.hasAuthorization && slot.state != .expired
        if confirmingSwitch && authorized && !current {
            if slot.state == .exhausted {
                Text("目标账号额度已用尽。").font(.callout).foregroundStyle(.secondary)
            }
            HStack(spacing: 6) {
                Spacer(minLength: 0)
                Button("取消") { confirmingSwitch = false }.keyboardShortcut(.cancelAction)
                Button("立即切换") { confirm(wait: false) }
                Button("任务结束后切换") { confirm(wait: true) }
                    .buttonStyle(.borderedProminent)
            }
            .lineLimit(1)
        } else {
            HStack(spacing: 8) {
                Button(slot.subscriptionPending && slot.billingState == .login ? "登录网页版" : "打开网页版", action: openWebsite)
                LoginMenu(title: authorized || slot.authorizationExpired ? "重新授权…" : "授权此账号…",
                          symbol: "person.badge.key", browsers: browsers, use: authorize)
                if !current && authorized {
                    Spacer(minLength: 0)
                    Button("切换并重开 ChatGPT") { confirmingSwitch = true }
                    .buttonStyle(.borderedProminent)
                    .help("重开后，未发送的文字和附件可能丢失。")
                }
            }
            .lineLimit(1)
        }
    }

    private func confirm(wait: Bool) {
        confirmingSwitch = false
        switchAccount(wait)
    }

    @ViewBuilder
    private var subscriptionCell: some View {
        if let day = slot.subscriptionDay {
            let previous = slot.isPreviousSubscriptionPeriod(on: .now)
            VStack(alignment: .leading, spacing: 2) {
                Text(day).font(.callout).changingNumber(day).lineLimit(1)
                    .foregroundStyle(previous ? .secondary : .primary)
                if let reminder = slot.subscriptionReminder(on: .now) {
                    Label(reminder, systemImage: "clock").font(.caption2.weight(.semibold)).foregroundStyle(.orange)
                        .lineLimit(1).fixedSize()
                } else if slot.subscriptionIsRenewal {
                    Text("续费日").font(.caption2).foregroundStyle(.secondary)
                } else if previous {
                    Text("上期").font(.caption2).foregroundStyle(.secondary)
                }
            }
            .help(slot.subscriptionTitle(on: .now) + " " + day + (slot.subscriptionExpiryIsManual ? "（手动）" : ""))
        } else if slot.subscriptionPending {
            Text(slot.billingState.message).font(.callout)
                .foregroundStyle(slot.billingState == .login || slot.billingState == .mismatch ? Color.orange : .secondary)
                .lineLimit(1).minimumScaleFactor(0.9)
                .help(slot.billingState == .login || slot.billingState == .mismatch ? "登录该账号的网页版以核对本期账单" : "刷新账号以重新核对本期账单")
        } else {
            Text("—").foregroundStyle(.secondary).help("未提供订阅日期")
        }
    }
}

private struct AccountDetails: View {
    let slot: PanelSlot
    let saveExpiry: (Date?, Bool) -> Void
    @PanelState private var editing = false

    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            Grid(alignment: .leading, horizontalSpacing: 9, verticalSpacing: 6) {
                GridRow {
                    Text(slot.subscriptionTitle(on: context.date)).foregroundStyle(.secondary)
                    if let date = slot.subscriptionExpiresAt, let day = slot.subscriptionDay {
                        Text(day).changingNumber(day)
                        let distance = subscriptionDistance(to: date, from: context.date)
                        Text(distance).changingNumber(distance)
                            .foregroundStyle(.secondary)
                        if slot.subscriptionExpiryIsManual {
                            editButton("手动", icon: "pencil")
                        } else { editButton("编辑", icon: "pencil") }
                    } else {
                        Text(slot.subscriptionPending ? slot.billingState.message : "未提供")
                            .foregroundStyle(.secondary)
                        editButton("填写日期", icon: "calendar.badge.plus").gridCellColumns(2)
                    }
                }
                if slot.primary == nil && slot.secondary == nil {
                    GridRow {
                        Text("额度重置").foregroundStyle(.secondary)
                        Text("未提供").foregroundStyle(.secondary).gridCellColumns(3)
                    }
                }
                if let quota = slot.primary { quotaDetail(quota, now: context.date) }
                if let quota = slot.secondary { quotaDetail(quota, now: context.date) }
                if let credits = slot.resetCredits, let readAt = slot.resetCreditsReadAt,
                   context.date.timeIntervalSince(readAt) <= 300 {
                    GridRow {
                        Text("可用重置").foregroundStyle(.secondary)
                        Text("\(credits.count(at: context.date)) 次").changingNumber(credits.count(at: context.date))
                        if let expiry = credits.nextExpiry(after: context.date) {
                            Text("最早到期 " + SwitchPanel.monthDayTime(expiry)).changingNumber(expiry).foregroundStyle(.secondary)
                                .gridCellColumns(2)
                        }
                    }
                }
            }
            .font(.callout).monospacedDigit()
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .popover(isPresented: $editing, arrowEdge: .bottom) {
            SubscriptionEditor(slot: slot) { date, renewal in
                saveExpiry(date, renewal)
                editing = false
            } cancel: { editing = false }
        }
    }

    private func editButton(_ title: String, icon: String) -> some View {
        Button { editing = true } label: { Label(title, systemImage: icon) }
            .buttonStyle(.link)
            .help("编辑手动记录的订阅日期")
            .accessibilityLabel("编辑手动记录的订阅日期")
    }

    private func quotaDetail(_ quota: PanelQuota, now: Date) -> some View {
        GridRow {
            Text(quota.window + "重置").foregroundStyle(.secondary)
            if let reset = quota.reset {
                Text(reset.formatted(.dateTime.month(.twoDigits).day(.twoDigits).hour().minute())).changingNumber(reset)
                let distance = resetDistance(to: reset, from: now)
                Text(distance).changingNumber(distance).foregroundStyle(.secondary)
            } else {
                Text("未提供").foregroundStyle(.secondary).gridCellColumns(2)
            }
            Text("余 \(quota.remaining)%").changingNumber(quota.remaining).foregroundStyle(.secondary)
        }
    }

    private func subscriptionDistance(to date: Date, from now: Date) -> String {
        let calendar = Calendar.current
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now),
                                           to: calendar.startOfDay(for: date)).day ?? 0
        if days == 0 { return "今天" }
        return days > 0 ? "还有 \(days) 天" : "\(-days) 天前"
    }

    private func resetDistance(to date: Date, from now: Date) -> String {
        let minutes = max(0, Int(ceil(date.timeIntervalSince(now) / 60)))
        if minutes == 0 { return "已到重置时间" }
        if minutes >= 1440 {
            let hours = minutes % 1440 / 60
            return "还有 \(minutes / 1440) 天" + (hours > 0 ? " \(hours) 小时" : "")
        }
        if minutes >= 60 {
            let remainder = minutes % 60
            return "还有 \(minutes / 60) 小时" + (remainder > 0 ? " \(remainder) 分" : "")
        }
        return "还有 \(minutes) 分钟"
    }
}

private struct SubscriptionEditor: View {
    let slot: PanelSlot
    let save: (Date?, Bool) -> Void
    let cancel: () -> Void
    @PanelState private var renewal: Bool
    @PanelState private var date: Date

    init(slot: PanelSlot, save: @escaping (Date?, Bool) -> Void, cancel: @escaping () -> Void) {
        self.slot = slot
        self.save = save
        self.cancel = cancel
        _renewal = State(initialValue: slot.subscriptionIsRenewal)
        _date = State(initialValue: slot.subscriptionExpiresAt ?? Date())
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("手动记录订阅日期").font(.headline)
            Picker("日期类型", selection: $renewal) {
                Text("到期日").tag(false)
                Text("续费日").tag(true)
            }.pickerStyle(.segmented).labelsHidden()
            DatePicker(renewal ? "续费日期" : "到期日期", selection: $date, displayedComponents: .date)
            HStack {
                if slot.subscriptionExpiryIsManual {
                    Button("清除") { save(nil, false) }.buttonStyle(.link)
                }
                Spacer()
                Button("取消", action: cancel).keyboardShortcut(.cancelAction)
                Button("保存") { save(date, renewal) }.keyboardShortcut(.defaultAction)
            }
        }.padding(14).frame(width: 256)
    }
}

private struct QuotaCell: View {
    let quota: PanelQuota?
    let showPeriod: Bool
    let showResetTime: Bool
    let updatedAt: Date?

    var body: some View {
        if let quota {
            let percent = max(0, min(100, quota.remaining))
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 2) {
                    Text("\(percent)%").font(.callout.weight(.medium)).changingNumber(percent)
                    if showResetTime {
                        Spacer(minLength: 2)
                        Text(quota.reset.map(SwitchPanel.monthDayTime) ?? "-")
                            .changingNumber(quota.reset)
                            .font(.caption.monospacedDigit()).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                HStack(spacing: 5) {
                    if showPeriod {
                        Text(quota.window).font(.caption2).foregroundStyle(.secondary).fixedSize()
                    }
                    GeometryReader { geometry in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Color.secondary.opacity(0.2))
                            Capsule().fill(percent < 10 ? Color.orange : Color.teal)
                                .frame(width: geometry.size.width * CGFloat(percent) / 100)
                                .changingBar(percent)
                        }
                    }.frame(height: 4)
                }
            }
            .help([
                quota.reset.map { quota.window + "重置于 " + $0.formatted(date: .abbreviated, time: .shortened) },
                updatedAt.map { "上次读取 " + $0.formatted(date: .abbreviated, time: .shortened) }
            ].compactMap { $0 }.joined(separator: "\n"))
        } else {
            Text("-").foregroundStyle(.secondary).accessibilityLabel("未提供该周期额度")
        }
    }
}

/// Scope arrow and number shortcuts to the actual popover, including when another app is active.
/// Ordinary text entry, sheets, and the system's menu tracking keep their native behavior.
private struct PanelKeyboardInput: NSViewRepresentable {
    var handler: @MainActor (NSEvent) -> Bool

    final class KeyView: NSView {
        var handler: (@MainActor (NSEvent) -> Bool)?
        private var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, let window = self.window, window.isVisible,
                      event.window === window, window.attachedSheet == nil,
                      !(window.firstResponder is NSTextView) else { return event }
                return self.handler?(event) == true ? nil : event
            }
        }

        func stop() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }
    }

    func makeNSView(context: Context) -> KeyView {
        let view = KeyView()
        view.handler = handler
        return view
    }

    func updateNSView(_ view: KeyView, context: Context) { view.handler = handler }
    static func dismantleNSView(_ view: KeyView, coordinator: ()) { view.stop() }
}
