import XCTest

@testable import Harbor

final class MigrationEngineTests: XCTestCase {
    final class Time: @unchecked Sendable {
        let lock = NSLock()
        private var offset = 0
        private let start = ContinuousClock.now
        func advance(_ seconds: Int) { lock.withLock { offset += seconds } }
        func date() -> Date { lock.withLock { Date(timeIntervalSince1970: 1_700_000_000 + Double(offset)) } }
        func read() -> ContinuousClock.Instant { lock.withLock { start.advanced(by: .seconds(offset)) } }
    }
    let device = MigrationDevice()
    let time = Time()
    var directory: URL!
    var store: JournalStore!
    var engine: MigrationEngine!
    var consent: MigrationConsent {
        MigrationConsent(
            console: true, exclusive: true, reviewed: true, relatedTraffic: true, passed: true, blocked: true,
            management: true, phrase: "MIGRATE 17")
    }
    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appending(path: "harbor-test-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        store = JournalStore(directory: directory, profile: Profile(address: "https://example.invalid"))
        engine = newEngine()
    }
    func newEngine() -> MigrationEngine {
        MigrationEngine(
            client: device.client(), store: store, now: { [time] in time.date() }, instant: { [time] in time.read() },
            probe: { [device] in try await device.probe() })
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: directory) }

    func prepare() async throws -> (MigrationPlan, CopyReceipt) {
        await device.initialize()
        let reader = MigrationReader(client: device.client())
        let plan = try await reader.scan(includeBackup: true)
        XCTAssertTrue(plan.ready, "\(plan.issues) \(plan.items.flatMap(\.issues))")
        let url = directory.appending(path: "test.harborbackup")
        let saved = try await reader.protect(plan, to: url, password: "A test fixture only!")
        let xml = try RecoveryCopy.recover(from: url, password: "A test fixture only!")
        XCTAssertEqual(try RuleSnapshot.parse(xml).legacy.count, 17)
        return (plan, saved)
    }
    func stage() async throws -> MigrationPlan {
        let (plan, receipt) = try await prepare()
        let state = try await engine.stage(plan, copy: receipt, consent: consent)
        XCTAssertEqual(state.phase, .staged)
        return plan
    }
    func tested() async throws -> MigrationPlan {
        let plan = try await stage()
        let test = try await engine.test(plan, confirmed: true)
        XCTAssertEqual(test.phase, .testing)
        let kept = try await engine.keep(plan, consent: consent)
        XCTAssertEqual(kept.phase, .waiting)
        time.advance(71)
        let settled = try await engine.settle(plan)
        XCTAssertEqual(settled.phase, .ready)
        return plan
    }
    func rejects<T>(_ op: () async throws -> T, file: StaticString = #filePath, line: UInt = #line) async {
        do {
            _ = try await op()
            XCTFail("Request should have been blocked", file: file, line: line)
        } catch {}
    }

    func testAll17AndExplicitFullRecovery() async throws {
        let plan = try await tested()
        let final = try await engine.retire(plan, consent: consent)
        XCTAssertEqual(final.phase, .complete)
        let saved = await device.records
        let legacy = await device.originals
        XCTAssertEqual(saved.count, 17)
        XCTAssertEqual(saved.filter(\.isEnabled).count, 12)
        XCTAssertTrue(legacy.isEmpty)
        XCTAssertEqual(saved.map { $0["description"] }, Rehearsal.legacy.map { $0["descr"] })
        XCTAssertEqual(saved.map { $0["sequence"] }, plan.export.map { $0["sequence"] })
        let posts = await device.commands.filter { $0.hasPrefix("POST") }
        XCTAssertEqual(
            posts,
            [
                "POST firewall/filter/savepoint", "POST firewall/filter/set", "POST firewall/filter/set",
                "POST firewall/filter/apply/" + final.stage, "POST firewall/filter/cancelRollback/" + final.stage,
                "POST firewall/migration/flush", "POST firewall/filter/apply",
            ])
        XCTAssertNil(String(data: try Data(contentsOf: store.url), encoding: .utf8)?.range(of: "Studio HTTPS"))
        await rejects { try await self.engine.restore(plan, phrase: "wrong") }
        let reconstructed = try await MigrationReader(client: device.client()).resume(final)
        XCTAssertEqual(reconstructed.digest, plan.digest)
        try await engine.restore(reconstructed, phrase: "RESTORE 17")
        let original = await device.originals
        let native = await device.records
        XCTAssertEqual(original, Rehearsal.legacy)
        XCTAssertTrue(native.isEmpty)
        XCTAssertNil(try store.read())
    }

    func testReadOnlyReviewAndMismatchBlocks() async throws {
        for fault in [
            MigrationDevice.Fault.none, .changedExport, .oldNative, .missingSchedule, .missingLockout, .connectedNAT,
            .movedPriority, .shortList, .missingHistory,
        ] {
            let dev = MigrationDevice()
            await dev.setFault(fault)
            await dev.initialize()
            let reader = MigrationReader(client: dev.client())
            if fault == .shortList || fault == .missingHistory {
                await rejects { try await reader.scan(includeBackup: true) }
            } else {
                let light = try await reader.scan(includeBackup: false)
                XCTAssertFalse(light.ready)
                let liteCalls = await dev.commands
                XCTAssertFalse(liteCalls.contains { $0.contains("/backup/") })
                let result = try await reader.scan(includeBackup: true)
                XCTAssertEqual(result.ready, fault == .none, "\(fault) \(result.issues)")
            }
            let logs = await dev.commands
            XCTAssertTrue(logs.allSatisfy { $0.hasPrefix("GET ") })
        }
    }
    func testStagingAndDiscardWithoutRemovingOriginals() async throws {
        let plan = try await stage()
        let disabled = await device.records
        XCTAssertEqual(disabled.count, 17)
        XCTAssertTrue(disabled.allSatisfy { !$0.isEnabled })
        let commands = await device.commands
        XCTAssertFalse(commands.contains { $0.contains("/apply") || $0.contains("/flush") })
        try await engine.restore(plan, phrase: "RESTORE 17")
        let commandsAfter = await device.commands
        XCTAssertTrue(commandsAfter.contains { $0.hasPrefix("POST firewall/filter/revert/") })
        XCTAssertFalse(commandsAfter.contains { $0.contains("revertBackup") })
    }
}

