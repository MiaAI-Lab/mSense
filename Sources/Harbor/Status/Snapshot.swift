import Foundation

/// One small reading of the firewall: what widgets show and alerts compare.
/// A part that could not be read is nil, which is not the same as empty.
struct Snapshot: Codable, Equatable, Sendable {
    struct Gate: Codable, Equatable, Sendable, Identifiable {
        var name, state, delay, loss: String
        var online, down: Bool
        var id: String { name }
    }
    struct Host: Codable, Equatable, Sendable {
        var mac, name, address: String
    }
    struct Counter: Codable, Equatable, Sendable {
        var name, label: String
        var received, sent: Double
    }
    var date = Date()
    var name = "OPNsense"
    var gateways: [Gate]?
    var running: [String]?
    var stopped: [String]?
    var devices: [Host]?
    var deviceCount: Int?
    var version = ""
    /// The version an update leads to, empty when there is none.
    var update: String?
    var memory: Double?
    var uptime = ""
    var wan: Counter?

    init() {}
    init(rows: [SectionID: [Row]], update info: FirmwareInfo?, date: Date = Date()) {
        self.date = date
        gateways = rows[.gateways]?.map { row in
            let state = row.firstValue("status_translated", "status", fallback: "Unknown")
            let words = [row["status"] ?? "", state].map { $0.lowercased() }
            // Someone who takes a gateway offline by hand doesn’t need to be told.
            let forced = words.contains { $0.contains("force") }
            return Gate(
                name: row.field("name"), state: state, delay: Self.reading(row["delay"]), loss: Self.reading(row["loss"]),
                online: state.lowercased() == "online",
                down: !forced && words.contains { $0 == "down" || $0.contains("offline") })
        }
        if let services = rows[.services] {
            func names(_ on: Bool) -> [String] {
                services.filter { $0.flag("running") == on }.map { $0.firstValue("description", "name", "id") }
                    .filter { !$0.isEmpty }
            }
            running = names(true)
            stopped = names(false)
        }
        if let list = rows[.devices] {
            deviceCount = list.count
            // Machines on the provider’s side of the WAN are not the user’s devices.
            devices = list.filter { !$0.firstValue("intf_description").uppercased().contains("WAN") }.compactMap { row in
                let mac = row.firstValue("mac").lowercased()
                return mac.isEmpty
                    ? nil : Host(mac: mac, name: row.firstValue("hostname", "manufacturer"), address: row.firstValue("ip"))
            }
        }
        if let system = rows[.system]?.first {
            name = system.firstValue("name", fallback: name)
            uptime = system.firstValue("uptime")
            if let used = Double(system["used"] ?? ""), let total = Double(system["total"] ?? ""), total > 0 {
                memory = min(1, max(0, used / total))
            }
        }
        if let info, info.state != .unknown || !info.version.isEmpty {
            version = info.version
            if info.state != .unknown && info.state != .problem {
                update = info.available ? (info.target.isEmpty ? "new version" : info.target) : ""
            }
        }
        wan = Self.internet(rows[.overview] ?? [])
    }
    private static func reading(_ text: String?) -> String {
        guard let text, let value = Double(text.prefix { $0.isNumber || $0 == "." }) else { return "" }
        let unit = text.drop { $0.isNumber || $0 == "." || $0 == " " }
        return (value < 10 && unit != "%" ? String(format: "%.1f", value) : String(format: "%.0f", value)) + " " + unit
    }
    /// The counters of the internet side, or of the busiest interface if none is called WAN.
    private static func internet(_ rows: [Row]) -> Counter? {
        let link = rows.filter { $0.firstValue("network").localizedCaseInsensitiveContains("link") }
        let all = (link.isEmpty ? rows : link).compactMap { row -> Counter? in
            guard let received = Double(row.firstValue("received-bytes", "ibytes", "bytes-in", "input-bytes")),
                let sent = Double(row.firstValue("sent-bytes", "obytes", "bytes-out", "output-bytes"))
            else { return nil }
            return Counter(
                name: row.firstValue("name"), label: row.firstValue("label", "name"), received: received, sent: sent)
        }
        return all.first { $0.label.uppercased() == "WAN" } ?? all.first { $0.label.uppercased().contains("WAN") }
            ?? all.filter { !$0.name.hasPrefix("lo") }.max { $0.received < $1.received }
    }

