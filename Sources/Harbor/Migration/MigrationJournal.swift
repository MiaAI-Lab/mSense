import CryptoKit
import Foundation

/// Persist only opaque checksums, recovery revision IDs and operation phase.
/// Every request after a relaunch needs to re-establish the evidence on the appliance.
struct MigrationJournal: Codable, Equatable, Sendable {
    enum Phase: String, Codable {
        case preparing, staging, staged, activating, testing, waiting, ready, retiring, reloading, complete, restoring
    }
    let baseline: String
    let baselineHash: String
    let digest: String
    let count: Int
    let enabled: Int
    let version: String
    var phase: Phase = .preparing
    var stage = ""
    var trial = ""
    var installed = ""
    var ruleIDs: [String] = []
    var timerStarted: Date?
    var originalDate: Date { Date(timeIntervalSince1970: Double(baseline) ?? 0) }
    var valid: Bool {
        PolicyClient.validRevision(baseline) && (1...500).contains(count) && (0...count).contains(enabled)
            && !digest.isEmpty && !baselineHash.isEmpty
            && [stage, trial, installed].allSatisfy { $0.isEmpty || PolicyClient.validRevision($0) }
            && (ruleIDs.isEmpty
                || (ruleIDs.count == count && Set(ruleIDs.compactMap { UUID(uuidString: $0) }).count == count))
    }
    static func checksum(_ data: Data) -> String { Data(SHA256.hash(data: data)).base64EncodedString() }
}

struct JournalStore: Sendable {
    let url: URL
    init(
        directory: URL = URL.applicationSupportDirectory.appending(path: "Harbor", directoryHint: .isDirectory),
        profile: Profile
    ) {
        let endpoint = (try? profile.origin().absoluteString) ?? profile.address
        let identity = endpoint.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let name = SHA256.hash(data: Data(identity.utf8)).map { String(format: "%02x", $0) }.joined()
        self.url = directory.appending(path: "migration-" + name + ".json")
    }
    func read() throws -> MigrationJournal? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        guard let data = try? Data(contentsOf: url), data.count < 100_000,
            let journal = try? JSONDecoder().decode(MigrationJournal.self, from: data), journal.valid
        else {
            throw Problem(
                "Could not verify the local recovery record. Check the firewall’s configuration history before making changes."
            )
        }
        return journal
    }
    func save(_ journal: MigrationJournal) throws {
        guard journal.valid else { throw Problem("Invalid recovery record. Stopping before the next operation.") }
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])
        try JSONEncoder().encode(journal).write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        guard try read() == journal else {
            throw Problem("The recovery record could not be saved on " + thisDevice + ".")
        }
    }
    func remove(_ existing: MigrationJournal) throws {
        guard try read() == existing else { throw Problem("The local recovery record changed. Reopen migration.") }
        try FileManager.default.removeItem(at: url)
    }
}

struct CopyReceipt: Sendable {
    let digest: String
    let revision: HistoryRevision
    let archive: URL
    let checksum: String
    func verify(for plan: MigrationPlan) throws {
        guard plan.ready, revision == plan.revision, digest == plan.digest, !digest.isEmpty,
            let bytes = try? Data(contentsOf: archive), bytes.starts(with: RecoveryCopy.magic),
            MigrationJournal.checksum(bytes) == checksum
        else {
            throw Problem("The review or the encrypted recovery copy changed. Verify the copy again.")
        }
    }
}

struct MigrationConsent {
    var console = false
    var exclusive = false
    var reviewed = false
    var relatedTraffic = false
    var passed = false
    var blocked = false
    var management = false
    var phrase = ""
    func canStage(_ plan: MigrationPlan) -> Bool {
        plan.ready && console && exclusive && reviewed && (plan.marked.isEmpty || relatedTraffic)
    }
    func canKeep(_ plan: MigrationPlan) -> Bool {
        management && passed && blocked && (plan.marked.isEmpty || relatedTraffic)
    }
    func canRetire(_ plan: MigrationPlan) -> Bool {
        canStage(plan) && phrase == "MIGRATE \(plan.count)"
    }
}
