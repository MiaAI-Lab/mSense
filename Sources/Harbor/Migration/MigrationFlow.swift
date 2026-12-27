import SwiftUI

@MainActor final class MigrationFlow: ObservableObject {
    enum Page { case review, backup, staged, trial, waiting, retire, installed, done, resume, restore, unlock }
    @Published var page: Page = .review
    @Published var plan: MigrationPlan?
    @Published var journal: MigrationJournal?
    @Published var copy: CopyReceipt?
    @Published var consent = MigrationConsent()
    @Published var selected = 0
    @Published var taskLabel = ""
    @Published var error = ""
    @Published var result = ""
    @Published var confirmStart = false
    @Published var seconds = 0
    @Published var demo = false
    @Published var testEnded = false
    var busy: Bool { !taskLabel.isEmpty }
    private var engine: MigrationEngine?
    private var previous: Page = .review
    private var lastTest: Date?
    var hasSession: Bool { journal != nil || (demo && [.staged, .trial, .waiting, .retire, .done].contains(page)) }
    var step: Int {
        switch page {
        case .review, .resume, .restore, .unlock: 0
        case .backup: 1
        case .staged, .trial, .waiting: 2
        case .retire, .installed, .done: 3
        }
    }

    func start(_ model: Monitor) async {
        guard plan == nil, engine == nil else { return }
        demo = !model.live
        if demo {
            plan = Rehearsal.plan
            selectAttention()
            return
        }
        engine = MigrationEngine(profile: model.profile)
        do {
            journal = try JournalStore(profile: model.profile).read()
            if journal != nil {
                page = .resume
                return
            }
        } catch {
            self.error = error.localizedDescription
            page = .resume
            return
        }
        await scan(model, full: false)
    }

