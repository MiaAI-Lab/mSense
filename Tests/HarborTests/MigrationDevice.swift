import Foundation

@testable import Harbor

/// A completely local fixture. Revision timestamps intentionally differ from
/// filenames, just as they can on a 26.1 appliance.
actor MigrationDevice {
    enum Fault {
        case none, shortList, changedExport, oldNative, missingSchedule, missingLockout, connectedNAT, movedPriority,
            lostStage, partialStage, changedNative, lostSwitch, failedReload, missingHistory, changedSettings,
            rejectedTest, failProbe, runtimeMismatch, mismatchEditor, validation
    }
    var fault: Fault = .none
    var records: [Row] = []
    var originals = Rehearsal.legacy
    var history = [(row: Object, xml: Data, rules: [Row])]()
    var commands = [String]()
    var timer = ""
    var serial = 1

    nonisolated func client() -> PolicyClient { PolicyClient { try await self.dispatch($0, body: $1) } }
    func setFault(_ f: Fault) { fault = f }
    func probe() throws { if fault == .failProbe { throw Problem("Probe unavailable") } }
    func initialize() {
        if fault == .oldNative { records = [Rehearsal.installed[0]] }
        save()
    }
    func anotherChange() {
        fault = .changedSettings
        save()
    }
    func expire() {
        if !timer.isEmpty, let saved = history.first(where: { $0.row["id"] as? String == "config-\(timer).xml" }) {
            records = saved.rules
            timer = ""
            save()
        }
    }
    func save() {
        serial += 1
        let stamp = String(1_700_000_000 + serial)
        let label = stamp + ".01"
        let id = "config-" + stamp + ".0097.xml"
        let data = Data(xml(label).utf8)
        let row: Object = ["id": id, "time": label, "filesize": data.count]
        history.insert((row, data, records), at: 0)
        if history.count > 10 { history.removeLast() }
    }

    func serialize(_ r: Row) -> String {
        let key = r["@uuid"] ?? r["uuid"] ?? ""
        var xml = "<rule uuid=\"\(key)\">"
        func nodes(_ row: Row) -> String {
            row.keys.sorted().map { tag in "<\(tag)>\(row[tag] ?? "")</\(tag)>" }.joined()
        }
        xml += nodes(r.filter { !$0.key.contains(".") && !["@uuid", "uuid"].contains($0.key) })
        for side in ["source", "destination"] {
            let fields = r.filter { $0.key.hasPrefix(side + ".") }.map {
                (String($0.key.dropFirst(side.count + 1)), $0.value)
            }
            if !fields.isEmpty { xml += "<\(side)>" + nodes(Row(uniqueKeysWithValues: fields)) + "</\(side)>" }
        }
        return xml + "</rule>"
    }
    func xml(_ rev: String) -> String {
        let setting = fault == .changedSettings ? "changed" : "unchanged"
        let schedule = fault == .missingSchedule ? "" : "<schedule><name>Evenings</name></schedule>"
        let nat = fault == .connectedNAT ? "<rule><associated-rule-id>old_demo_ref</associated-rule-id></rule>" : ""
        return """
            <opnsense><revision><time>\(rev)</time></revision>
            <system><setting>\(setting)</setting><backupcount>10</backupcount></system>
            <nat>\(nat)</nat><schedules>\(schedule)</schedules>
            <filter>\(originals.map(serialize).joined())</filter>
            <OPNsense><Firewall><Filter version="1.0.5"><rules>\(records.map(serialize).joined())</rules></Filter></Firewall></OPNsense>
            </opnsense>
            """
    }
    var exported: [Row] { originals.enumerated().map { LegacyMapping.export($0.element, at: $0.offset) } }
    func exportCSV() -> Data {
        var rows = exported
        guard !rows.isEmpty else { return Data() }
        let fields = rows[0].keys.sorted()
        if fault == .changedExport { rows[2]["destination_port"] = "25" }
        return Data(
            ([fields.joined(separator: ";")]
                + rows.map { row in
                    fields.map { row[$0] ?? "" }.joined(separator: ";")
                }).joined(separator: "\n").utf8)
    }
    func feed() -> [Row] {
        var snapshot = RuleSnapshot()
        snapshot.legacy = originals
        let refs = MigrationPlan.references(exported, source: snapshot)
        var rows = fault == .missingLockout ? [Rehearsal.automatic[0]] : Rehearsal.automatic
        rows += refs
        if fault == .movedPriority { rows[2]["sort_order"] = "400000.1000001" }
        for record in records {
            var row = record
            let group = record.firstValue("interface").csv.count == 1 ? 400000 : 200000
            row["sort_order"] = String(format: "%06d.0%06d", group, Int(record["sequence"] ?? "") ?? 1)
            rows.append(row)
        }
        return rows.sorted { $0.firstValue("sort_order") < $1.firstValue("sort_order") }
    }

    func editor(_ row: Row) -> Object {
        var fields: Object = row
        let schema = Rehearsal.schema
        for (key, options) in schema.options {
            var entries: Object = [:]
            for option in options {
                entries[option.id] =
                    ["value": option.name, "selected": row.firstValue(key).csv.contains(option.id) ? 1 : 0] as Object
            }
            fields[key] = entries
        }
        return ["rule": fields]
    }
    func dispatch(_ path: String, body: Data?) throws -> Data {
        commands.append((body == nil ? "GET " : "POST ") + path)
        func json(_ o: Object) throws -> Data { try JSONSerialization.data(withJSONObject: o) }
        let last = String(path.split(separator: "/").last ?? "")
        if body == nil {
            switch path {
            case "core/firmware/info": return try json(["product_version": "26.1.11_10"])
            case "firewall/filter/getRule": return try json(editor(Rehearsal.schema.values))
            case "firewall/migration/countRules": return try json(["count": originals.count, "status": "ok"])
            case "firewall/migration/downloadRules": return exportCSV()
            case "firewall/filter/searchRule?show_all=1":
                var rows = feed()
                for i in rows.indices where rows[i].isEnabled {
                    rows[i]["pf_rules"] = fault == .runtimeMismatch && rows[i].origin == .managed ? "3" : "1"
                    rows[i]["packets"] = "0"
                }
                return try json(["rows": rows, "total": rows.count])
            case "firewall/filter/searchRule":
                let rows = feed()
                return try json(["rows": rows, "total": rows.count + (fault == .shortList ? 1 : 0)])
            case "firewall/filter/listNetworkSelectOptions":
                return try json([
                    "networks": [
                        "items": Dictionary(uniqueKeysWithValues: Rehearsal.schema.networks.map { ($0.id, $0.name) })
                    ]
                ])
            case "firewall/filter/listPortSelectOptions": return try json(["ports": ["items": ["https": "HTTPS"]]])
            case "core/backup/backups/this":
                return try json(["items": fault == .missingHistory ? [] : history.map { $0.row }])
            default:
                if path.hasPrefix("core/backup/download/this/"),
                    let file = history.first(where: { $0.row["id"] as? String == last })
                {
                    return file.xml
                }
                if path.hasPrefix("firewall/filter/getRule/"), var record = records.first(where: { $0["uuid"] == last })
                {
                    if fault == .mismatchEditor { record["source_net"] = "192.0.2.100" }
                    return try json(editor(record))
                }
                throw Problem("Unsupported read " + path)
            }
        }
        switch path {
        case "firewall/filter/savepoint":
            save()
            return try json(["status": "ok", "revision": history[0].row["time"]!, "retention": "10"])
        case "firewall/filter/set":
            let object = try API.object(body!)
            guard let filter = object["filter"] as? Object, filter.keys.count == 1,
                let rules = filter["rules"] as? Object,
                let batch = rules["rule"] as? [String: Row], batch.count == 17
            else { throw Problem("Invalid batch") }
            let starting = records.isEmpty
            if fault == .validation {
                return try json(["result": "failed", "validations": ["filter.rules": "Demo error"]])
            }
            if starting {
                guard batch.values.allSatisfy({ $0["enabled"] == "0" }) else { throw Problem("Unsafe initial state") }
                records = batch.values.sorted { Int($0["sequence"]!)! < Int($1["sequence"]!)! }.enumerated().map {
                    i, row in
                    row.merging(["uuid": Demo.uuid(300 + i)]) { _, n in n }
                }
                if fault == .partialStage { records.removeLast() }
            } else {
                if fault == .rejectedTest { return try json(["result": "failed"]) }
                for i in records.indices {
                    let id = records[i]["uuid"]!
                    guard let item = batch[id], item["destination_net"] != nil else {
                        throw Problem("Missing identity or fields")
                    }
                    records[i] = item.merging(["uuid": id]) { _, n in n }
                }
            }
            if fault == .changedNative { records[1]["destination_port"] = "7" }
            save()
            if fault == .lostStage { throw URLError(.timedOut) }
            return try json(["result": "saved"])
        case "firewall/migration/flush":
            guard !originals.isEmpty, records.count == 17, records.filter(\.isEnabled).count == 12, timer.isEmpty else {
                throw Problem("Tried to retire originals without a verified replacement.")
            }
            originals = []
            save()
            if fault == .lostSwitch { throw URLError(.timedOut) }
            return try json(["status": "ok"])
        case "firewall/filter/apply":
            if fault == .failedReload { throw URLError(.timedOut) }
            return try json(["status": "ok"])
        default:
            if path.hasPrefix("firewall/filter/apply/"),
                history.contains(where: { $0.row["id"] as? String == "config-" + last + ".xml" })
            {
                timer = last
                return try json(["status": "OK\n"])
            }
            if path.hasPrefix("firewall/filter/cancelRollback/"), last == timer {
                timer = ""
                return try json(["status": ""])
            }
            if path.hasPrefix("firewall/filter/revert/"),
                let file = history.first(where: { $0.row["id"] as? String == "config-" + last + ".xml" })
            {
                records = file.rules
                save()
                return try json(["status": "ok"])
            }
            if path.hasPrefix("core/backup/revertBackup/"),
                let file = history.first(where: { $0.row["id"] as? String == last })
            {
                records = file.rules
                originals = Rehearsal.legacy
                save()
                return try json(["status": "reverted"])
            }
            throw Problem("Unsupported write " + path)
        }
    }
}
