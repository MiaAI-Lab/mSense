import Foundation

/// Administrative writes live here. Opening the wizard, reviewing a plan,
/// making an encrypted copy, reconnecting and rechecking never call these methods.
/// There is intentionally no unattended or CLI entry point for migration.
actor MigrationEngine {
    typealias Probe = @Sendable () async throws -> Void
    let reader: MigrationReader
    let store: JournalStore
    private let probe: Probe
    private var busy = false
    private var trialBegan: ContinuousClock.Instant?
    private var settleFrom: ContinuousClock.Instant?
    private var testedID = ""
    private let now: @Sendable () -> Date
    private let instant: @Sendable () -> ContinuousClock.Instant
    private var api: API?
    var client: PolicyClient { reader.client }

    init(profile: Profile) {
        let connection = API(profile)
        api = connection
        reader = MigrationReader(client: PolicyClient(api: connection))
        store = JournalStore(profile: profile)
        now = { Date() }
        instant = { ContinuousClock.now }
        probe = {
            // Force a separate TCP/TLS session. An established management
            // connection can outlive a rule change due to firewall state.
            let fresh = API(profile)
            defer { fresh.session.invalidateAndCancel() }
            let response = try API.object(await fresh.request("firewall/migration/countRules"))
            guard PolicyClient.status(response) == "ok", response["count"] != nil else {
                throw Problem("Could not confirm a new management connection.")
            }
        }
    }
    init(
        client: PolicyClient, store: JournalStore, now: @escaping @Sendable () -> Date,
        instant: @escaping @Sendable () -> ContinuousClock.Instant, probe: @escaping Probe
    ) {
        reader = MigrationReader(client: client)
        self.store = store
        self.probe = probe
        self.now = now
        self.instant = instant
    }
    deinit { api?.session.invalidateAndCancel() }

    private func enter() throws {
        guard !busy else { throw Problem("Another migration step is in progress.") }
        busy = true
    }
    private func current(_ plan: MigrationPlan, _ phases: [MigrationJournal.Phase]) throws -> MigrationJournal {
        guard plan.ready, let value = try store.read(), phases.contains(value.phase),
            value.digest == plan.digest, value.count == plan.count, value.enabled == plan.active
        else {
            throw Problem("The recovery record or review changed. Reopen migration and recheck.")
        }
        return value
    }
    private func unchanged(_ journal: MigrationJournal, at revision: String) async throws {
        try Task.checkCancellation()
        guard try store.read() == journal, try await HistoryRevision.latest(client).rollbackID == revision else {
            throw Problem("Another change was detected. mSense stopped before its next request.")
        }
    }
    /// The inherited model set action validates this entire rules collection
    /// before saving. The CSV upload action can save only a subset on failure.
    /// Always send complete rules, even on activation, never bare enabled flags.
    private func writeBatch(_ plan: MigrationPlan, ids: [String]? = nil) async throws {
        var batch = [String: Row]()
        if let ids {
            guard ids.count == plan.count, Set(ids.compactMap { UUID(uuidString: $0) }).count == plan.count else {
                throw Problem("Native identities are incomplete.")
            }
            for item in plan.items { batch[ids[item.id]] = item.fields }
        } else {
            for item in plan.items { batch["new_\(item.id)"] = item.disabledCopy }
        }
        let result = try await client.post("firewall/filter/set", ["filter": ["rules": ["rule": batch]]])
        guard PolicyClient.status(result) == "saved", result["validations"] == nil else {
            throw Problem("The batch was not confirmed. Recheck the saved rules before proceeding.")
        }
    }

    func stage(_ plan: MigrationPlan, copy: CopyReceipt, consent: MigrationConsent) async throws -> MigrationJournal {
        try enter()
        defer { busy = false }
        guard consent.canStage(plan), try store.read() == nil, plan.active > 0 else {
            throw Problem("Complete the review, recovery and access checks before staging.")
        }
        try copy.verify(for: plan)
        let before = try await reader.scan(includeBackup: true)
        guard before.ready, before.digest == plan.digest, before.revision == plan.revision,
            before.source?.legacy == plan.source?.legacy
        else {
            throw Problem("The firewall changed since you saved the recovery copy. Review it again.")
        }
        try Task.checkCancellation()
        try await reader.requireRuntime(plan, scope: .originals)
        let point = try await client.checkpoint(minimumRetention: 8)
        let head = try await HistoryRevision.latest(client)
        guard head.rollbackID == point, head != plan.revision else {
            throw Problem("No distinct pre-migration backup was created.")
        }
        let backup = try await head.read(client)
        guard backup.snapshot.hasFilter, backup.snapshot.native.isEmpty,
            backup.snapshot.legacy == plan.source?.legacy,
            backup.snapshot.unrelatedDigest == plan.source?.unrelatedDigest
        else {
            throw Problem("The new savepoint differs from the reviewed configuration. No rules were added.")
        }
        var journal = MigrationJournal(
            baseline: point, baselineHash: MigrationJournal.checksum(backup.data),
            digest: plan.digest, count: plan.count, enabled: plan.active, version: plan.version)
        guard try store.read() == nil else { throw Problem("Another migration started.") }
        journal.phase = .staging
        try store.save(journal)
        try await unchanged(journal, at: point)
        try await writeBatch(plan)
        let state = try await reader.state(plan, journal: journal, inspectEditors: true)
        guard state.kind == .disabled, state.revision != point else {
            throw Problem("mSense could not confirm every staged rule was disabled. No reload was requested.")
        }
        journal.ruleIDs = state.ids
        journal.stage = state.revision
        journal.phase = .staged
        try store.save(journal)
        return journal
    }

    func test(_ plan: MigrationPlan, confirmed: Bool) async throws -> MigrationJournal {
        try enter()
        defer { busy = false }
        guard confirmed else { throw Problem("Confirm the temporary live test first.") }
        var journal = try current(plan, [.staged])
        let staged = try await reader.state(plan, journal: journal, inspectEditors: true)
        guard staged.kind == .disabled, staged.revision == journal.stage, !journal.ruleIDs.isEmpty else {
            throw Problem("The disabled staging point changed. Recheck before testing.")
        }
        _ = try await reader.baseline(journal)
        try await probe()
        journal.phase = .activating
        try store.save(journal)
        try await unchanged(journal, at: staged.revision)
        try await writeBatch(plan, ids: journal.ruleIDs)
        let overlap = try await reader.state(plan, journal: journal, inspectEditors: true)
        guard overlap.kind == .overlap, overlap.revision != journal.stage,
            try await reader.revisions().contains(where: { $0.rollbackID == journal.stage })
        else {
            throw Problem("Could not verify the activation and its disabled recovery point. No reload was requested.")
        }
        journal.trial = overlap.revision
        journal.timerStarted = now()
        journal.phase = .testing
        try store.save(journal)
        try await unchanged(journal, at: overlap.revision)
        trialBegan = instant()
        try await client.checked("firewall/filter/apply/" + journal.stage)
        settleFrom = instant()
        try await probe()
        let checked = try await reader.state(plan, journal: journal)
        guard checked.kind == .overlap, checked.revision == journal.trial else {
            throw Problem("The trial changed after reload. Let the timer restore disabled copies.")
        }
        try await reader.requireRuntime(plan, ids: journal.ruleIDs, scope: .trial)
        testedID = journal.trial
        return journal
    }

    func keep(_ plan: MigrationPlan, consent: MigrationConsent) async throws -> MigrationJournal {
        try enter()
        defer { busy = false }
        var journal = try current(plan, [.testing])
        guard consent.canKeep(plan), let began = trialBegan, testedID == journal.trial, !testedID.isEmpty,
            began.duration(to: instant()) < .seconds(50)
        else { throw Problem("Live checks are incomplete or the confirmation window closed. Let the trial expire.") }
        try await probe()
        try await unchanged(journal, at: journal.trial)
        guard began.duration(to: instant()) < .seconds(51) else {
            throw Problem("Too late to confirm safely. Let the trial expire.")
        }
        try await client.keep(journal.stage)
        journal.phase = .waiting
        try store.save(journal)
        return journal
    }

    /// Never remove originals while a filter-only rollback could still fire.
    /// Following a restart, start the observation window over.
    func settle(_ plan: MigrationPlan) async throws -> MigrationJournal {
        try enter()
        defer { busy = false }
        var journal = try current(plan, [.waiting, .ready])
        if settleFrom == nil { settleFrom = instant() }
        guard let start = settleFrom, start.duration(to: instant()) >= .seconds(70) else {
            throw Problem("Wait for the full rollback window before checking the trial.")
        }
        let state = try await reader.state(plan, journal: journal, inspectEditors: true)
        guard state.kind == .overlap, state.revision == journal.trial else {
            throw Problem("The trial did not persist unchanged. Originals are still required.")
        }
        try await probe()
        try await reader.requireRuntime(plan, ids: journal.ruleIDs, scope: .trial)
        journal.phase = .ready
        testedID = journal.trial
        try store.save(journal)
        return journal
    }
    func remaining() -> Int {
        guard let start = settleFrom else { return 70 }
        return max(0, 70 - Int(start.duration(to: instant()).components.seconds))
    }

    func retire(_ plan: MigrationPlan, consent: MigrationConsent) async throws -> MigrationJournal {
        try enter()
        defer { busy = false }
        var journal = try current(plan, [.ready])
        guard consent.canRetire(plan), !testedID.isEmpty, testedID == journal.trial, remaining() == 0 else {
            throw Problem("Recheck the confirmed trial and explicitly confirm removal of every original rule.")
        }
        let state = try await reader.state(plan, journal: journal, inspectEditors: true)
        guard state.kind == .overlap, state.revision == journal.trial else {
            throw Problem("The tested configuration changed. Originals will stay in place.")
        }
        _ = try await reader.baseline(journal)
        try await probe()
        try await reader.requireRuntime(plan, ids: journal.ruleIDs, scope: .trial)
        journal.phase = .retiring
        try store.save(journal)
        try await unchanged(journal, at: state.revision)
        // 26.1 offers only whole-set retirement. Never send this request again
        // automatically, even when the response is lost. Never flush outbound NAT.
        try await client.checked("firewall/migration/flush")
        let final = try await reader.state(plan, journal: journal, inspectEditors: true)
        guard final.kind == .native, final.revision != journal.trial else {
            throw Problem("Could not verify the switch. No final reload was requested. Check recovery.")
        }
        journal.phase = .reloading
        journal.installed = final.revision
        try store.save(journal)
        return try await finish(plan, journal: journal)
    }

    private func finish(_ plan: MigrationPlan, journal: MigrationJournal) async throws -> MigrationJournal {
        var journal = journal
        try await unchanged(journal, at: journal.installed)
        // The legacy records are outside the filter model. A timer referencing
        // a disabled/empty model here would remove the only active rules.
        try await client.checked("firewall/filter/apply")
        try await probe()
        let verified = try await reader.state(plan, journal: journal, inspectEditors: true)
        guard verified.kind == .native, verified.revision == journal.installed else {
            throw Problem("Final verification failed. Check access and the original recovery point.")
        }
        try await reader.requireRuntime(plan, ids: journal.ruleIDs, scope: .installed)
        journal.phase = .complete
        try store.save(journal)
        return journal
    }

    func finishInterruptedReload(_ plan: MigrationPlan, confirmed: Bool) async throws -> MigrationJournal {
        try enter()
        defer { busy = false }
        let journal = try current(plan, [.reloading])
        guard confirmed, !journal.installed.isEmpty else { throw Problem("Confirm reload before continuing.") }
        let final = try await reader.state(plan, journal: journal, inspectEditors: true)
        guard final.kind == .native, final.revision == journal.installed else {
            throw Problem("The new rules are no longer unchanged.")
        }
        return try await finish(plan, journal: journal)
    }

    /// Read-only on the firewall. Reconcile ambiguous network results with
    /// actual saved state, never infer success from a timeout or closed app.
    func recheck(_ plan: MigrationPlan) async throws -> MigrationJournal? {
        try enter()
        defer { busy = false }
        var j = try current(
            plan,
            [.staging, .staged, .activating, .testing, .waiting, .ready, .retiring, .reloading, .restoring, .complete])
        let state = try await reader.state(plan, journal: j, inspectEditors: true)
        let previous = j
        switch state.kind {
        case .original:
            guard j.phase == .staging || j.phase == .restoring else {
                throw Problem("Unexpected restoration. Verify management access and reload status before continuing.")
            }
            if j.phase == .restoring {
                throw Problem("The original settings are saved. Verify them and confirm a recovery reload.")
            }
            try store.remove(j)
            return nil
        case .disabled:
            guard [.staging, .staged, .activating, .testing, .waiting, .ready].contains(j.phase) else {
                throw Problem("Unexpected disabled copies. Review the recovery point.")
            }
            // When the test expired, a separate revision was created. Do not
            // begin another trial until the old timer can no longer interfere.
            if let date = j.timerStarted, now().timeIntervalSince(date) < 70 {
                throw Problem(
                    "Copies are disabled. Wait until 70 seconds have elapsed since the trial started, then recheck.")
            }
            j.phase = .staged
            j.stage = state.revision
            j.trial = ""
            j.ruleIDs = state.ids
            j.timerStarted = nil
            trialBegan = nil
            settleFrom = nil
            testedID = ""
        case .overlap:
            guard !j.ruleIDs.isEmpty else { throw Problem("Unrecognized active copies. Use recovery.") }
            if [.ready, .waiting].contains(j.phase) && state.revision == j.trial {
                if settleFrom == nil { settleFrom = instant() }
                j.phase = .waiting
            } else {
                // An interrupted activation or retirement has unknown reload
                // status. Recovery is safer than assuming a live test succeeded.
                throw Problem(
                    "Both sets are saved. Do not repeat the request. Wait for any trial to expire, then restore the original if necessary."
                )
            }
        case .native:
            guard [.retiring, .reloading, .complete].contains(j.phase), !j.ruleIDs.isEmpty, !j.trial.isEmpty,
                j.installed.isEmpty || j.installed == state.revision
            else {
                throw Problem("The installed policy changed. An automatic recovery could overwrite newer edits.")
            }
            j.installed = state.revision
            if j.phase != .complete { j.phase = .reloading }
        }
        guard try store.read() == previous else { throw Problem("Another window updated the recovery record.") }
        try store.save(j)
        return j
    }

    /// Explicit, guarded recovery. Before retirement restore only the Filter
    /// model. After retirement the full original history entry is necessary.
    func restore(_ plan: MigrationPlan, phrase: String) async throws {
        try enter()
        defer { busy = false }
        var j = try current(
            plan,
            [.staging, .staged, .activating, .testing, .waiting, .ready, .retiring, .reloading, .complete, .restoring])
        guard phrase == "RESTORE \(j.count)" else { throw Problem("Type the recovery confirmation to continue.") }
        let currentState = try await reader.state(plan, journal: j)
        let baseline = try await reader.baseline(j)
        guard baseline.legacy == plan.source?.legacy, baseline.hasFilter,
            baseline.unrelatedDigest == plan.source?.unrelatedDigest
        else { throw Problem("The original configuration changed. Use independent recovery.") }
        if let date = j.timerStarted, now().timeIntervalSince(date) < 70 {
            throw Problem(
                "Let the trial timer finish before recovery, then recheck. The original rules remain in place during the test."
            )
        }
        if currentState.kind == .native {
            guard [.retiring, .reloading, .complete, .restoring].contains(j.phase),
                !j.installed.isEmpty, j.installed == currentState.revision
            else {
                throw Problem("The installed revision cannot be verified. Recheck before recovery.")
            }
        }
        j.phase = .restoring
        try store.save(j)
        try await unchanged(j, at: currentState.revision)
        switch currentState.kind {
        case .native:
            let result = try await client.post("core/backup/revertBackup/config-" + j.baseline + ".xml")
            guard PolicyClient.status(result) == "reverted" else {
                throw Problem("Recovery was not confirmed. Check the direct console.")
            }
            let restored = try await reader.state(plan, journal: j)
            guard restored.kind == .original else {
                throw Problem("The original settings were not restored. Use the direct console.")
            }
            try await unchanged(j, at: restored.revision)
            try await client.checked("firewall/filter/apply")
        case .overlap, .disabled:
            try await client.revert(j.baseline)
        case .original:
            try await client.checked("firewall/filter/apply")
        }
        try await probe()
        let final = try await reader.state(plan, journal: j)
        guard final.kind == .original else {
            throw Problem("The original rules could not be confirmed. Check the direct console.")
        }
        try await reader.requireRuntime(plan, scope: .originals)
        try store.remove(j)
    }
}
