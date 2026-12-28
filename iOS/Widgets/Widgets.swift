import SwiftUI
import WidgetKit

@main struct Widgets: WidgetBundle {
    var body: some Widget {
        StatusWidget()
        TrafficWidget()
    }
}

struct StatusWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: "status", intent: Choice.self, provider: Provider()) { entry in
            StatusView(entry: entry)
                .dressed(entry.look).widgetURL(SectionID.overview.url(entry.firewall))
        }
        .configurationDisplayName("Firewall")
        .description("See at a glance whether your network is fine.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge, .accessoryCircular, .accessoryRectangular, .accessoryInline])
    }
}
struct TrafficWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: "traffic", intent: Choice.self, provider: Provider()) { entry in
            TrafficView(entry: entry)
                .dressed(entry.look).widgetURL(SectionID.overview.url(entry.firewall))
        }
        .configurationDisplayName("Traffic")
        .description("Your internet traffic over the last 24 hours.")
        .supportedFamilies([.systemSmall, .systemMedium, .accessoryRectangular])
    }
}

// MARK: Colors

private struct Tint: Sendable {
    var accent = Color.gray
    var second = Color.gray
    var good = Color.green
    var warn = Color.orange
    var bad = Color.red
}
extension EnvironmentValues { @Entry fileprivate var tint = Tint() }
private struct Dressed: ViewModifier {
    let look: Entry.Look
    @Environment(\.colorScheme) private var system
    @Environment(\.widgetFamily) private var family
    func body(content: Content) -> some View {
        let scheme = look.scheme(system)
        let dark = scheme == .dark
        // The same shades as in the app.
        let tint = Tint(
            accent: dark ? look.dark : look.light, second: Color(hex: dark ? 0xA99AFF : 0x6256CC),
            good: Color(hex: dark ? 0x62DCA7 : 0x168253), warn: Color(hex: dark ? 0xFFBE64 : 0xA25B07),
            bad: Color(hex: dark ? 0xFF8587 : 0xC73F50))
        let ground = !dark ? Color.white : look.theme == "OLED" ? .black : Color(hex: 0x1A1A1C)
        switch family {
        case .accessoryCircular, .accessoryRectangular, .accessoryInline:
            content.environment(\.tint, tint).containerBackground(.clear, for: .widget)
        default:
            content.environment(\.tint, tint).environment(\.colorScheme, scheme).containerBackground(ground, for: .widget)
        }
    }
}
extension View {
    fileprivate func dressed(_ look: Entry.Look) -> some View { modifier(Dressed(look: look)) }
    fileprivate func note() -> some View { font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1) }
}

// MARK: Pieces

extension Entry {
    var headline: String { !known ? "Not checked yet" : old ? "Out of reach" : reading.headline }
    var icon: String {
        if !known || old { return "shield.slash.fill" }
        return reading.level == .good ? "checkmark.shield.fill" : "exclamationmark.shield.fill"
    }
    fileprivate func tone(_ tint: Tint) -> Color {
        if !known || old { return .secondary }
        switch reading.level {
        case .good: return tint.good
        case .attention: return tint.warn
        case .down: return tint.bad
        }
    }
    /// When the numbers were read.
    var stamp: String {
        if sample { return "Sample" }
        guard known else { return "Open mSense" }
        let time = reading.date.formatted(date: .omitted, time: .shortened)
        return Calendar.current.isDateInToday(reading.date) ? time : reading.date.formatted(.dateTime.weekday(.abbreviated)) + " " + time
    }
    var detail: String {
        guard known else { return "Open mSense once" }
        if old { return "Last seen " + stamp }
        guard let gate = reading.gate else { return "Firewall is responding" }
        if gate.down {
            return reading.gateways?.first(where: \.online).map { $0.name + " is online" } ?? "No working gateway"
        }
        if !gate.online { return gate.state }
        return [gate.name, gate.delay].filter { !$0.isEmpty }.joined(separator: " · ")
    }
    var devices: String { reading.deviceCount.map { "\($0)" } ?? "–" }
    var memory: String { reading.memory.map { $0.formatted(.percent.precision(.fractionLength(0))) } ?? "–" }
    var latest: (down: Double, up: Double)? { ledger.spans.last?.rates }
}
private func rate(_ value: Double?) -> String {
    guard let value else { return "–" }
    if value >= 1000 { return String(format: "%.1f Gbps", value / 1000) }
    if value >= 10 { return String(format: "%.0f Mbps", value) }
    if value >= 0.1 { return String(format: "%.1f Mbps", value) }
    return String(format: "%.0f Kbps", value * 1000)
}