extension MigrationEngineTests {
    func testConsentAndRecoveryCopyRequired() async throws {
        let (plan, copy) = try await prepare()
        var denied = consent
        denied.console = false
        await rejects { try await self.engine.stage(plan, copy: copy, consent: denied) }
        denied = consent
        denied.relatedTraffic = false
        await rejects { try await self.engine.stage(plan, copy: copy, consent: denied) }
        try Data("not a backup".utf8).write(to: copy.archive)
        await rejects { try await self.engine.stage(plan, copy: copy, consent: self.consent) }
        let commands = await device.commands
        XCTAssertFalse(commands.contains { $0.hasPrefix("POST") })
    }

    func testPartialBatchOrEditorDifferencesStopBeforeApply() async throws {
        for fault in [MigrationDevice.Fault.partialStage, .changedNative, .mismatchEditor, .validation] {
            let dev = MigrationDevice()
            let testStore = JournalStore(directory: directory, profile: Profile(address: "https://\(fault).invalid"))
            let runner = MigrationEngine(
                client: dev.client(), store: testStore, now: { [time] in time.date() },
                instant: { [time] in time.read() }, probe: {})
            await dev.initialize()
            let reader = MigrationReader(client: dev.client())
            let plan = try await reader.scan(includeBackup: true)
            let copy = try await reader.protect(
                plan, to: directory.appending(path: "copy"), password: "A test fixture only!")
            await dev.setFault(fault)
            await rejects { try await runner.stage(plan, copy: copy, consent: self.consent) }
            await rejects { try await runner.test(plan, confirmed: true) }
            let commands = await dev.commands
            XCTAssertFalse(commands.contains { $0.contains("/apply") || $0.contains("/flush") })
            XCTAssertEqual(commands.filter { $0.hasPrefix("POST firewall/filter/set") }.count, 1)
        }
    }

