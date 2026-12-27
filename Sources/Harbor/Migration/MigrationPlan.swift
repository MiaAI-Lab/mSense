import CryptoKit
import Foundation

struct MigrationItem: Identifiable, Sendable {
    let id: Int
    let exported: Row
    var fields: Row
    var priority: Int?
    var issues = [String]()
    var notes = [String]()
    var natMarker = false
    var wasClassifiedAutomatic = false
    var scheduled: Bool { !fields.firstValue("sched").isEmpty }
    var enabled: Bool { fields.isEnabled }
    var disabledCopy: Row { fields.merging(["enabled": "0"]) { _, new in new } }
}

struct MigrationPlan: Sendable {
    let version: String
    let schema: FormSchema
    let revision: HistoryRevision?
    let source: RuleSnapshot?
    let automatic: [Row]
    var items = [MigrationItem]()
    var issues = [String]()
    var verified: Bool { source != nil && revision != nil }
    var blocked: Bool { !issues.isEmpty || items.contains { !$0.issues.isEmpty } }
    var ready: Bool { verified && !blocked && !items.isEmpty }
    var active: Int { items.filter(\.enabled).count }
    var marked: [Int] { items.filter(\.natMarker).map { $0.id + 1 } }
    var scheduled: Int { items.filter(\.scheduled).count }
    var export: [Row] { items.map(\.exported) }
    var count: Int { items.count }
    var digest: String {
        let object: [String: Any] = [
            "export": export, "version": version, "intended": items.map(\.fields),
            "other": source?.unrelatedDigest ?? "", "originals": source?.legacy ?? [],
            "generated": Self.automaticSignature(automatic),
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: .sortedKeys) else { return "" }
        return Data(SHA256.hash(data: data)).base64EncodedString()
    }

    static func automaticSignature(_ rules: [Row]) -> [Row] {
        // OPNsense renumbers the legacy subsequence as records leave it.
        // Compare the generator order, priority and rule data, ignoring only display metadata.
        rules.map { row in
            row.filter { k, _ in
                !["sort_order", "category_colors", "categories_display"].contains(k) && !k.hasPrefix("%")
            }
            .merging(["priority_group": String(row.firstValue("sort_order").prefix(6))]) { _, new in new }
        }
    }

    init(
        version: String, exported: [Row], count: Int, feed: [Row], schema: FormSchema, revision: HistoryRevision? = nil,
        snapshot: RuleSnapshot? = nil
    ) {
        self.version = version
        self.schema = schema
        self.revision = revision
        self.source = snapshot
        automatic = feed.filter { $0.origin == .automatic && $0.legacyIndex == nil }
        if version != "26.1" && !version.hasPrefix("26.1.") && !version.hasPrefix("26.1_") {
            issues.append("This migration is verified against the OPNsense 26.1 API only.")
        }
        if exported.isEmpty { issues.append("No saved legacy filter rules were found.") }
        if count != exported.count {
            issues.append("The migration count differs from the export. Refresh and try again.")
        }
        if exported.count > 500 { issues.append("This batch is too large for a single verified migration.") }
        let ids = exported.compactMap { UUID(uuidString: $0["@uuid"] ?? "") }
        if Set(ids).count != exported.count { issues.append("A saved rule has a missing, invalid or repeated ID.") }
        if feed.contains(where: { $0.origin == .managed }) || snapshot?.native.isEmpty == false {
            issues.append("Native rules already exist. Merging two rule sets could change their order.")
        }
        let active = feed.filter { $0.legacyIndex != nil }
        if active.count + automatic.count != feed.count && !feed.contains(where: { $0.origin == .managed }) {
            issues.append("Some filter records have no verified origin.")
        }
        if !automatic.contains(where: {
            $0["ref"] == "system_advanced_firewall.php#noantilockout" && $0["action"] == "pass" && $0.isEnabled
        }) {
            issues.append(
                "No active OPNsense anti-lockout pass rule was found. Restore independent management access first.")
        }
        if automatic.contains(where: { item in
            guard let p = Self.priority(item) else { return true }
            return (200000...400000).contains(p)
        }) {
            issues.append("A generated rule could change position relative to the saved rules.")
        }
        let references = Dictionary(grouping: active, by: { $0.legacyIndex ?? -1 })
        if active.count != exported.filter(\.isEnabled).count {
            issues.append("The enabled count differs from the filter list.")
        }
        if let snapshot {
            if snapshot.revision != revision?.time { issues.append("The backup does not match the selected revision.") }
            if snapshot.legacy.count != exported.count {
                issues.append("The backup and export have different rule counts.")
            }
            if !snapshot.hasFilter {
                issues.append("This backup has no native Filter section for a timed restoration.")
            }
            if snapshot.retention < 8 { issues.append("Keep at least eight configuration revisions during migration.") }
            if snapshot.hasSync { issues.append("Coordinated migration is required for synchronized firewalls.") }
        }
        for (i, record) in exported.enumerated() {
            var item = MigrationItem(id: i, exported: record, fields: record.filter { $0.key != "@uuid" })
            if record["sequence"] != String(1 + 10 * i) || !["0", "1"].contains(record["enabled"]) {
                item.issues.append("Invalid sequence or enabled flag.")
            }
            let matches = references[i] ?? []
            if record.isEnabled {
                if matches.count == 1, let row = matches.first,
                    row["action"] == record["action"], row["description"] == record["description"],
                    row.isEnabled, let priority = Self.priority(row)
                {
                    item.priority = priority
                    item.wasClassifiedAutomatic = row.flag("is_automatic")
                    item.natMarker = !row.firstValue("associated-rule-id", "associated_rule_id").isEmpty
                    if row.firstValue("sched") != record.firstValue("sched")
                        || row.firstValue("direction", fallback: "in") != record["direction"]
                    {
                        item.issues.append("The live rule differs from the export.")
                    }
                } else {
                    item.issues.append("Missing or ambiguous entry in the active filter list.")
                }
            } else if !matches.isEmpty {
                item.issues.append("A disabled rule is present in the active filter list.")
            }
            if let snapshot, snapshot.legacy.indices.contains(i) {
                let original = snapshot.legacy[i]
                let comparison = LegacyMapping.compare(original, with: record, at: i)
                if !comparison.mismatches.isEmpty {
                    item.issues.append(
                        "Backup differs in " + comparison.mismatches.map(FormSchema.title).joined(separator: ", ") + "."
                    )
                }
                if !comparison.unmapped.isEmpty {
                    item.issues.append("Unsupported legacy fields need attention before migration.")
                }
                item.fields = comparison.target
                let priorities = LegacyMapping.priorities(original, snapshot: snapshot)
                if priorities.before != priorities.after || (item.enabled && item.priority != priorities.before) {
                    item.issues.append("The native rule would have a different priority.")
                }
                item.priority = priorities.before
                item.natMarker = !original.firstValue("associated-rule-id").isEmpty
                if item.natMarker {
                    if !LegacyMapping.natMatches(original, snapshot: snapshot).isEmpty {
                        item.issues.append("A saved port forward still references this filter rule.")
                    } else {
                        item.notes.append(
                            "Old NAT reference. No saved forward has this ID. The filter stays independent. Test the related traffic before switching."
                        )
                    }
                }
                if item.scheduled && !snapshot.schedules.contains(item.fields.firstValue("sched")) {
                    item.issues.append("Schedule missing from the backup.")
                }
            }
            if item.scheduled { item.notes.append("Uses an existing schedule. Test its on and off periods.") }
            if !item.fields.flag("quick") {
                item.issues.append(
                    "A rule that continues after matching cannot safely run in parallel during the trial.")
            }
            Self.validate(&item, schema: schema)
            items.append(item)
        }
        let observed = active.compactMap(\.legacyIndex)
        let predicted = items.filter(\.enabled).sorted { ($0.priority ?? -1, $0.id) < ($1.priority ?? -1, $1.id) }.map(
            \.id)
        if observed != predicted { issues.append("The new policy could run in a different order.") }
    }
    static func priority(_ row: Row) -> Int? {
        let fields = row.firstValue("sort_order").split(separator: ".")
        guard fields.count == 2, fields[0].count == 6, String(fields[0]).numeric, String(fields[1]).numeric else {
            return nil
        }
        return Int(fields[0])
    }

