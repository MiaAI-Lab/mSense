import Foundation

struct MigrationReader: Sendable {
    let client: PolicyClient

    func version() async throws -> String {
        let obj = try await client.get("core/firmware/info")
        guard let result = (obj["product"] as? Object ?? obj)["product_version"] as? String else {
            throw Problem("Couldn’t confirm the OPNsense version.")
        }
        return result
    }

    func feed() async throws -> [Row] {
        let raw = try await client.send(SectionID.rules.path, nil)
        let object = try API.object(raw)
        let rows = try API.parse(raw, .rules)
        guard let total = Int(JSONFields.text(object["total"]) ?? ""), total == rows.count else {
            throw Problem("OPNsense returned an incomplete filter list. No further changes will be made.")
        }
        return rows
    }

    func originals() async throws -> [Row] {
        let response = try await client.get("firewall/migration/countRules")
        guard PolicyClient.status(response) == "ok", let count = Int(JSONFields.text(response["count"]) ?? ""),
            count >= 0
        else {
            throw Problem("Couldn’t verify the legacy rule count.")
        }
        let data = try await client.send("firewall/migration/downloadRules", nil)
        let items = data.isEmpty && count == 0 ? [] : try LegacyExport.records(data)
        guard items.count == count else { throw Problem("The saved filter count changed. Refresh before continuing.") }
        return items
    }

    func schema() async throws -> FormSchema {
        var schema = try await client.read(.rule)
        async let networks = client.get("firewall/filter/listNetworkSelectOptions")
        async let ports = client.get("firewall/filter/listPortSelectOptions")
        schema.networks = FormSchema.menu(try await networks, groups: ["networks", "aliases"])
        schema.ports = FormSchema.menu(try await ports, groups: ["aliases", "ports"])
        guard !schema.networks.isEmpty, !schema.ports.isEmpty else {
            throw Problem("Couldn’t verify network or port aliases.")
        }
        return schema
    }

    func scan(includeBackup: Bool) async throws -> MigrationPlan {
        let rev = includeBackup ? try await HistoryRevision.latest(client) : nil
        async let records = originals()
        async let model = schema()
        async let live = feed()
        async let release = version()
        let items = try await records
        let snapshot = try await rev?.read(client).snapshot
        let plan = try await MigrationPlan(
            version: release, exported: items, count: items.count, feed: live, schema: model, revision: rev,
            snapshot: snapshot)
        if let rev, try await HistoryRevision.latest(client) != rev {
            throw Problem("The firewall changed during review. Run the checks again.")
        }
        return plan
    }
}

extension MigrationReader {
    func protect(_ plan: MigrationPlan, to url: URL, password: String) async throws -> CopyReceipt {
        guard plan.ready, let revision = plan.revision, try await HistoryRevision.latest(client) == revision else {
            throw Problem("The reviewed revision changed. Start a fresh review before saving.")
        }
        let copy = try await revision.read(client)
        guard copy.snapshot.legacy == plan.source?.legacy, copy.snapshot.native.isEmpty,
            copy.snapshot.unrelatedDigest == plan.source?.unrelatedDigest
        else {
            throw Problem("The backup changed during review.")
        }
        try RecoveryCopy.save(copy.data, to: url, password: password)
        return CopyReceipt(
            digest: plan.digest, revision: revision, archive: url,
            checksum: MigrationJournal.checksum(try Data(contentsOf: url)))
    }
    func revisions() async throws -> [HistoryRevision] {
        let info = try await client.get("core/backup/backups/this")
        guard let raw = info["items"] as? [Object], let first = raw.first, HistoryRevision(object: first) != nil else {
            throw Problem("No verifiable configuration history is available.")
        }
        return raw.compactMap(HistoryRevision.init(object:))
    }
    func baseline(_ journal: MigrationJournal) async throws -> RuleSnapshot {
        guard journal.valid,
            let rev = try await revisions().first(where: { $0.rollbackID == journal.baseline })
        else {
            throw Problem("The original history revision is no longer available. Keep your encrypted recovery copy.")
        }
        let copy = try await rev.read(client)
        guard MigrationJournal.checksum(copy.data) == journal.baselineHash, copy.snapshot.legacy.count == journal.count,
            copy.snapshot.native.isEmpty
        else {
            throw Problem("The original backup could not be authenticated against the recovery record.")
        }
        return copy.snapshot
    }

    /// Reconstruct a previously approved plan solely from the original snapshot.
    /// The resulting digest must match the one recorded before the first write.
    func resume(_ journal: MigrationJournal) async throws -> MigrationPlan {
        let original = try await baseline(journal)
        guard let revision = try await revisions().first(where: { $0.rollbackID == journal.baseline }) else {
            throw Problem("Original revision unavailable.")
        }
        let generated = try await feed().filter { $0.origin == .automatic && $0.legacyIndex == nil }
        let records = original.legacy.enumerated().map { i, row in LegacyMapping.export(row, at: i) }
        let feed = generated + MigrationPlan.references(records, source: original)
        let plan = try await MigrationPlan(
            version: version(), exported: records, count: records.count, feed: feed, schema: schema(),
            revision: revision, snapshot: original)
        guard plan.ready, journal.digest == plan.digest, journal.version == plan.version else {
            throw Problem(
                "The policy, generated rules or available options changed. Recovery cannot proceed automatically.")
        }
        return plan
    }
}
