import SwiftUI

/// One plain-language answer to "is my network OK?", built only from readings mSense has.
struct Health: Equatable {
    enum Level { case good, attention, offline, waiting }
    let level: Level
    let headline: String
    let detail: String
    var tone: Color {
        switch level {
        case .good: .lime
        case .attention: .amber
        case .offline: .coral
        case .waiting: .ice
        }
    }
    var icon: String {
        switch level {
        case .good: "checkmark.shield.fill"
        case .attention: "exclamationmark.shield.fill"
        case .offline: "wifi.slash"
        case .waiting: "antenna.radiowaves.left.and.right"
        }
    }
    static func online(_ gateway: Row) -> Bool { gatewayState(gateway).lowercased() == "online" }
    static func gatewayState(_ gateway: Row) -> String {
        gateway.firstValue("status_translated", "status", fallback: "Unknown")
    }
    static func assess(gateways: [Row]?, issues: [SectionID], error: String, loaded: Bool) -> Health {
        if !error.isEmpty { return Health(level: .offline, headline: "Can’t reach your firewall", detail: error) }
        guard loaded else {
            return Health(level: .waiting, headline: "Checking your network", detail: "Reading the latest status.")
        }
        let down = (gateways ?? []).filter { !online($0) }
        if let first = down.first {
            return Health(
                level: .attention,
                headline: down.count == 1
                    ? first.field("name") + " needs attention" : "\(down.count) gateways need attention",
                detail: down.map { $0.field("name") + " is reporting " + gatewayState($0).lowercased() }.joined(
                    separator: ", ") + ".")
        }
        if !issues.isEmpty {
            return Health(
                level: .attention, headline: "Some readings are missing",
                detail: "Couldn’t update " + issues.map(\.rawValue).joined(separator: ", ") + ".")
        }
        guard let gateways, !gateways.isEmpty else {
            return Health(
                level: .good, headline: "Connected", detail: "The firewall is responding. No gateways were reported.")
        }
        return Health(
            level: .good, headline: "Your network is online",
            detail: gateways.count == 1
                ? "The gateway is responding."
                : gateways.count == 2
                    ? "Both gateways are responding." : "All \(gateways.count) gateways are responding.")
    }
}

extension Monitor {
    var health: Health {
        if updating {
            return Health(
                level: .waiting,
                headline: run?.phase == .restarting ? "Your firewall is restarting" : "Updating your firewall",
                detail: "Readings continue when it’s done.")
        }
        return .assess(
            gateways: rows[.gateways], issues: issuesByName, error: error,
            loaded: rows[.gateways] != nil || issues[.gateways] != nil)
    }
    /// OPNsense stores networks as `lan` or `opt1ip`. Show the names people gave their interfaces.
    func displayEndpoint(_ row: Row, _ side: String) -> String {
        let raw = row.firstValue("%" + side + "_net", side + "_net", side + ".network", side)
        let ends = faces.ends
        let named = raw.csv.map { item in
            ends[item] ?? (item == "(self)" ? "This firewall" : item == "any" ? "Any" : item)
        }.joined(separator: ", ")
        let port = row.firstValue(side + "_port", side + ".port")
        return (row.flag(side + "_not") ? "Except " : "") + (named.isEmpty ? "Any" : named)
            + (port.isEmpty || port == "any" ? "" : " · " + port)
    }
}

/// What the inspector is showing. Resolves to the newest reading of the same record,
/// so an open inspector never offers to act on stale state.
struct Inspected: Hashable {
    let section: SectionID
    let row: Row
    private static let keys: [SectionID: [String]] = [
        .gateways: ["name"], .services: ["id"], .interfaces: ["identifier", "device"], .devices: ["mac", "ip", "intf"],
    ]
    func isSame(_ other: Row) -> Bool {
        if row == other { return true }
        if let id = row["uuid"], !id.isEmpty { return other["uuid"] == id }
        guard let keys = Self.keys[section], keys.contains(where: { row[$0] != nil }) else { return false }
        return keys.allSatisfy { row[$0] == other[$0] }
    }
    func current(in rows: [Row]) -> Row {
        let found = rows.filter(isSame)
        return found.count == 1 ? found[0] : row
    }
}

extension EnvironmentValues {
    /// True when the content column is narrow, for example with the inspector open.
    @Entry var compact = false
}