    // MARK: In words

    enum Level { case good, attention, down }
    var level: Level {
        let gates = gateways ?? []
        if gates.contains(where: \.down) { return .down }
        return gates.contains { !$0.online } ? .attention : .good
    }
    /// Short enough for a small widget.
    var headline: String {
        let bad = (gateways ?? []).filter { !$0.online }
        guard let first = bad.first else { return "Online" }
        if bad.count > 1 { return "\(bad.count) gateways " + (bad.allSatisfy(\.down) ? "are down" : "need attention") }
        return first.name + (first.down ? " is down" : " needs attention")
    }
    /// The gateway worth a line of its own: the one in trouble, or else the first.
    var gate: Gate? { gateways?.first { !$0.online } ?? gateways?.first }

    static let sample: Snapshot = {
        var s = Snapshot()
        s.name = "msense.local"
        s.gateways = [
            Gate(name: "WAN_DHCP", state: "Online", delay: "8.4 ms", loss: "0 %", online: true, down: false),
            Gate(name: "WAN_DHCP6", state: "Online", delay: "9.1 ms", loss: "0 %", online: true, down: false),
        ]
        s.running = ["Unbound DNS", "Kea DHCPv4", "Network Time", "System Logging"]
        s.stopped = []
        s.deviceCount = 8
        s.version = "26.1"
        s.update = "26.1.1"
        s.memory = 0.35
        s.uptime = "14 days, 2 hours"
        s.wan = Counter(name: "igb0", label: "WAN", received: 3_500_000_000, sent: 630_000_000)
        return s
    }()
}

/// Something worth a notification.
struct Warning: Equatable, Sendable {
    /// What a person can switch on and off.
    enum Kind: String, CaseIterable, Codable, Sendable {
        case internet, update, service, device, silence
        var title: String {
            switch self {
            case .internet: "Internet connection"
            case .update: "OPNsense updates"
            case .service: "Stopped services"
            case .device: "New devices"
            case .silence: "Firewall not answering"
            }
        }
        var detail: String {
            switch self {
            case .internet: "A gateway goes down or comes back"
            case .update: "A new version is ready to install"
            case .service: "A service that was running has stopped"
            case .device: "Something joins your network for the first time"
            case .silence: "Only while you’re on the same network"
            }
        }
        var icon: String {
            switch self {
            case .internet: "network"
            case .update: "arrow.down.circle"
            case .service: "gearshape.2"
            case .device: "desktopcomputer"
            case .silence: "wifi.slash"
            }
        }
        /// New devices would be chatty: phones change their hardware address by themselves.
        var standard: Bool { self == .internet || self == .update || self == .service }
        var key: String { "alert-" + rawValue }
    }
    let kind: Kind
    /// The same thing told twice replaces its first message.
    let id: String
    let title, body: String
    let section: SectionID
}

/// The last reading and everything needed to tell what is new about the next one.
struct Ledger: Codable, Equatable, Sendable {
    /// Traffic between two readings. The counters keep running in between, so nothing is missed.
    struct Span: Codable, Equatable, Sendable {
        var from, to: Date
        var received, sent: Double
        var seconds: Double { to.timeIntervalSince(from) }
        /// Megabits per second.
        var rates: (down: Double, up: Double) {
            seconds > 0 ? (received * 8e-6 / seconds, sent * 8e-6 / seconds) : (0, 0)
        }
    }
    var address = ""
    /// Where a firewall known by name was last found.
    var host: String?
    var latest: Snapshot?
    /// When the firewall was last asked, and why it didn’t answer.
    var tried: Date?
    var trouble: String?
    var spans: [Span] = []
    private var counted: Date?
    private var down: Set<String>?
    private var running: Set<String>?
    private var update: String?
    private var known: Set<String>?
    private var misses = 0
    private var silent = false

