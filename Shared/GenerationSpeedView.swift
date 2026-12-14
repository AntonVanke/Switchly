import SwiftUI

private typealias SpeedState<T> = SwiftUI.State<T>

private let speedTint = Color(nsColor: NSColor(name: nil) { appearance in
    appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        ? NSColor(srgbRed: 0.33, green: 0.84, blue: 0.75, alpha: 1)
        : NSColor(srgbRed: 0, green: 0.60, blue: 0.54, alpha: 1)
})
private let speedWarning = Color(nsColor: NSColor(name: nil) { appearance in
    appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        ? NSColor(srgbRed: 1, green: 0.73, blue: 0.36, alpha: 1)
        : NSColor(srgbRed: 0.65, green: 0.30, blue: 0.03, alpha: 1)
})

private func rateText(_ value: Double?) -> String {
    guard let value else { return "-" }
    return String(format: "%.1f", value)
}

private func speedDifference(_ value: Double?, _ base: Double?) -> String {
    guard let value, let base, base > 0 else { return "-" }
    let diff = (value / base - 1) * 100
    return abs(diff) < 0.05 ? "0.0%" : String(format: "%+.1f%%", diff)
}

private func modelTitle(_ id: String) -> String {
    if id == "unknown" { return "未知模型" }
    let parts = id.split(separator: "-", maxSplits: 2)
    guard parts.count >= 2, parts[0].lowercased() == "gpt" else { return id }
    return "GPT-" + parts[1] + (parts.count == 3 ? " " + parts[2].prefix(1).uppercased() + parts[2].dropFirst() : "")
}

private func recency(_ milliseconds: Int64, _ now: Date) -> String {
    let seconds = Int(now.timeIntervalSince1970) - Int(milliseconds / 1000)
    if seconds < 2 { return "刚刚" }
    if seconds < 60 { return "\(seconds) 秒前" }
    if seconds < 3600 { return "\(seconds / 60) 分钟前" }
    if seconds < 86400 { return "\(seconds / 3600) 小时前" }
    return "\(seconds / 86400) 天前"
}

struct SpeedReading: View {
    let value: Double?
    var placeholder = "-"
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack(alignment: value == nil ? .center : .trailing) {
            Text("000.0").hidden().accessibilityHidden(true)
            Text(value == nil ? placeholder : rateText(value))
                .contentTransition(reduceMotion ? .identity : .numericText(value: value ?? 0))
                .animation(reduceMotion || value == nil ? nil : .easeOut(duration: 0.34), value: value)
        }
        .monospacedDigit()
        .lineLimit(1)
    }
}

struct SpeedSignal: View {
    let sample: Int64?
    let active: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @SpeedState private var expanded = false

    var body: some View {
        Circle().fill(active ? speedTint : Color.secondary)
            .frame(width: 7, height: 7)
            .overlay {
                if sample != nil, !reduceMotion {
                    Circle().stroke(speedTint, lineWidth: 1.2)
                        .scaleEffect(expanded ? 2.3 : 1)
                        .opacity(expanded ? 0 : 0.6)
                }
            }
            .accessibilityHidden(true)
            .task(id: sample) {
                guard sample != nil, !reduceMotion else { return }
                for _ in 0..<2 {
                    expanded = false
                    do { try await Task.sleep(for: .milliseconds(40)) } catch { return }
                    withAnimation(.easeOut(duration: 0.82)) { expanded = true }
                    do { try await Task.sleep(for: .milliseconds(860)) } catch { return }
                }
            }
    }
}

struct GenerationSpeedView: View {
    let report: GenerationSpeed?
    @SpeedState private var modelID: String?
    @SpeedState private var hour: Int64?
    @SpeedState private var info = false
    @SpeedState private var output: Bool?

    private var showOutput: Bool {
        guard let report, report.generated?.isEmpty == false else { return false }
        return report.models.isEmpty || (output ?? report.prefersOutput)
    }

    private var rows: [GenerationSpeed.Model] {
        (showOutput ? report?.generated : report?.models) ?? []
    }