    static func validate(_ item: inout MigrationItem, schema: FormSchema) {
        var invalid = [String]()
        for (key, value) in item.fields {
            guard schema.values[key] != nil, JSONFields.visible(key), !FormSchema.excluded.contains(key) else {
                invalid.append(key)
                continue
            }
            if !value.isEmpty, let options = schema.options[key] {
                var resolved = [String]()
                for v in value.csv {
                    let choices = options.filter {
                        $0.id == v || (key == "protocol" && $0.id.caseInsensitiveCompare(v) == .orderedSame)
                    }
                    if choices.count == 1, let first = choices.first {
                        resolved.append(first.id)
                    } else {
                        invalid.append(key)
                    }
                }
                if resolved.count != value.csv.count || resolved.isEmpty {
                    invalid.append(key)
                } else {
                    item.fields[key] = resolved.joined(separator: ",")
                }
            }
        }
        for (field, value) in schema.values where item.fields[field] == nil {
            if !LegacyMapping.extras.contains(field) || (!value.isEmpty && !(field == "tcpflags_any" && value == "0")) {
                invalid.append(field)
            } else {
                item.fields[field] = value
            }
        }
        if !invalid.isEmpty {
            item.issues.append(
                "Unverified field or selection in "
                    + Set(invalid).sorted().map(FormSchema.title).joined(separator: ", ") + ".")
        }
        // Legacy rules can have an empty label. Keep it, even though mSense
        // requires a descriptive name when creating a rule from scratch.
        var validation = item.fields
        if validation.firstValue("description").clean.isEmpty { validation["description"] = "Existing rule" }
        let check = Change(
            resource: .rule, intent: .add, uuid: nil, schema: schema, original: schema.values, fields: validation)
        item.issues += check.errors()
    }
}

extension MigrationPlan {
    // For reconstructing the reviewed model after the original list was removed,
    // and for rehearsals. This never substitutes for independent live read-back.
    static func references(_ entries: [Row], source: RuleSnapshot) -> [Row] {
        entries.enumerated().compactMap { i, r -> Row? in
            guard r.isEnabled, source.legacy.indices.contains(i) else { return nil }
            let priority = LegacyMapping.priorities(source.legacy[i], snapshot: source).before
            return [
                "legacy": "1", "enabled": "1", "seq": String(i), "ref": "firewall_rules_edit.php?if=original&id=\(i)",
                "action": r.firstValue("action"), "description": r.firstValue("description"),
                "direction": r.firstValue("direction"),
                "sched": r.firstValue("sched"), "sort_order": String(format: "%06d.1%06d", priority, i),
            ]
        }.sorted { $0.firstValue("sort_order") < $1.firstValue("sort_order") }
    }
}