private struct Shield: View {
    let entry: Entry
    var size: CGFloat = 26
    @Environment(\.tint) private var tint
    var body: some View {
        Image(systemName: entry.icon).font(.system(size: size, weight: .semibold)).symbolRenderingMode(.hierarchical)
            .foregroundStyle(entry.tone(tint)).widgetAccentable()
    }
}
private struct Again: View {
    let entry: Entry
    var time = true
    var body: some View {
        HStack(spacing: 5) {
            if time { Text(entry.stamp).note().monospacedDigit() }
            if !entry.sample {
                Button(intent: CheckNow(entry.firewall)) {
                    Image(systemName: "arrow.clockwise").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                        .frame(width: 26, height: 26).background(.fill.tertiary, in: .circle)
                }.buttonStyle(.plain).accessibilityLabel("Check now")
            }
        }.frame(height: 26)
    }
}
private struct Figure: View {
    let title, value, icon: String
    @Environment(\.tint) private var tint
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                Image(systemName: icon).font(.system(size: 10, weight: .semibold)).foregroundStyle(tint.accent).widgetAccentable()
                Text(title).font(.system(size: 11)).foregroundStyle(.secondary)
            }
            Text(value).font(.system(size: 16, weight: .semibold, design: .rounded)).monospacedDigit()
        }.lineLimit(1).minimumScaleFactor(0.7).frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
    }
}
/// Download above the line, upload below it, one bar for each step.
private struct Bars: View {
    let entry: Entry
    var count = 24
    var plain = false
    @Environment(\.tint) private var tint
    var body: some View {
        let steps = entry.ledger.steps(count, end: entry.ledger.latest?.date ?? entry.date).map { $0?.rates }
        let low = steps.compactMap { $0?.up }.max() ?? 0
        // Both share one scale, and the space is divided the way the traffic is.
        let top = (steps.compactMap { $0?.down }.max() ?? 0) + low
        GeometryReader { area in
            let gap = area.size.width / CGFloat(count) * 0.3
            HStack(alignment: .bottom, spacing: gap) {
                ForEach(steps.indices, id: \.self) { i in
                    let step = steps[i]
                    let full = area.size.height - 2
                    let below = top > 0 ? max(2, full * low / top) : 2
                    VStack(spacing: 2) {
                        Spacer(minLength: 0)
                        Capsule().fill(step == nil ? AnyShapeStyle(.quaternary) : AnyShapeStyle(plain ? AnyShapeStyle(.primary) : AnyShapeStyle(tint.accent)))
                            .frame(height: max(2, top > 0 ? (full - below) * (step?.down ?? 0) / max(top - low, .leastNonzeroMagnitude) : 0)).widgetAccentable()
                        Capsule().fill(step == nil ? AnyShapeStyle(.clear) : plain ? AnyShapeStyle(.secondary) : AnyShapeStyle(tint.second))
                            .frame(height: max(2, top > 0 ? full * (step?.up ?? 0) / top : 0))
                            .frame(height: below, alignment: .top)
                    }.frame(maxWidth: .infinity)
                }
            }
        }.accessibilityHidden(true)
    }
}

// MARK: Status