    var body: some View {
        if let report, let model = rows.first(where: { $0.id == modelID }) ?? rows.first {
            GeometryReader { bounds in
                ScrollView {
                    if bounds.size.width >= 638 {
                        HStack(alignment: .top, spacing: 0) {
                            overview(report, model)
                                .frame(width: min(395, bounds.size.width * 0.47))
                            Divider()
                            trend(report, model)
                        }
                        .frame(minHeight: bounds.size.height, alignment: .top)
                    } else {
                        VStack(spacing: 0) {
                            overview(report, model)
                            Divider()
                            trend(report, model)
                        }
                    }
                }
            }
        } else if report?.indexing == false {
            ContentUnavailableView("暂无生成速度", systemImage: "waveform.path.ecg",
                                   description: Text("等待本机记录带有 Token 计数和时长的回复。"))
        } else {
            ProgressView("正在统计生成速度…").frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func overview(_ report: GenerationSpeed, _ model: GenerationSpeed.Model) -> some View {
        TimelineView(.periodic(from: .now, by: 1)) { time in
            VStack(alignment: .leading, spacing: 15) {
                if report.generated?.isEmpty == false && !report.models.isEmpty {
                    Picker("统计范围", selection: Binding(get: { showOutput }, set: { output = $0 })) {
                        Text("模型输出").tag(true)
                        Text("回复正文").tag(false)
                    }
                    .pickerStyle(.segmented).labelsHidden()
                }
                HStack(spacing: 8) {
                    SpeedSignal(sample: model.pulseStamp(), active: time.date.timeIntervalSince1970 - Double(model.lastAt)/1000 < 900)
                    Text(model.estimating == true ? "正文流速 · 估算" :
                        ((model.sampleCount ?? 1) > 1 ? "近 \(model.sampleCount ?? 1) 段" : "最近一段") + " · " + recency(model.lastAt, time.date))
                    Spacer()
                    Button { info.toggle() } label: { Image(systemName: "info.circle") }
                        .buttonStyle(.plain).accessibilityLabel("统计口径")
                        .popover(isPresented: $info) {
                            Text("「模型输出」含推理、工具调用参数和正文。「回复正文」只计可见文本。流式估算不计入历史。\n\n用实际 Token 数除以生成用时，排除工具执行和等待。仅统计至少 0.5 秒的有效片段，连续短片段按用时加权。\n\n基线取图表前 7 天，至少 5 段、200 Token。近 15 分钟至少 3 段、100 Token，且均速比基线低 20% 以上时标记偏慢。")
                                .frame(width: 270).fixedSize(horizontal: false, vertical: true).padding()
                        }
                }
                .font(.callout).foregroundStyle(.secondary)
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    SpeedReading(value: model.latest).font(.system(size: 42, weight: .bold)).minimumScaleFactor(0.62)
                    Text("Token/s").foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                    if model.slower {
                        Text("近期偏慢").foregroundStyle(speedWarning).font(.callout.bold())
                            .padding(6).background(.orange.opacity(0.13), in: RoundedRectangle(cornerRadius: 8))
                    }
                }
                .lineLimit(1)
                HStack {
                    Text(modelTitle(model.id)).font(.headline).lineLimit(1).help(model.id)
                    Spacer()
                    Text(model.source.label).font(.callout).foregroundStyle(.secondary)
                }
                HStack(spacing: 8) {
                    metric("24 小时均速", rateText(model.day.rate))
                    Divider()
                    metric("7 天基线", rateText(model.baseline))
                    Divider()
                    metric("较基线", speedDifference(model.estimating == true ? nil : model.latest, model.baseline))
                }
                .padding(12).frame(height: 73).background(.secondary.opacity(0.09), in: RoundedRectangle(cornerRadius: 13))
                HStack {
                    Text("模型速度").font(.headline)
                    Spacer()
                    Text("Token/s · 较基线").font(.callout).foregroundStyle(.secondary)
                }.padding(.top, 7)
                VStack(spacing: 2) {
                    ForEach(rows) { row in
                        let selected = row.id == model.id
                        Button {
                            modelID = row.id
                            hour = nil
                        } label: {
                            HStack(spacing: 6) {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(modelTitle(row.id)).fontWeight(.semibold).lineLimit(1).minimumScaleFactor(0.8)
                                    Text(recency(row.lastAt, time.date)).font(.caption).foregroundStyle(.secondary)
                                }.frame(maxWidth: .infinity, alignment: .leading)
                                SpeedPlot(values: row.hours.map(\.rate)).frame(width: 51, height: 24)
                                SpeedReading(value: row.latest).frame(width: 40, alignment: .trailing)
                                Text(speedDifference(row.estimating == true ? nil : row.latest, row.baseline))
                                    .foregroundStyle(row.slower ? speedWarning : Color.primary)
                                    .frame(width: 58, alignment: .trailing)
                            }
                            .font(.callout.weight(.medium)).lineLimit(1).minimumScaleFactor(0.72)
                            .padding(9).contentShape(Rectangle())
                            .background(selected ? speedTint.opacity(0.12) : .clear, in: RoundedRectangle(cornerRadius: 10))
                        }
                        .buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
                        .help(row.id + " · " + row.source.label)
                    }
                }
            }
            .monospacedDigit().padding(16)
        }
    }

