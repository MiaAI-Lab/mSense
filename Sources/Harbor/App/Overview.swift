import Charts
import SwiftUI

struct Overview: View {
    @Environment(Monitor.self) var model
    @Environment(Workspace.self) var ui
    @Environment(\.compact) var compact
    @Environment(\.narrow) var narrow
    var gateways: [Row] { model.rows[.gateways] ?? [] }
    var services: [Row] { model.rows[.services] ?? [] }
    var rules: [Row] { model.customRules }
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HealthCard()
            UpdateBanner()
            GlassEffectContainer(spacing: 12) {
                LazyVGrid(
                    columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: compact ? 2 : 4), spacing: 12
                ) {
                    metric(.devices, "Devices", model.rows[.devices]?.count, "seen recently", .ice)
                    metric(
                        .rules, "Rules", model.rows[.rules].map { _ in rules.count },
                        "\(rules.filter(\.isEnabled).count) enabled", .iris)
                    metric(
                        .interfaces, "Interfaces", model.rows[.interfaces]?.count,
                        "\(model.carrying) with traffic", .accent)
                    metric(
                        .services, "Services", model.rows[.services]?.count,
                        "\(services.filter { $0.flag("running") }.count) running", .lime)
                }
            }
            Traffic().panel(20)
            let layout =
                compact
                ? AnyLayout(VStackLayout(spacing: 16)) : AnyLayout(HStackLayout(alignment: .top, spacing: 16))
            layout {
                VStack(alignment: .leading, spacing: 14) {
                    Heading(title: "Gateways", action: "View all") { ui.go(.gateways) }
                    if gateways.isEmpty {
                        EmptyCard(image: "network", title: "No gateways", hint: "No status data has been reported.")
                    }
                    ForEach(Array(gateways.prefix(4).enumerated()), id: \.offset) { i, item in
                        if i > 0 { Divider() }
                        gateway(item)
                    }
                }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).panel()
                Appliance().frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).panel()
            }.fixedSize(horizontal: false, vertical: true)
        }
    }
    func gateway(_ item: Row) -> some View {
        Button {
            ui.inspect(.gateways, item)
        } label: {
            VStack(alignment: .leading, spacing: 13) {
                HStack(spacing: Touch.size(11, 14)) {
                    IconBox(name: "network", tint: Health.online(item) ? .lime : .amber)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(item.field("name")).fontWeight(.semibold)
                        Text(item.field("address")).smallText()
                    }
                    Spacer()
                    Badge(
                        title: Health.gatewayState(item), tone: Health.online(item) ? .lime : .amber,
                        icon: "circle.fill")
                }
                HStack(spacing: 10) {
                    stat("Latency", item.field("delay", "rtt"))
                    stat("Jitter", item.field("stddev"))
                    stat("Packet loss", item.field("loss"))
                }
            }.contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
    func stat(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).smallText()
            Text(value).monospacedDigit().fontWeight(.semibold)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
    func metric(_ target: SectionID, _ label: String, _ amount: Int?, _ note: String, _ color: Color) -> some View {
        Button {
            ui.go(target)
        } label: {
            HStack(spacing: narrow ? 12 : 13) {
                IconBox(name: target.icon, tint: color, size: narrow ? 36 : 42)
                VStack(alignment: .leading, spacing: 1) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(amount.map(String.init) ?? "—")
                            .font(.ui(25, .semibold, design: .rounded)).monospacedDigit()
                            .foregroundStyle(Color.ink).contentTransition(.numericText())
                        if !narrow { Text(label).font(.ui(13, .semibold)).foregroundStyle(Color.ink) }
                    }
                    if narrow { Text(label).font(.ui(13, .semibold)).foregroundStyle(Color.ink) }
                    Text(note).smallText()
                }.lineLimit(1).minimumScaleFactor(0.8)
                Spacer(minLength: 0)
            }.padding(Touch.size(14, 16)).frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(RoundedRectangle(cornerRadius: Touch.size(20, Touch.card)))
        }.buttonStyle(.plain).modifier(TileSurface())
            .accessibilityElement(children: .combine)
    }
}

/// Glass on the Mac. On iPhone and iPad the same card as everything below it.
private struct TileSurface: ViewModifier {
    func body(content: Content) -> some View {
        if Touch.on { content.panel(0) } else { content.glazed(.regular.interactive(), in: .rect(cornerRadius: 20)) }
    }
}

