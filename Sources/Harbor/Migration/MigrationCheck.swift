import Foundation

/// GET-only, aggregate diagnostics. No credentials, labels, addresses, file
/// contents or appliance error strings are printed. History access is opt-in.
enum MigrationCheck {
    static func run() async {
        var step = "saved connection"
        do {
            guard !CommandLine.arguments.contains("--demo"), let profile = try Profile.read() else {
                print("No saved connection.")
                return
            }
            let api = API(profile)
            defer { api.session.invalidateAndCancel() }
            let reader = MigrationReader(client: PolicyClient(api: api))
            let includeHistory = CommandLine.arguments.contains("--verify-history")
            step = "inventory and schema"
            let plan = try await reader.scan(includeBackup: includeHistory)
            print("OPNsense", plan.version, "history verification", plan.verified, "blocked", plan.blocked)
            print(
                "Rules", plan.count, "enabled", plan.active, "disabled", plan.count - plan.active,
                "saved defaults", plan.items.filter(\.wasClassifiedAutomatic).count)
            print(
                "Scheduled", plan.scheduled, "floating", plan.items.filter { $0.priority == 200000 }.count,
                "NAT marker ordinals", plan.marked, "generated", plan.automatic.count)
            if let source = plan.source, let rev = plan.revision {
                print(
                    "Original records", source.legacy.count, "native records", source.native.count,
                    "history retention", source.retention, "distinct revision filename", rev.time != rev.rollbackID)
                print(
                    "Matched NAT references",
                    source.legacy.filter { !LegacyMapping.natMatches($0, snapshot: source).isEmpty }.count)
            }
            for issue in plan.issues { print("Review", issue) }
            for item in plan.items where !item.issues.isEmpty {
                print("Rule", item.id + 1, "checks", item.issues.joined(separator: " "))
            }
            guard !plan.items.isEmpty else { return }
            step = "runtime counters"
            let report = try await reader.runtime(plan, scope: .originals)
            print(
                "Running rules", report.loaded, "inactive scheduled", report.inactiveScheduled, "runtime verified",
                report.acceptable)
            if !report.acceptable { print(report.guidance) }
            print("Review complete. No changes requested.")
        } catch {
            print("Read-only check stopped during", step)
        }
    }
}
