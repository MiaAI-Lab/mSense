import Foundation

struct RuleState: Sendable {
    enum Kind { case original, disabled, overlap, native }
    let kind: Kind
    let revision: String
    let ids: [String]
}

extension MigrationReader {
    /// Check the saved XML, migration export, API evaluation list and optionally
    /// every native editor record. A matching count is never enough to proceed.
    func state(_ plan: MigrationPlan, journal: MigrationJournal, inspectEditors: Bool = false) async throws -> RuleState
    {
        guard plan.ready, !plan.digest.isEmpty, plan.digest == journal.digest, let original = plan.source,
            plan.count == journal.count, plan.active == journal.enabled, try await version() == plan.version
        else {
            throw Problem("The reviewed policy or OPNsense version changed. No further changes will be made.")
        }
        let revisions = try await revisions()
        guard let head = revisions.first, revisions.contains(where: { $0.rollbackID == journal.baseline }) else {
            throw Problem("The original recovery point is missing. Stop and keep the offline backup.")
        }
        async let rules = feed()
        async let legacy = originals()
        let snapshot = try await head.read(client).snapshot
        guard snapshot.unrelatedDigest == original.unrelatedDigest, snapshot.hasFilter else {
            throw Problem(
                "Another setting changed outside these filter rules. Review the configuration history before proceeding."
            )
        }
        let records = try await legacy
        let rows = try await rules
        let generated = rows.filter { $0.origin == .automatic && $0.legacyIndex == nil }
        let saved = rows.filter { $0.legacyIndex != nil }
        let managed = rows.filter { $0.origin == .managed }
        guard rows.count == generated.count + saved.count + managed.count,
            MigrationPlan.automaticSignature(generated) == MigrationPlan.automaticSignature(plan.automatic)
        else {
            throw Problem("Generated rules changed or an unknown filter record appeared.")
        }
        let hasLegacy = !snapshot.legacy.isEmpty
        if hasLegacy {
            guard snapshot.legacy == original.legacy, records == plan.export,
                saved.compactMap(\.legacyIndex) == plan.evaluationOrder.filter(\.enabled).map(\.id)
            else { throw Problem("The original rules changed or moved. Do not remove them.") }
            for row in saved {
                guard let i = row.legacyIndex, plan.items.indices.contains(i),
                    row["action"] == plan.items[i].fields["action"],
                    row["description"] == plan.items[i].fields["description"],
                    MigrationPlan.priority(row) == plan.items[i].priority
                else { throw Problem("Original filter identity changed.") }
            }
        } else if !saved.isEmpty || !records.isEmpty {
            throw Problem("The legacy list and configuration history disagree.")
        }

        let kind: RuleState.Kind
        var ids = [String]()
        if snapshot.native.isEmpty {
            guard hasLegacy, managed.isEmpty else {
                throw Problem("The filter set is incomplete. Use the original recovery point immediately.")
            }
            kind = .original
        } else {
            guard snapshot.native.count == plan.count, managed.count == plan.count else {
                throw Problem(
                    "Native count mismatch. Expected \(plan.count), received \(snapshot.native.count). The switch is blocked."
                )
            }
            let disabled = snapshot.native.allSatisfy { $0["enabled"] == "0" }
            guard hasLegacy || !disabled || plan.active == 0 else {
                throw Problem(
                    "All native rules are disabled and the originals are missing. Recover the original backup.")
            }
            kind = !hasLegacy ? .native : disabled ? .disabled : .overlap
            let bySeq = Dictionary(grouping: snapshot.native, by: { $0.firstValue("sequence") })
            let ordered = plan.evaluationOrder
            for (i, entry) in managed.enumerated() {
                let expected = ordered[i]
                guard entry.hasUUID, entry["sequence"] == expected.fields["sequence"],
                    MigrationPlan.priority(entry) == expected.priority,
                    entry["enabled"] == (disabled ? "0" : expected.fields["enabled"]),
                    entry["action"] == expected.fields["action"]
                else {
                    throw Problem("A native rule has a different priority, order, action or enabled flag.")
                }
            }
            let byID = Dictionary(grouping: managed, by: { $0.firstValue("uuid") })
            for item in plan.items {
                let expected = disabled ? item.disabledCopy : item.fields
                guard let candidates = bySeq[expected.firstValue("sequence")], candidates.count == 1,
                    let actual = candidates.first,
                    let uuid = actual["@uuid"], UUID(uuidString: uuid) != nil, byID[uuid]?.count == 1,
                    byID[uuid]?.first?["sequence"] == expected["sequence"]
                else {
                    throw Problem("Couldn’t verify the identity of rule \(item.id+1).")
                }
                try Self.compare(expected: expected, actual: actual, index: item.id)
                ids.append(uuid)
            }
            guard Set(ids).count == plan.count, journal.ruleIDs.isEmpty || ids == journal.ruleIDs else {
                throw Problem("Native rule IDs have changed. mSense stopped to avoid targeting the wrong rules.")
            }
            if inspectEditors {
                for (i, id) in ids.enumerated() {
                    try Task.checkCancellation()
                    let detail = try await client.read(.rule, uuid: id)
                    try Self.compare(
                        expected: disabled ? plan.items[i].disabledCopy : plan.items[i].fields, actual: detail.values,
                        index: i)
                }
            }
        }
        guard try await HistoryRevision.latest(client) == head else {
            throw Problem("The firewall changed during verification. Recheck its saved state.")
        }
        return RuleState(kind: kind, revision: head.rollbackID, ids: ids)
    }

    static func compare(expected: Row, actual: Row, index: Int) throws {
        var fields = Set(expected.keys).union(actual.keys)
        fields.subtract(["@uuid", "sort_order", "prio_group"])
        let different = fields.filter { key in
            let a = actual[key] ?? ""
            let e = expected[key] ?? ""
            if key == "tcpflags_any" && ["0", ""].contains(a) && ["0", ""].contains(e) { return false }
            if FormSchema.multiple.contains(key) { return a.csv.sorted() != e.csv.sorted() }
            return a != e
        }
        guard different.isEmpty else {
            throw Problem(
                "Rule \(index+1) differs in " + different.sorted().map(FormSchema.title).joined(separator: ", ") + ".")
        }
    }
}

extension MigrationPlan {
    var evaluationOrder: [MigrationItem] {
        items.sorted { ($0.priority ?? -1, $0.id) < ($1.priority ?? -1, $1.id) }
    }
}