/// The first thing you see: a plain answer, then the next useful step.
struct HealthCard: View {
    @Environment(Monitor.self) var model
    @Environment(Workspace.self) var ui
    @AppStorage("auto") private var auto = true
    @Environment(\.narrow) private var narrow
    private var live: Bool {
        #if DEBUG && os(iOS)
            model.live || Shots.posing
        #else
            model.live
        #endif
    }
    var body: some View {
        let health = model.health
        Adaptive(spacing: 18) {
            HStack(spacing: narrow ? 14 : 18) {
            Image(systemName: health.icon).symbolRenderingMode(.hierarchical)
                .font(.ui(34, .semibold)).foregroundStyle(health.tone)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: narrow ? 60 : 70, height: narrow ? 60 : 70).glazed(.regular.tint(health.tone.opacity(0.16)), in: .circle)
            VStack(alignment: .leading, spacing: 6) {
                Text(health.headline).font(.ui(25, .bold)).tracking(-0.5).foregroundStyle(Color.ink)
                Text(health.detail).font(.ui(13.5)).foregroundStyle(Color.dim).lineLimit(3)
                    .textSelection(.enabled)
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    if live {
                        Image(systemName: auto ? "dot.radiowaves.left.and.right" : "pause.fill")
                        Text(auto ? "Live · Updated" : "Paused · Updated")
                        UpdatedTime()
                    } else {
                        Image(systemName: "sparkles")
                        Text("Sample data. Changes never reach a real firewall.")
                    }
                }.font(.ui(12, .medium)).foregroundStyle(live && auto ? Color.dim : Color.amber)
            }
            Spacer(minLength: narrow ? 0 : 8)
            }
            action(health).buttonSizing(narrow ? .flexible : .automatic).environment(\.tall, narrow)
        }.padding(.vertical, 8)
    }
    @ViewBuilder func action(_ health: Health) -> some View {
        if !live {
            Button(model.previewMode ? "Return to firewall" : "Connect firewall") {
                if model.previewMode { Task { await model.returnFromDemo() } } else { ui.sheet = .settings }
            }.buttonStyle(Primary())
        } else if health.level == .offline {
            HStack {
                Button("Settings") { ui.sheet = .settings }.buttonStyle(Quiet())
                Button("Try again") { Task { await model.reload() } }.buttonStyle(Primary()).disabled(model.fetching)
            }
        } else if health.level == .attention {
            let target = (model.rows[.gateways] ?? []).contains { !Health.online($0) }
                ? .gateways : model.issuesByName.first { $0 != .overview } ?? .gateways
            Button("Take a look") { ui.go(target) }.buttonStyle(Primary())
        } else {
            Button("Live log", systemImage: "waveform.path.ecg") { ui.go(.logs) }.buttonStyle(Quiet())
        }
    }
}

/// The time of the last reading. On its own, because it changes with every one.
struct UpdatedTime: View {
    @Environment(Monitor.self) private var model
    var section: SectionID?
    var body: some View {
        if let section {
            if let read = model.lastRead[section] {
                Text("· Updated " + read.formatted(date: .omitted, time: .standard)).smallText().monospacedDigit()
            }
        } else {
            Text(model.updated.formatted(date: .omitted, time: .standard)).monospacedDigit()
        }
    }
}

struct Heading: View {
    let title: String
    let action: String
    let go: () -> Void
    var body: some View {
        HStack {
            Text(title).titleFont()
            Spacer()
            Button(action, action: go).buttonStyle(.plain).font(.ui(12, .medium)).foregroundStyle(
                Color.accent)
        }
    }
}
struct Appliance: View {
    @Environment(Monitor.self) var model
    @Environment(Workspace.self) var ui
    var full = false
    var item: Row { model.rows[.system]?.first ?? [:] }
    var memory: Double? {
        guard let used = Double(item["used"] ?? ""), let total = Double(item["total"] ?? ""), total > 0 else {
            return nil
        }
        return min(max(0, used / total), 1)
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if !full { Heading(title: "Firewall", action: "Details") { ui.go(.system) } }
            HStack(spacing: 18) {
                if let memory {
                    ZStack {
                        Circle().stroke(Color.dim.opacity(0.16), lineWidth: 9)
                        Circle().trim(from: 0, to: memory).stroke(
                            AngularGradient(
                                colors: [Color.ice, Color.accent], center: .center, startAngle: .zero,
                                endAngle: .degrees(max(1, 360 * memory))),
                            style: StrokeStyle(lineWidth: 9, lineCap: .round)
                        ).rotationEffect(.degrees(-90)).animation(.smooth, value: memory)
                        VStack(spacing: 0) {
                            Text(String(format: "%.0f%%", memory * 100))
                                .font(.ui(20, .semibold, design: .rounded)).monospacedDigit()
                            Text("Memory").font(.ui(10.5)).foregroundStyle(Color.dim)
                        }
                    }.frame(width: 92, height: 92).padding(5).accessibilityElement(children: .combine)
                }
                VStack(alignment: .leading, spacing: 9) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(model.applianceName).fontWeight(.semibold).lineLimit(1)
                        Text("OPNsense " + model.firmware).smallText()
                    }
                    line("memorychip", Format.memory(item, "used") + " of " + Format.memory(item, "total"))
                    line("clock", "Up " + item.field("uptime"))
                }
                Spacer(minLength: 0)
            }
        }
    }
    func line(_ icon: String, _ text: String) -> some View {
        Label {
            Text(text).monospacedDigit()
        } icon: {
            Image(systemName: icon).foregroundStyle(Color.ice).frame(width: 16)
        }.font(.ui(12.5, .medium))
    }
}

