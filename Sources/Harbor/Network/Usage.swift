import Foundation

/// How much one interface received and sent on one day, from OPNsense's own traffic history.
struct DayUsage: Identifiable, Equatable, Sendable, Codable {
    let day: Date
    let interface: String
    var received: Double
    var sent: Double
    var id: String { interface + day.formatted(.iso8601) }
}
struct Usage: Equatable, Sendable {
    /// OPNsense only keeps this history when NetFlow is set up under Reporting.
    var recording: Bool
    var days: [DayUsage] = []

    static func text(_ bytes: Double) -> String {
        let units = ["B", "KB", "MB", "GB", "TB"]
        var value = bytes
        var unit = 0
        while value >= 1000 && unit < units.count - 1 {
            value /= 1000
            unit += 1
        }
        return String(format: unit < 2 || value >= 100 ? "%.0f" : "%.1f", value) + " " + units[unit]
    }
    /// Hours are added up by the calendar of this Mac, so "yesterday" means the user's yesterday.
    static func parse(_ data: Data, calendar: Calendar = .current) throws -> [DayUsage] {
        guard let list = try JSONSerialization.jsonObject(with: data) as? [Object] else {
            throw Problem("The firewall returned an unexpected message.")
        }
        var totals: [String: DayUsage] = [:]
        for series in list {
            let parts = (series["key"] as? String ?? "").split(separator: ",").map(String.init)
            let direction = JSONFields.text(series["direction"]) ?? parts.last ?? ""
            guard let name = JSONFields.text(series["interface"]) ?? parts.first, ["in", "out"].contains(direction),
                let values = series["values"] as? [[Any]]
            else { continue }
            for value in values where value.count == 2 {
                guard let time = Double(JSONFields.text(value[0]) ?? ""),
                    let bytes = Double(JSONFields.text(value[1]) ?? ""), bytes > 0
                else { continue }
                let day = calendar.startOfDay(for: Date(timeIntervalSince1970: time / 1000))
                let id = name + String(day.timeIntervalSince1970)
                var total = totals[id] ?? DayUsage(day: day, interface: name, received: 0, sent: 0)
                if direction == "in" { total.received += bytes } else { total.sent += bytes }
                totals[id] = total
            }
        }
        return totals.values.sorted { ($0.day, $0.interface) < ($1.day, $1.interface) }
    }
    static var demo: Usage {
        let today = Calendar.current.startOfDay(for: Date())
        let gigabytes: [(Double, Double)] = [
            (21.4, 3.1), (18.9, 2.6), (26.3, 4.4), (15.2, 2.2), (31.7, 3.9), (42.6, 5.8), (12.8, 1.9),
        ]
        return Usage(
            recording: true,
            days: gigabytes.enumerated().map { i, value in
                DayUsage(
                    day: Calendar.current.date(byAdding: .day, value: i - 6, to: today) ?? today, interface: "WAN",
                    received: value.0 * 1e9, sent: value.1 * 1e9)
            })
    }
}

extension API {
    func usage(now: Date = Date()) async throws -> Usage {
        let state = try Self.object(await request("diagnostics/netflow/isEnabled"))
        guard JSONFields.text(state["local"]) == "1" else { return Usage(recording: false) }
        let calendar = Calendar.current
        let start = calendar.date(byAdding: .day, value: -6, to: calendar.startOfDay(for: now)) ?? now
        // Hourly records start on the hour.
        let from = Int(start.timeIntervalSince1970) / 3600 * 3600
        let to = Int(now.timeIntervalSince1970)
        let data = try await request(
            "diagnostics/networkinsight/timeserie/FlowInterfaceTotals/octets/\(from)/\(to)/3600/if,direction")
        return Usage(recording: true, days: try Usage.parse(data).filter { $0.day >= start })
    }
}