    private func metric(_ name: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(name).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.title3.weight(.semibold)).changingNumber(value)
        }
        .frame(maxWidth: .infinity, alignment: .leading).lineLimit(1).minimumScaleFactor(0.72)
    }

    private func trend(_ report: GenerationSpeed, _ model: GenerationSpeed.Model) -> some View {
        let index = hour.map { min(23, max(0, Int(($0 - report.hourStart) / 3600))) } ?? 23
        let slot = model.hours[index]
        let label = report.labels[index]
        let change = speedDifference(slot.rate, model.baseline)
        let select: (Int) -> Void = { value in
            hour = value == 23 ? nil : report.hourStart + Int64(value) * 3600
        }
        return VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("每小时平均生成速度").font(.headline)
                Spacer()
                Text("近 24 小时").font(.callout).foregroundStyle(.secondary)
            }
            HStack(spacing: 6) {
                Capsule().fill(speedTint).frame(width: 17, height: 3)
                Text(modelTitle(model.id)).lineLimit(1)
                Capsule().fill(Color.secondary).frame(width: 14, height: 1).padding(.leading, 6)
                Text("7 天基线")
            }
            .font(.callout).foregroundStyle(.secondary)
            SpeedPlot(values: model.hours.map(\.rate), baseline: model.baseline,
                      labels: report.labels, selected: index, select: select)
                .frame(height: 197)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("每小时平均生成速度")
                .accessibilityValue(label + " " + rateText(slot.rate) + " Token/s")
                .accessibilityAdjustableAction { direction in
                    select(max(0, min(23, index + (direction == .increment ? 1 : -1))))
                }
            HStack(spacing: 10) {
                Text("Token/s").font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button { select(index - 1) } label: { Image(systemName: "chevron.left").frame(width: 18, height: 18) }
                    .disabled(index == 0).accessibilityLabel("上一小时")
                Text(label + "–" + label.prefix(2) + ":59").fontWeight(.semibold)
                Button { select(index + 1) } label: { Image(systemName: "chevron.right").frame(width: 18, height: 18) }
                    .disabled(index == 23).accessibilityLabel("下一小时")
            }
            .buttonStyle(.bordered).buttonBorderShape(.circle)
            detail("时段均速", slot.rate == nil ? "-" : rateText(slot.rate) + " Token/s")
            detail("较 7 天基线", change, warn: (slot.rate ?? 0) > 0 && (slot.rate ?? 0) < (model.baseline ?? 0) * 0.8)
            VStack(spacing: 11) {
                HStack {
                    Text("输出 Token")
                    Spacer()
                    TokenAmount(slot.milliseconds > 0 ? slot.tokens : nil).fontWeight(.semibold)
                }
                Divider()
            }
            detail("生成用时", slot.milliseconds > 0 ? rateText(Double(slot.milliseconds) / 1000) + " 秒" : "-")
            detail("近 15 分钟均速", model.recent.rate == nil ? "-" : rateText(model.recent.rate) + " Token/s", warn: model.slower)
        }
        .monospacedDigit().padding(17)
    }

    private func detail(_ label: String, _ text: String, warn: Bool = false) -> some View {
        VStack(spacing: 11) {
            HStack {
                Text(label)
                Spacer()
                Text(text).fontWeight(.semibold).changingNumber(text).foregroundStyle(warn ? speedWarning : .primary)
            }
            Divider()
        }
    }
}