    func testLostStageResponseDoesNotDuplicate() async throws {
        let (plan, copy) = try await prepare()
        await device.setFault(.lostStage)
        await rejects { try await self.engine.stage(plan, copy: copy, consent: self.consent) }
        await rejects { try await self.engine.stage(plan, copy: copy, consent: self.consent) }
        let result = try await newEngine().recheck(plan)
        XCTAssertEqual(result?.phase, .staged)
        let posts = await device.commands.filter { $0.contains("POST firewall/filter/set") }
        XCTAssertEqual(posts.count, 1)
    }
    func testTimerExpiryLeavesOriginalsIntact() async throws {
        let plan = try await stage()
        _ = try await engine.test(plan, confirmed: true)
        time.advance(52)
        await rejects { try await self.engine.keep(plan, consent: self.consent) }
        await device.expire()
        time.advance(20)
        let result = try await engine.recheck(plan)
        XCTAssertEqual(result?.phase, .staged)
        let current = await device.originals
        let inactive = await device.records
        XCTAssertEqual(current, Rehearsal.legacy)
        XCTAssertTrue(inactive.allSatisfy { !$0.isEnabled })
        await rejects { try await self.engine.retire(plan, consent: self.consent) }
    }
    func testNoShortcutToRemoval() async throws {
        let plan = try await stage()
        await rejects { try await self.engine.test(plan, confirmed: false) }
        await rejects { try await self.engine.retire(plan, consent: self.consent) }
        _ = try await engine.test(plan, confirmed: true)
        await rejects { try await self.engine.keep(plan, consent: MigrationConsent()) }
        _ = try await engine.keep(plan, consent: consent)
        time.advance(62)
        await rejects { try await self.engine.settle(plan) }
        await rejects { try await self.engine.retire(plan, consent: self.consent) }
        time.advance(10)
        _ = try await engine.settle(plan)
        var bad = consent
        bad.phrase = "MIGRATE 16"
        await rejects { try await self.engine.retire(plan, consent: bad) }
        await rejects { try await self.newEngine().retire(plan, consent: self.consent) }
        let calls = await device.commands
        XCTAssertFalse(calls.contains { $0.contains("/flush") })
    }
    func testRestoreAndRemovalBlockedOnUnrelatedEdit() async throws {
        let plan = try await tested()
        await device.anotherChange()
        await rejects { try await self.engine.retire(plan, consent: self.consent) }
        await rejects { try await self.engine.restore(plan, phrase: "RESTORE 17") }
        let calls = await device.commands
        XCTAssertFalse(calls.contains { $0.contains("/flush") || $0.contains("/revert") })
    }
    func testLostRetirementIsReconciledWithoutReplay() async throws {
        let plan = try await tested()
        await device.setFault(.lostSwitch)
        await rejects { try await self.engine.retire(plan, consent: self.consent) }
        await rejects { try await self.engine.retire(plan, consent: self.consent) }
        let runner = newEngine()
        let j = try XCTUnwrap(store.read())
        let reopened = try await MigrationReader(client: device.client()).resume(j)
        let status = try await runner.recheck(reopened)
        XCTAssertEqual(status?.phase, .reloading)
        await rejects { try await runner.finishInterruptedReload(reopened, confirmed: false) }
        let finished = try await runner.finishInterruptedReload(reopened, confirmed: true)
        XCTAssertEqual(finished.phase, .complete)
        let requests = await device.commands
        XCTAssertEqual(requests.filter { $0.hasSuffix("/flush") }.count, 1)
        XCTAssertEqual(requests.filter { $0.hasSuffix("/apply") }.count, 1)
    }
    func testNewConnectionFailurePreventsActivation() async throws {
        let plan = try await stage()
        await device.setFault(.failProbe)
        await rejects { try await self.engine.test(plan, confirmed: true) }
        let requests = await device.commands
        XCTAssertFalse(requests.contains { $0.contains("/apply") || $0.contains("/flush") })
    }
}

extension MigrationEngineTests {
    func testUnequalRunningEntriesCannotBeKept() async throws {
        let plan = try await stage()
        await device.setFault(.runtimeMismatch)
        await rejects { try await self.engine.test(plan, confirmed: true) }
        await rejects { try await self.engine.keep(plan, consent: self.consent) }
        let commands = await device.commands
        XCTAssertFalse(commands.contains { $0.contains("cancelRollback") || $0.hasSuffix("/flush") })
        await device.expire()
        let originals = await device.originals
        XCTAssertEqual(originals.count, 17)
    }
    func testReloadFailureCanBeRecheckedWithoutRepeatingRemoval() async throws {
        let plan = try await tested()
        await device.setFault(.failedReload)
        await rejects { try await self.engine.retire(plan, consent: self.consent) }
        let value = try XCTUnwrap(store.read())
        XCTAssertEqual(value.phase, .reloading)
        await device.setFault(.none)
        let saved = try await newEngine().finishInterruptedReload(plan, confirmed: true)
        XCTAssertEqual(saved.phase, .complete)
        let commands = await device.commands
        XCTAssertEqual(commands.filter { $0.hasSuffix("/flush") }.count, 1)
    }
    func testNoSavepointAfterConcurrentChangeOrLostHistory() async throws {
        let (plan, copy) = try await prepare()
        await device.setFault(.missingHistory)
        await rejects { try await self.engine.stage(plan, copy: copy, consent: self.consent) }
        await device.anotherChange()
        await rejects { try await self.engine.stage(plan, copy: copy, consent: self.consent) }
        let calls = await device.commands
        XCTAssertFalse(calls.contains { $0.hasPrefix("POST") })
    }
}