private struct StatusView: View {
    let entry: Entry
    @Environment(\.widgetFamily) private var family
    @Environment(\.tint) private var tint
    var body: some View {
        switch family {
        case .accessoryInline:
            Label(entry.known && !entry.old && entry.reading.level == .good ? "Online · \(entry.devices) devices" : entry.headline, systemImage: entry.icon)
        case .accessoryCircular:
            ZStack {
                AccessoryWidgetBackground()
                VStack(spacing: 1) {
                    Image(systemName: entry.icon).font(.system(size: 21, weight: .semibold)).widgetAccentable()
                    Text(entry.known ? entry.old ? "–" : entry.reading.gate.map { $0.online ? $0.delay : "Down" } ?? "On" : "–")
                        .font(.system(size: 10, weight: .semibold, design: .rounded)).minimumScaleFactor(0.7).lineLimit(1)
                }.padding(.horizontal, 6)
            }.accessibilityElement().accessibilityLabel(entry.name ?? "Firewall").accessibilityValue(entry.headline)
        case .accessoryRectangular:
            VStack(alignment: .leading, spacing: 1) {
                Label(entry.headline, systemImage: entry.icon).font(.headline).widgetAccentable()
                Text(entry.detail)
                Text(entry.old || !entry.known ? entry.name ?? "mSense" : "\(entry.name ?? entry.devices + " devices") · \(entry.stamp)").foregroundStyle(.secondary)
            }.lineLimit(1).minimumScaleFactor(0.8).frame(maxWidth: .infinity, alignment: .leading)
        case .systemMedium: medium
        case .systemLarge: large
        default: small
        }
    }
    var words: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(entry.headline).font(.system(size: 19, weight: .bold)).lineLimit(2).minimumScaleFactor(0.75)
            Text(entry.detail).note().minimumScaleFactor(0.85)
        }
    }
    var small: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top) {
                Shield(entry: entry, size: 30)
                if let name = entry.name { Text(name).note().frame(height: 30) }
                Spacer(minLength: 0)
                if entry.reading.update?.isEmpty == false {
                    Image(systemName: "arrow.down.circle.fill").font(.system(size: 17)).symbolRenderingMode(.hierarchical)
                        .foregroundStyle(tint.accent).accessibilityLabel("Update available")
                }
            }
            Spacer(minLength: 6)
            words
            Spacer(minLength: 6)
            HStack {
                Label(entry.devices, systemImage: "desktopcomputer").labelIconToTitleSpacing(4).accessibilityLabel(entry.devices + " devices")
                Spacer()
                Text(entry.old ? "" : entry.stamp).monospacedDigit()
            }.note()
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
    var figures: some View {
        Grid(horizontalSpacing: 12, verticalSpacing: 12) {
            GridRow {
                Figure(title: "Download", value: rate(entry.latest?.down), icon: "arrow.down")
                Figure(title: "Upload", value: rate(entry.latest?.up), icon: "arrow.up")
            }
            GridRow {
                Figure(title: "Devices", value: entry.devices, icon: "desktopcomputer")
                Figure(title: "Memory", value: entry.memory, icon: "memorychip")
            }
        }.opacity(entry.old ? 0.55 : 1)
    }
    var medium: some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 8) {
                    Shield(entry: entry, size: 30)
                    if let name = entry.name { Text(name).note() }
                }
                Spacer(minLength: 6)
                words
                Spacer(minLength: 4)
                Again(entry: entry, time: !entry.old)
            }.frame(maxWidth: .infinity, alignment: .leading)
            figures.frame(maxWidth: .infinity)
        }
    }
    var large: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack(spacing: 11) {
                Shield(entry: entry, size: 32)
                VStack(alignment: .leading, spacing: 1) {
                    if let name = entry.name { Text(name).note() }
                    words
                }
                Spacer(minLength: 0)
                Again(entry: entry, time: !entry.old)
            }
            HStack(spacing: 10) {
                Figure(title: "Download", value: rate(entry.latest?.down), icon: "arrow.down")
                Figure(title: "Upload", value: rate(entry.latest?.up), icon: "arrow.up")
                Figure(title: "Devices", value: entry.devices, icon: "desktopcomputer")
                Figure(title: "Memory", value: entry.memory, icon: "memorychip")
            }.opacity(entry.old ? 0.55 : 1)
            Bars(entry: entry, count: 48).frame(maxHeight: .infinity)
            VStack(alignment: .leading, spacing: 8) {
                ForEach((entry.reading.gateways ?? []).sorted { !$0.online && $1.online }.prefix(2)) { gate in
                    line("network", gate.name, gate.online ? gate.delay : gate.state, gate.online ? nil : gate.down ? tint.bad : tint.warn)
                }
                if let stopped = entry.reading.stopped {
                    line("gearshape.2", "Services", stopped.isEmpty ? "All running" : "\(entry.reading.running?.count ?? 0) running, \(stopped.count) stopped", nil)
                }
                if let update = entry.reading.update {
                    line("arrow.down.circle", "OPNsense " + entry.reading.version, update.isEmpty ? "Up to date" : update + " available", update.isEmpty ? nil : tint.accent)
                }
            }.opacity(entry.old ? 0.55 : 1)
        }
    }
    func line(_ icon: String, _ title: String, _ value: String, _ tone: Color?) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon).font(.system(size: 12)).foregroundStyle(tint.accent).frame(width: 18)
            Text(title).font(.system(size: 13, weight: .medium))
            Spacer(minLength: 8)
            Text(value).font(.system(size: 13)).foregroundStyle(tone ?? .secondary).monospacedDigit()
        }.lineLimit(1).accessibilityElement(children: .combine)
    }
}