private struct SpeedPlot: View {
    let values: [Double?]
    var baseline: Double?
    var labels: [String] = []
    var selected: Int?
    var select: ((Int) -> Void)?

    var body: some View {
        let full = selected != nil
        let pad: CGFloat = full ? 31 : 2
        let right: CGFloat = full ? 8 : 2
        let top: CGFloat = full ? 12 : 3
        let high = max(baseline ?? 0, values.compactMap { $0 }.max() ?? 0)
        let ceiling = full ? max(20, ceil(high * 1.08 / 20) * 20) : max(1, high)
        let floor = full ? 0 : (values.compactMap { $0 }.min() ?? 0) * 0.96
        GeometryReader { proxy in
            let width = max(1, proxy.size.width - pad - right)
            let bottom = proxy.size.height - (full ? 25 : 3)
            let x: (Int) -> CGFloat = { pad + CGFloat($0) * width / 23 }
            let y: (Double) -> CGFloat = { bottom - ($0 - floor) * (bottom - top) / max(0.01, ceiling - floor) }
            Canvas { context, _ in
                if full {
                    for i in 0...4 {
                        let value = Double(i) * ceiling / 4
                        var axis = Path()
                        axis.move(to: .init(x: pad, y: y(value)))
                        axis.addLine(to: .init(x: pad + width, y: y(value)))
                        context.stroke(axis, with: .color(.secondary.opacity(0.2)), lineWidth: 1)
                        context.draw(Text(String(Int(value))).font(.caption2).foregroundStyle(.secondary),
                                     at: .init(x: pad - 7, y: y(value)), anchor: .trailing)
                    }
                    for i in [0, 6, 12, 18, 23] {
                        context.draw(Text(labels[i]).font(.caption2).foregroundStyle(.secondary),
                                     at: .init(x: x(i), y: bottom + 16),
                                     anchor: i == 0 ? .leading : i == 23 ? .trailing : .center)
                    }
                    if let baseline {
                        var base = Path()
                        base.move(to: .init(x: pad, y: y(baseline)))
                        base.addLine(to: .init(x: pad + width, y: y(baseline)))
                        context.stroke(base, with: .color(.secondary), style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
                    }
                    if let selected {
                        var mark = Path()
                        mark.move(to: .init(x: x(selected), y: top))
                        mark.addLine(to: .init(x: x(selected), y: bottom))
                        context.stroke(mark, with: .color(.secondary.opacity(0.4)), lineWidth: 1)
                    }
                }
                var index = 0
                while index < values.count {
                    guard let value = values[index] else { index += 1; continue }
                    let begin = index
                    var line = Path()
                    line.move(to: .init(x: x(index), y: y(value)))
                    while index + 1 < values.count, let next = values[index + 1] {
                        index += 1
                        line.addLine(to: .init(x: x(index), y: y(next)))
                    }
                    if index == begin {
                        let r: CGFloat = full ? 2.8 : 1.4
                        context.fill(Path(ellipseIn: .init(x: x(index)-r, y: y(value)-r, width: 2*r, height: 2*r)),
                                     with: .color(speedTint))
                    } else {
                        if full {
                            var area = line
                            area.addLine(to: .init(x: x(index), y: bottom))
                            area.addLine(to: .init(x: x(begin), y: bottom))
                            area.closeSubpath()
                            context.fill(area, with: .linearGradient(Gradient(colors: [speedTint.opacity(0.24), .clear]),
                                                                       startPoint: .zero, endPoint: .init(x: 0, y: bottom)))
                        }
                        context.stroke(line, with: .color(speedTint), style: StrokeStyle(lineWidth: full ? 2.4 : 1.5, lineJoin: .round))
                    }
                    index += 1
                }
                if let selected, let value = values[selected] {
                    let point = Path(ellipseIn: .init(x: x(selected)-5, y: y(value)-5, width: 10, height: 10))
                    context.fill(point, with: .color(speedTint))
                    context.stroke(point, with: .color(.init(nsColor: .windowBackgroundColor)), lineWidth: 2)
                }
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                select?(max(0, min(23, Int(((value.location.x - pad) * 23 / width).rounded()))))
            }, including: full ? .all : .none)
        }
    }
}