    private func perform(_ label: String, _ model: Monitor, write: Bool = false, _ block: () async throws -> Void) async
    {
        guard !busy, demo != model.live, !model.writing else { return }
        if write && model.busy {
            error = "A refresh is in progress. Try again in a moment."
            return
        }
        taskLabel = label
        error = ""
        result = ""
        if write { model.writing = true }
        defer {
            if write { model.writing = false }
            model.syncMigrationStatus()
            taskLabel = ""
        }
        do { try await block() } catch {
            self.error = error.localizedDescription
            if !demo, let saved = try? JournalStore(profile: model.profile).read() {
                journal = saved
                if write && ![.unlock, .restore].contains(page) { page = .resume }
            }
            if write { model.report("Migration paused", "Check saved state in Firewall Rules → Migration.", ok: false) }
        }
    }
    func selectAttention() {
        guard let plan else { return }
        selected =
            plan.items.first(where: { !$0.issues.isEmpty })?.id ?? plan.items.first(where: { $0.natMarker })?.id ?? 0
    }
    func scan(_ model: Monitor, full: Bool) async {
        guard let engine, journal == nil else { return }
        await perform(full ? "Comparing with the configuration backup…" : "Reading saved rules…", model) {
            copy = nil
            consent = MigrationConsent()
            let current = try await engine.reader.scan(includeBackup: full)
            plan = current
            selectAttention()
            page = .review
        }
    }
    func protect(_ model: Monitor, to url: URL, password: String) async {
        guard let engine, let plan, plan.ready else { return }
        await perform("Encrypting and checking your recovery file…", model) {
            copy = try await engine.reader.protect(plan, to: url, password: password)
        }
    }
    func stage(_ model: Monitor) async {
        guard let plan, consent.canStage(plan) else { return }
        if demo {
            page = .staged
            confirmStart = false
            return
        }
        guard let engine, let copy else { return }
        await perform("Staging disabled rules and checking each editor…", model, write: true) {
            journal = try await engine.stage(plan, copy: copy, consent: consent)
            model.report("Staged \(plan.count) disabled rules", "Originals retained. No firewall reload requested.")
            page = .staged
            confirmStart = false
        }
    }
    func test(_ model: Monitor) async {
        guard let plan, confirmStart else { return }
        await perform("Applying a timed trial and checking a new connection…", model, write: true) {
            if !demo {
                guard let engine else { throw Problem("Connection unavailable.") }
                journal = try await engine.test(plan, confirmed: true)
                model.report("Temporary migration test", "Keep only after testing new connections and policies.")
            }
            lastTest = journal?.timerStarted ?? Date()
            consent = MigrationConsent()
            testEnded = false
            page = .trial
            await updateClock(model)
        }
    }
    func keep(_ model: Monitor) async {
        guard let plan, consent.canKeep(plan), seconds > 10 else { return }
        if demo {
            consent = MigrationConsent()
            page = .retire
            return
        }
        guard let engine else { return }
        await perform("Confirming the trial…", model, write: true) {
            journal = try await engine.keep(plan, consent: consent)
            seconds = await engine.remaining()
            consent = MigrationConsent()
            page = .waiting
        }
    }
    func updateClock(_ model: Monitor) async {
        if page == .trial, let lastTest {
            let elapsed = max(0, Date().timeIntervalSince(lastTest))
            seconds = max(0, 60 - Int(elapsed))
            if elapsed >= 70 && !busy {
                if demo {
                    page = .staged
                    confirmStart = false
                    return
                }
                await resume(model)
            }
        } else if page == .waiting, let engine {
            seconds = await engine.remaining()
            if seconds == 0 && !busy && error.isEmpty, let plan {
                await perform("Verifying the trial after the rollback window…", model) {
                    journal = try await engine.settle(plan)
                    consent = MigrationConsent()
                    page = .retire
                }
                if !error.isEmpty { page = .resume }
            }
        }
    }
    func retire(_ model: Monitor) async {
        guard let plan, consent.canRetire(plan) else { return }
        if demo {
            model.rows[.rules] = Rehearsal.installed
            model.legacyInventory = nil
            page = .done
            return
        }
        guard let engine else { return }
        await perform("Switching to verified native rules…", model, write: true) {
            journal = try await engine.retire(plan, consent: consent)
            page = .done
            model.report(
                "Migrated \(plan.count) firewall rules",
                "\(plan.active) enabled. Saved fields and a new management connection verified.")
        }
    }
    func resume(_ model: Monitor) async {
        guard let engine, !demo else { return }
        page = .resume
        await perform("Reconciling the recovery record with OPNsense…", model) {
            guard let stored = try JournalStore(profile: model.profile).read() else {
                journal = nil
                page = .review
                plan = try await engine.reader.scan(includeBackup: false)
                selectAttention()
                return
            }
            journal = stored
            let restored = try await engine.reader.resume(stored)
            plan = restored
            selectAttention()
            let current = try await engine.recheck(restored)
            journal = current
            confirmStart = false
            consent = MigrationConsent()
            switch current?.phase {
            case .staged: page = .staged
            case .waiting:
                seconds = await engine.remaining()
                page = .waiting
            case .reloading: page = .installed
            case .complete: page = .done
            case nil:
                page = .review
                copy = nil
                plan = try await engine.reader.scan(includeBackup: true)
                result = "The originals are intact and there are no staged copies."
            default: page = .resume
            }
        }
    }
    func reload(_ model: Monitor) async {
        guard let engine, let plan, confirmStart else { return }
        await perform("Reloading and verifying installed rules…", model, write: true) {
            journal = try await engine.finishInterruptedReload(plan, confirmed: confirmStart)
            page = .done
        }
    }
    func openUtility(_ utility: Page) {
        previous = page
        confirmStart = false
        error = ""
        result = ""
        consent.phrase = ""
        page = utility
    }
    func back() {
        page = previous
        error = ""
        result = ""
    }
    func restore(_ model: Monitor) async {
        guard let plan, let engine, let journal, consent.phrase == "RESTORE \(journal.count)" else { return }
        await perform("Restoring the pre-migration revision…", model, write: true) {
            try await engine.restore(plan, phrase: consent.phrase)
            self.journal = nil
            copy = nil
            self.plan = try await engine.reader.scan(includeBackup: false)
            page = .review
            consent = MigrationConsent()
            result = "Original rules restored and management connection verified."
            model.report("Restored original policy", "Verified the original filter settings.")
        }
    }
}
