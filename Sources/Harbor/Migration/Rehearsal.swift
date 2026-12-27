import Foundation

/// Fictitious policy for practicing the complete migration offline. It never
/// borrows rule details, history or credentials from an appliance.
enum Rehearsal {
    static let automatic: [Row] = [
        [
            "legacy": "1", "is_automatic": "1", "sort_order": "000001.1000001", "enabled": "1",
            "description": "Default deny", "ref": "system_default", "action": "block",
        ],
        [
            "legacy": "1", "is_automatic": "1", "sort_order": "000005.1000002", "enabled": "1", "interface": "LAN",
            "description": "Protect management access", "ref": "system_advanced_firewall.php#noantilockout",
            "action": "pass",
        ],
    ]
    static let legacy: [Row] = {
        let examples: [(String, String, String, String, String, String, String)] = [
            ("Allow DNS to firewall", "pass", "lan,opt1", "any", "(self)", "TCP/UDP", "53"),
            ("Block external DNS", "block", "lan,opt1", "any", "any", "TCP/UDP", "53"),
            ("Lab access after hours", "pass", "lan,opt2", "any", "192.0.2.8", "TCP", "443"),
            ("Test media streaming", "pass", "lan,opt2", "any", "192.0.2.24", "UDP", "1800"),
            ("Allow time sync", "pass", "lan,opt2", "any", "(self)", "UDP", "123"),
            ("Studio HTTPS", "pass", "wan", "any", "192.0.2.12", "TCP", "443"),
            ("Retired VPN", "pass", "wan", "any", "wanip", "UDP", "51820"),
            ("Reject inbound mail", "reject", "wan", "any", "wanip", "TCP", "25"),
            ("Workstations to file server", "pass", "lan", "lan", "192.0.2.15", "TCP", "445"),
            ("Limit lab access at night", "block", "lan", "lan", "192.0.2.20", "any", ""),
            ("Allow local printer", "pass", "lan", "lan", "192.0.2.90", "TCP", "631"),
            ("Old print server", "pass", "lan", "lan", "192.0.2.91", "TCP", "631"),
            ("LAN outbound", "pass", "lan", "lan", "any", "any", ""),
            ("Isolate guests", "block", "opt1", "opt1", "lan", "any", ""),
            ("Guest web access", "pass", "opt1", "opt1", "any", "TCP", "80-443"),
            ("Old camera uplink", "pass", "opt2", "opt2", "192.0.2.80", "TCP", "443"),
            ("Isolate smart devices", "block", "opt2", "opt2", "lan", "any", ""),
        ]
        return examples.enumerated().map { i, t in
            var row: Row = [
                "@uuid": Demo.uuid(100 + i), "descr": t.0, "type": t.1, "interface": t.2,
                "protocol": t.5 == "any" ? "" : t.5.lowercased(), "ipprotocol": "inet", "quick": "1",
                "statetype": "keep state",
            ]
            if i < 5 { row["floating"] = "1" }
            if [2, 3, 6, 11, 15].contains(i) { row["disabled"] = "1" }
            if [2, 9].contains(i) { row["sched"] = "Evenings" }
            if i == 5 { row["associated-rule-id"] = "old_demo_ref" }
            if t.1 != "pass" { row["log"] = "1" }
            if t.3 == "any" { row["source.any"] = "1" } else { row["source.network"] = t.3 }
            if t.4 == "any" {
                row["destination.any"] = "1"
            } else if Change.addressFamily(t.4) != nil {
                row["destination.address"] = t.4
            } else {
                row["destination.network"] = t.4
            }
            if !t.6.isEmpty { row["destination.port"] = t.6 }
            return row
        }
    }()
    static let schema: FormSchema = {
        var schema = Demo.schema(.rule, rows: Demo.rows)
        for key in LegacyMapping.export(legacy[0], at: 0).keys where key != "@uuid" && schema.values[key] == nil {
            schema.values[key] = LegacyMapping.boolean.contains(key) ? "0" : ""
        }
        for key in LegacyMapping.extras { schema.values[key] = key == "tcpflags_any" ? "0" : "" }
        schema.options["sched"] = [Choice("Evenings", "Evenings")]
        return schema
    }()
    static let plan: MigrationPlan = {
        var snapshot = RuleSnapshot()
        snapshot.revision = "1700000000.01"
        snapshot.legacy = legacy
        snapshot.hasFilter = true
        snapshot.schedules = ["Evenings"]
        let entries = legacy.enumerated().map { LegacyMapping.export($0.element, at: $0.offset) }
        var refs = MigrationPlan.references(entries, source: snapshot)
        for i in 0..<3 { refs[i]["is_automatic"] = "1" }
        let revision = HistoryRevision(object: [
            "id": "config-1700000000.0098.xml", "time": snapshot.revision, "filesize": 100,
        ])
        return MigrationPlan(
            version: "26.1.11", exported: entries, count: entries.count, feed: automatic + refs, schema: schema,
            revision: revision, snapshot: snapshot)
    }()
    static var installed: [Row] {
        plan.items.map { item in item.fields.merging(["uuid": Demo.uuid(200 + item.id)]) { _, n in n } } + automatic
    }
}