struct Traffic: View {
    @Environment(Monitor.self) var model
    @State private var range = 600
    @Environment(\.narrow) private var narrow
    @AppStorage("auto") var auto = true
    var series: [Sample] {
        guard let last = model.samples.last else { return [] }
        return model.samples.filter { last.id.timeIntervalSince($0.id) <= Double(range) }
    }
    var current: Row? { model.interfaces.first { $0["name"] == model.selected } }
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Adaptive(spacing: 14) {
                HStack(spacing: 14) {
                Text("Traffic").titleFont()
                if narrow { Spacer(minLength: 0) }
                if narrow && !model.interfaces.isEmpty {
                    Menu {
                        interfacePicker.pickerStyle(.inline)
                    } label: {
                        HStack(spacing: 5) {
                            Text(current.map { $0.field("label") + " · " + $0.field("name") } ?? "Interface").lineLimit(1)
                            Image(systemName: "chevron.up.chevron.down").imageScale(.small)
                        }.font(.ui(12, .medium)).foregroundStyle(Color.accent).contentShape(Rectangle())
                    }.accessibilityLabel("Interface")
                } else if !model.interfaces.isEmpty {
                    interfacePicker.fixedSize().labelsHidden().help("Choose a network interface")
                }
                }
                if !narrow { Spacer() }
                GlassTabs(
                    items: [
                        .init(id: 60, title: "1 min"), .init(id: 300, title: "5 min"), .init(id: 600, title: "10 min"),
                    ], selection: $range, fill: narrow)
            }
            HStack(spacing: narrow ? 12 : 28) {
                rate("Download", series.last?.incoming, .accent, "arrow.down.circle.fill")
                    .frame(maxWidth: narrow ? .infinity : nil, alignment: .leading)
                rate("Upload", series.last?.outgoing, .upload, "arrow.up.circle.fill")
                    .frame(maxWidth: narrow ? .infinity : nil, alignment: .leading)
                if !narrow { Spacer(minLength: 0) }
                if !narrow, let current {
                    VStack(alignment: .trailing, spacing: 3) {
                        Text("Interface totals").smallText()
                        Text(
                            "↓ " + Format.bytes(current["received-bytes"]) + "    ↑ "
                                + Format.bytes(current["sent-bytes"])
                        )
                        .font(.ui(12, .medium)).monospacedDigit()
                    }
                }
            }
            if narrow, let current {
                HStack {
                    Text("Interface totals").smallText()
                    Spacer()
                    Text("↓ " + Format.bytes(current["received-bytes"]) + "   ↑ " + Format.bytes(current["sent-bytes"]))
                        .font(.ui(12, .medium)).monospacedDigit()
                }
            }
            if series.count > 1 {
                TrafficChart(series: series, range: range).id(model.selected)
            } else {
                VStack(spacing: 10) {
                    if current != nil && auto { ProgressView().controlSize(.small) }
                    Text(
                        current == nil
                            ? "No interface counters available"
                            : auto ? "Collecting traffic samples…" : "Refresh to collect another traffic sample"
                    ).smallText()
                }.frame(maxWidth: .infinity, minHeight: 175)
            }
        }
    }
    var interfacePicker: some View {
        Picker(
            "Interface",
            selection: Binding(
                get: { model.selected },
                set: { model.selectInterface($0) })
        ) {
            // The rows themselves, not their places: another firewall can have fewer.
            ForEach(Array(model.interfaces.enumerated()), id: \.offset) { _, row in
                Text(row.field("label") + " · " + row.field("name")).tag(row.field("name"))
            }
        }
    }
    func rate(_ title: String, _ value: Double?, _ color: Color, _ icon: String) -> some View {
        let rate = Format.rate(value)
        return VStack(alignment: .leading, spacing: 3) {
            Label(title, systemImage: icon).foregroundStyle(color).font(.ui(12, .semibold))
            HStack(alignment: .firstTextBaseline, spacing: 5) {
            Text(rate.0).font(.ui(28, .semibold, design: .rounded)).monospacedDigit().foregroundStyle(
                Color.ink).contentTransition(.numericText())
            Text(rate.1).smallText()
            }
        }
    }
}