    init(address: String = "") { self.address = address }

    /// Takes in a reading and returns what is news. `watching` means the person is looking at the app right now:
    /// they see the state for themselves, so it is noted without a message.
    mutating func take(_ new: Snapshot, kinds: Set<Warning.Kind>, watching: Bool = false) -> [Warning] {
        if let last = latest, new.date < last.date { return [] }
        var news: [Warning] = []
        count(new)
        if let gateways = new.gateways {
            let now = Set(gateways.filter(\.down).map(\.name))
            if let down {
                for gate in gateways where now.contains(gate.name) && !down.contains(gate.name) {
                    news.append(
                        Warning(
                            kind: .internet, id: "gateway-" + gate.name, title: gate.name + " is down",
                            body: gateways.contains(where: \.online)
                                ? "Another gateway is still online." : "Your firewall has no working internet connection.",
                            section: .gateways))
                }
                for gate in gateways where gate.online && down.contains(gate.name) {
                    news.append(
                        Warning(
                            kind: .internet, id: "gateway-" + gate.name, title: gate.name + " is back",
                            body: gate.delay.isEmpty ? "The gateway is online again." : "Online again, answering in \(gate.delay).",
                            section: .gateways))
                }
            }
            // Between down and online lies unstable. It is neither news nor the end of an outage.
            down = now.union(
                gateways.filter { !$0.online && !$0.down && (down ?? []).contains($0.name) }.map(\.name))
        }
        if let on = new.running, let off = new.stopped {
            let gone = off.filter { (running ?? []).contains($0) }
            if !gone.isEmpty {
                news.append(
                    Warning(
                        kind: .service, id: "services", title: gone.count == 1 ? gone[0] + " stopped" : "\(gone.count) services stopped",
                        body: gone.count == 1 ? "This service was running at the last check." : gone.joined(separator: ", "),
                        section: .services))
            }
            running = Set(on)
        }
        if let version = new.update {
            if let update, !version.isEmpty, version != update {
                news.append(
                    Warning(
                        kind: .update, id: "update", title: version == "new version" ? "An OPNsense update is ready" : "OPNsense \(version) is ready",
                        body: new.version.isEmpty ? "Open mSense to review and install it." : "You have \(new.version). Open mSense to review and install it.",
                        section: .system))
            }
            update = version
        }
        if !kinds.contains(.device) {
            known = nil
        } else if let devices = new.devices, !(watching && known != nil) {
            let fresh = devices.filter { !(known ?? Set(devices.map(\.mac))).contains($0.mac) }
            if let first = fresh.first {
                let name = first.name.isEmpty ? first.address : first.name
                news.append(
                    Warning(
                        kind: .device, id: "device-" + first.mac, title: fresh.count == 1 ? "New device on your network" : "\(fresh.count) new devices on your network",
                        body: fresh.count == 1
                            ? (first.name.isEmpty ? first.address : first.name + " · " + first.address)
                            : ([name] + fresh.dropFirst().map { $0.name.isEmpty ? $0.address : $0.name }).joined(separator: ", "),
                        section: .devices))
            }
            known = (known ?? []).union(devices.map(\.mac))
        }
        if silent {
            news.append(
                Warning(
                    kind: .silence, id: "silence", title: "Your firewall is answering again", body: new.headline == "Online" ? "Your network is online." : new.headline + ".",
                    section: .overview))
        }
        silent = false
        misses = 0
        trouble = nil
        tried = new.date
        latest = merged(new)
        return watching ? [] : news.filter { kinds.contains($0.kind) }
    }
    /// The firewall gave no answer. `near` means this device is on the firewall’s own network, where it should.
    mutating func miss(_ why: String, near: Bool, kinds: Set<Warning.Kind>, date: Date = Date()) -> [Warning] {
        tried = date
        trouble = why
        guard near else {
            misses = 0
            return []
        }
        misses += 1
        // Once can be a restart or a weak signal.
        guard misses >= 2, !silent, kinds.contains(.silence) else { return [] }
        silent = true
        return [
            Warning(
                kind: .silence, id: "silence", title: "Your firewall isn’t answering",
                body: "You’re on its network, but it didn’t respond to the last two checks.", section: .overview)
        ]
    }
    /// Whether a reading holds bad news, which is worth a second look before anyone is told.
    func doubts(_ new: Snapshot) -> Bool {
        let fell = (new.gateways ?? []).contains { $0.down && down != nil && !down!.contains($0.name) }
        return fell || (new.stopped ?? []).contains { (running ?? []).contains($0) }
    }
    /// Keeps the last value of a part that was not read this time.
    private func merged(_ new: Snapshot) -> Snapshot {
        guard let old = latest else { return new }
        var new = new
        if new.gateways == nil { new.gateways = old.gateways }
        if new.stopped == nil { (new.running, new.stopped) = (old.running, old.stopped) }
        if new.deviceCount == nil { (new.devices, new.deviceCount) = (old.devices, old.deviceCount) }
        if new.update == nil { new.update = old.update }
        if new.version.isEmpty { new.version = old.version }
        if new.memory == nil { new.memory = old.memory }
        if new.uptime.isEmpty { (new.uptime, new.name) = (old.uptime, old.name) }
        if new.wan == nil { new.wan = old.wan }
        return new
    }
    private mutating func count(_ new: Snapshot) {
        guard let now = new.wan else { return }
        defer { counted = new.date }
        guard let counted, let before = latest?.wan, before.name == now.name, new.date > counted,
            // The counters start at zero when the firewall does.
            now.received >= before.received, now.sent >= before.sent
        else { return }
        let received = now.received - before.received
        let sent = now.sent - before.sent
        if let last = spans.last, last.to == counted, last.seconds < 600 {
            spans[spans.count - 1].to = new.date
            spans[spans.count - 1].received += received
            spans[spans.count - 1].sent += sent
        } else {
            spans.append(Span(from: counted, to: new.date, received: received, sent: sent))
        }
        spans.removeAll { new.date.timeIntervalSince($0.to) > 25 * 3600 }
    }
    /// Traffic in equal steps up to `end`, oldest first. Steps nothing is known about are nil.
    func steps(_ count: Int, hours: Double = 24, end: Date) -> [Span?] {
        let length = hours * 3600 / Double(count)
        return (0..<count).map { index in
            let from = end.addingTimeInterval(-length * Double(count - index))
            let to = from.addingTimeInterval(length)
            var sum = Span(from: from, to: to, received: 0, sent: 0)
            var found = false
            for span in spans where span.from < to && span.to > from && span.seconds > 0 {
                let part = min(to, span.to).timeIntervalSince(max(from, span.from)) / span.seconds
                sum.received += span.received * part
                sum.sent += span.sent * part
                found = true
            }
            return found ? sum : nil
        }
    }
    static let sample: Ledger = {
        var ledger = Ledger(address: "sample")
        ledger.latest = .sample
        let now = Date()
        let shape: [Double] = [2, 1, 1, 0.6, 0.5, 0.5, 0.8, 2, 5, 6, 5, 7, 9, 7, 6, 8, 10, 12, 16, 22, 26, 21, 12, 6]
        ledger.spans = shape.enumerated().map { index, rate in
            let from = now.addingTimeInterval(-3600 * Double(24 - index))
            return Span(from: from, to: from.addingTimeInterval(3600), received: rate * 450e6 * 0.4, sent: rate * 450e6 * 0.06)
        }
        return ledger
    }()
}
