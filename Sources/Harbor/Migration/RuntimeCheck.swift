import Foundation

/// The saved configuration can be correct even if packet filter skipped a rule.
/// Compare the running PF expansion counts by original index and native UUID.
/// These counters do not prove end-to-end behavior or account for prior states.
struct RuntimeCheck: Sendable {
    enum Scope { case originals, trial, installed }
    var loaded = 0
    var inactiveScheduled = 0
    var missing = [Int]()
    var different = [Int]()
    var unexpected = [Int]()
    var matchedNative = 0
    var acceptable: Bool { loaded > 0 && missing.isEmpty && different.isEmpty && unexpected.isEmpty }
    var guidance: String {
        var parts = [String]()
        func values(_ items: [Int]) -> String { items.map { "#" + String($0) }.joined(separator: ", ") }
        if !missing.isEmpty { parts.append("No running filter statistics for " + values(missing) + ".") }
        if !different.isEmpty { parts.append("Running entry counts differ for " + values(different) + ".") }
        if !unexpected.isEmpty { parts.append("Unexpected active entries for " + values(unexpected) + ".") }
        if parts.isEmpty && loaded == 0 { parts.append("Could not confirm any loaded rules.") }
        return parts.joined(separator: " ")
    }
    init(plan: MigrationPlan, rows: [Row], ids: [String], scope: Scope) throws {
        let needNative = scope != .originals
        let needOriginal = scope != .installed
        let old = Dictionary(grouping: rows.filter { $0.legacyIndex != nil }, by: { $0.legacyIndex ?? -1 })
        let new = Dictionary(grouping: rows.filter { $0.origin == .managed }, by: { $0.firstValue("uuid") })
        guard !needNative || ids.count == plan.count,
            needOriginal ? old.count == plan.active : old.isEmpty,
            !needNative || new.count == ids.count
        else { throw Problem("Runtime rule identities differ from the reviewed policy.") }
        func expansion(_ row: Row?) -> Int {
            guard let row else { return 0 }
            if let exact = Int(row["pf_rules"] ?? "") { return max(0, exact) }
            return 0
        }
        for item in plan.items {
            let index = item.id
            let legacy = old[index]?.first
            let native = needNative ? new[ids[index]]?.first : nil
            if needOriginal && item.enabled {
                guard old[index]?.count == 1, legacy?["action"] == item.fields["action"],
                    legacy?["description"] == item.fields["description"]
                else {
                    throw Problem("Could not identify original rule \(index+1) in the runtime report.")
                }
            }
            if needNative {
                guard new[ids[index]]?.count == 1, native?["sequence"] == item.fields["sequence"],
                    native?["enabled"] == item.fields["enabled"]
                else {
                    throw Problem("Could not identify native rule \(index+1) in the runtime report.")
                }
            }
            let before = expansion(legacy)
            let after = expansion(native)
            if !item.enabled {
                if before > 0 || after > 0 { unexpected.append(index + 1) }
            } else if scope == .trial && before != after {
                different.append(index + 1)
            } else if max(before, after) == 0 {
                if item.scheduled { inactiveScheduled += 1 } else { missing.append(index + 1) }
            } else {
                loaded += 1
                if let n = Int(native?["packets"] ?? ""), n > 0 { matchedNative += 1 }
            }
        }
    }
}

extension MigrationReader {
    func runtime(_ plan: MigrationPlan, ids: [String] = [], scope: RuntimeCheck.Scope) async throws -> RuntimeCheck {
        let data = try await client.filterStats()
        let rows = try API.parse(data, .rules)
        let json = try API.object(data)
        guard Int(JSONFields.text(json["total"]) ?? "") == rows.count else {
            throw Problem("Incomplete response for live packet-filter statistics.")
        }
        return try RuntimeCheck(plan: plan, rows: rows, ids: ids, scope: scope)
    }
    func requireRuntime(_ plan: MigrationPlan, ids: [String] = [], scope: RuntimeCheck.Scope) async throws {
        let result = try await runtime(plan, ids: ids, scope: scope)
        guard result.acceptable else {
            throw Problem(result.guidance + " Verify the running policy before proceeding.")
        }
    }
}
