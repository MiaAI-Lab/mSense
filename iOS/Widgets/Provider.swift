import AppIntents
import SwiftUI
import WidgetKit

/// The state of the firewall at one moment, and the look the person chose in the app.
struct Entry: TimelineEntry {
    var date = Date()
    var ledger: Ledger
    /// No firewall is connected, so the widget shows the same sample network as the app.
    var sample = false
    /// The firewall it shows, and its name for people who have more than one.
    var firewall: Profile.ID?
    var name: String?
    var look = Look()
    var reading: Snapshot { ledger.latest ?? .init() }
    var known: Bool { ledger.latest != nil }
    /// The last try failed, so what is shown is from before.
    var old: Bool { ledger.trouble != nil }

    struct Look {
        var theme = Shelf.settings.string(forKey: Shelf.theme) ?? "OLED"
        var light = Look.color(Shelf.accentLight, 0x5C5C61)
        var dark = Look.color(Shelf.accentDark, 0xA8A8AE)
        static func color(_ key: String, _ standard: Int) -> Color {
            Color(hex: Shelf.settings.string(forKey: key).flatMap { Int($0, radix: 16) } ?? standard)
        }
        func scheme(_ system: ColorScheme) -> ColorScheme {
            switch theme {
            case "Light": .light
            case "Dark", "OLED": .dark
            default: system
            }
        }
    }
}
extension Color {
    init(hex: Int) {
        self.init(red: Double(hex >> 16 & 255) / 255, green: Double(hex >> 8 & 255) / 255, blue: Double(hex & 255) / 255)
    }
}

/// The firewall a widget shows. Chosen under Edit Widget.
struct Choice: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "Firewall"
    static let description = IntentDescription("Choose which firewall the widget shows.")
    @Parameter(title: "Firewall", description: "Without a choice, the widget shows the firewall that is open in mSense.")
    var firewall: FirewallChoice?
}
struct FirewallChoice: AppEntity {
    /// iOS shows this while nothing is chosen.
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "The open one"
    static let defaultQuery = FirewallQuery()
    let id: String
    var title: String
    var displayRepresentation: DisplayRepresentation {
        title == id ? DisplayRepresentation(title: "\(title)") : DisplayRepresentation(title: "\(title)", subtitle: "\(id)")
    }
}
struct FirewallQuery: EntityQuery {
    func entities(for ids: [String]) async throws -> [FirewallChoice] {
        // Before the first unlock the names can't be read. The choice still has to stay.
        guard let list = try? Profile.all() else { return ids.map { FirewallChoice(id: $0, title: $0) } }
        return list.filter { ids.contains($0.id) }.map { FirewallChoice(id: $0.id, title: $0.title) }
    }
    func suggestedEntities() async throws -> [FirewallChoice] {
        try Profile.all().sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
            .map { FirewallChoice(id: $0.id, title: $0.title) }
    }
}

struct Provider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> Entry { Entry(ledger: .sample) }
    func snapshot(for choice: Choice, in context: Context) async -> Entry {
        let (entry, _) = stored(choice)
        guard context.isPreview else { return entry }
        // The gallery shows what the widget is for, not an old reading.
        return entry.known && entry.ledger.trouble == nil && !entry.ledger.spans.isEmpty ? entry : Entry(ledger: .sample)
    }
    func timeline(for choice: Choice, in context: Context) async -> Timeline<Entry> {
        var (entry, profile) = stored(choice)
        // Two widgets, or one that follows a reading in the app, share that reading.
        if let profile, Date().timeIntervalSince(entry.ledger.tried ?? .distantPast) > 240 {
            entry.ledger = await Probe.run(profile)
            entry.date = Date()
        }
        return Timeline(entries: [entry], policy: .after(Date(timeIntervalSinceNow: 20 * 60)))
    }
    private func stored(_ choice: Choice) -> (Entry, Profile?) {
        // The Keychain stays closed until the device is unlocked for the first time after a restart.
        guard let list = try? Profile.all() else { return (Entry(ledger: Ledger()), nil) }
        // A chosen firewall that was forgotten makes way for the open one.
        guard let profile = list.first(where: { $0.id == choice.firewall?.id }) ?? list.first else {
            #if DEBUG
                // For the recordings: looks like a connected firewall.
                if Shelf.settings.bool(forKey: "posing") { return (Entry(ledger: .sample), nil) }
            #endif
            return (Entry(ledger: .sample, sample: true), nil)
        }
        let ledger = Shelf.read(profile.address) ?? Ledger(address: profile.address)
        return (Entry(ledger: ledger, firewall: profile.id, name: list.count > 1 ? profile.title : nil), profile)
    }
}

/// The round arrow on a widget. The widget draws itself again once this is done.
struct CheckNow: AppIntent {
    static let title: LocalizedStringResource = "Check firewall"
    static let isDiscoverable = false
    @Parameter(title: "Firewall") var firewall: String?
    init() {}
    init(_ firewall: String?) { self.firewall = firewall }
    func perform() async throws -> some IntentResult {
        let list = (try? Profile.all()) ?? []
        if let profile = list.first(where: { $0.id == firewall }) ?? list.first { await Probe.run(profile) }
        return .result()
    }
}