/// On its own, so moving the pointer over the chart redraws only the chart.
private struct TrafficChart: View {
    let series: [Sample]
    let range: Int
    @State private var selection: Date?
    @Environment(\.narrow) private var narrow
    var highlighted: Sample? {
        guard let selection else { return nil }
        return series.min { abs($0.id.timeIntervalSince(selection)) < abs($1.id.timeIntervalSince(selection)) }
    }
    /// Four even marks fit a phone, where automatic spacing leaves only one.
    var ticks: [Date] {
        guard narrow, let first = series.first?.id, let last = series.last?.id else { return [] }
        let span = last.timeIntervalSince(first)
        return [0.12, 0.37, 0.62, 0.87].map { first.addingTimeInterval(span * $0) }
    }
    var timeLabel: some AxisMark {
        AxisValueLabel(
            format: range == 60 || series.count < 12
                ? .dateTime.hour().minute().second() : .dateTime.hour().minute())
    }
    private func fade(_ color: Color, _ strength: Double) -> LinearGradient {
        LinearGradient(colors: [color.opacity(strength), color.opacity(0)], startPoint: .top, endPoint: .bottom)
    }
    var body: some View {
        Chart {
            // Whole-series plots cost a fraction of one mark per sample.
            AreaPlot(series, x: .value("Time", \.id), y: .value("Mbps", \.incoming), series: .value("Direction", \.down), stacking: .unstacked)
                .interpolationMethod(.monotone).foregroundStyle(fade(.accent, 0.38))
            AreaPlot(series, x: .value("Time", \.id), y: .value("Mbps", \.outgoing), series: .value("Direction", \.up), stacking: .unstacked)
                .interpolationMethod(.monotone).foregroundStyle(fade(.upload, 0.35))
            LinePlot(series, x: .value("Time", \.id), y: .value("Mbps", \.incoming), series: .value("Direction", \.down))
                .lineStyle(StrokeStyle(lineWidth: 2.2)).interpolationMethod(.monotone).foregroundStyle(Color.accent)
            LinePlot(series, x: .value("Time", \.id), y: .value("Mbps", \.outgoing), series: .value("Direction", \.up))
                .lineStyle(StrokeStyle(lineWidth: 2)).interpolationMethod(.monotone).foregroundStyle(Color.upload)
            if let s = highlighted {
                RuleMark(x: .value("Time", s.id)).foregroundStyle(Color.dim.opacity(0.6))
                    .annotation(position: .top, overflowResolution: .init(x: .fit(to: .chart), y: .disabled)) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(s.id.formatted(date: .omitted, time: .standard)).smallText()
                            Text(String(format: "↓ %.3f   ↑ %.3f Mbps", s.incoming, s.outgoing)).monospacedDigit()
                        }.padding(10).background(Color.tile, in: .rect(cornerRadius: 12))
                            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.hair))
                    }
                PointMark(x: .value("Time", s.id), y: .value("Mbps", s.incoming)).foregroundStyle(Color.accent)
            }
        }
        .chartYScale(domain: .automatic(includesZero: true))
        .chartYAxis {
            AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { _ in
                AxisGridLine(stroke: StrokeStyle(lineWidth: 0.55, dash: [3, 4])).foregroundStyle(
                    Color.dim.opacity(0.34))
                AxisValueLabel()
            }
        }
        .chartXAxis {
            if narrow {
                AxisMarks(values: ticks) { _ in timeLabel }
            } else {
                AxisMarks(values: .automatic(desiredCount: 6)) { _ in timeLabel }
            }
        }
        .chartXScale(range: .plotDimension(endPadding: 16))
        .chartXSelection(value: $selection).frame(height: 210)
    }
}
private extension Sample {
    /// Keeps the two lines apart in the chart.
    var down: String { "Download" }
    var up: String { "Upload" }
}