// MARK: Traffic

private struct TrafficView: View {
    let entry: Entry
    @Environment(\.widgetFamily) private var family
    @Environment(\.tint) private var tint
    var total: (String, String) {
        let day = entry.ledger.steps(1, end: entry.ledger.latest?.date ?? entry.date)[0]
        return (day.map { Usage.text($0.received) } ?? "–", day.map { Usage.text($0.sent) } ?? "–")
    }
    var body: some View {
        let empty = entry.ledger.spans.isEmpty
        switch family {
        case .accessoryRectangular:
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Label(total.0, systemImage: "arrow.down").widgetAccentable()
                    Label(total.1, systemImage: "arrow.up").foregroundStyle(.secondary)
                }.font(.system(size: 13, weight: .semibold)).labelIconToTitleSpacing(2).lineLimit(1).minimumScaleFactor(0.7)
                Bars(entry: entry, plain: true)
            }.accessibilityElement(children: .combine).accessibilityLabel("Traffic in the last 24 hours")
        default:
            let wide = family == .systemMedium
            VStack(alignment: .leading, spacing: 9) {
                HStack(spacing: 6) {
                    Text(entry.name.map { wide ? $0 + ", last 24 hours" : $0 } ?? (wide ? "Traffic, last 24 hours" : "Last 24 hours")).font(.system(size: 13, weight: .semibold))
                    Spacer(minLength: 0)
                    if wide { Again(entry: entry) } else if entry.sample { Text("Sample").note() }
                }.lineLimit(1)
                if empty {
                    Text("mSense starts counting now. The first bars appear after the next checks.").font(.system(size: 12))
                        .foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                } else {
                    Bars(entry: entry, count: wide ? 48 : 24).frame(maxHeight: .infinity)
                }
                if wide {
                    HStack(spacing: 16) {
                        amount("arrow.down", total.0, tint.accent)
                        amount("arrow.up", total.1, tint.second)
                        Spacer(minLength: 0)
                        Text(entry.old ? "Out of reach" : entry.reading.wan?.label ?? "").note()
                    }
                } else {
                    VStack(alignment: .leading, spacing: 2) {
                        amount("arrow.down", total.0, tint.accent)
                        amount("arrow.up", total.1, tint.second)
                    }
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
    }
    func amount(_ icon: String, _ value: String, _ tone: Color) -> some View {
        HStack(spacing: 5) {
            Image(systemName: icon).font(.system(size: 11, weight: .bold)).foregroundStyle(tone).widgetAccentable()
            Text(value).font(.system(size: 15, weight: .semibold, design: .rounded)).monospacedDigit()
        }.lineLimit(1).accessibilityElement(children: .combine)
            .accessibilityLabel((icon == "arrow.down" ? "Download " : "Upload ") + value)
    }
}
