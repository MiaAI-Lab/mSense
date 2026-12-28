import Foundation

/// What the firewall knows about its own software.
struct FirmwareInfo: Equatable, Sendable {
    enum State: Equatable, Sendable { case unknown, current, update, upgrade, problem }
    struct Package: Equatable, Sendable, Identifiable {
        let name, old, new, reason: String
        var id: String { name }
    }
    var state = State.unknown
    var version = ""
    /// The version this update leads to.
    var target = ""
    var message = ""
    var reboot = false
    var size = ""
    var checked = ""
    var packages: [Package] = []
    var available: Bool { state == .update || state == .upgrade }

    init() {}
    /// The answer of `core/firmware/status`.
    init(_ raw: Object) {
        let product = raw["product"] as? Object ?? [:]
        func text(_ object: Object, _ key: String) -> String { (JSONFields.text(object[key]) ?? "").clean }
        version = text(product, "product_version")
        message = text(raw, "status_msg")
        checked = text(raw, "last_check")
        if checked.isEmpty { checked = text(product["product_check"] as? Object ?? [:], "last_check") }
        reboot = text(raw, "status_reboot") == "1"
        let checkedBefore = product["product_check"] is Object
        switch text(raw, "status") {
        case "update": state = .update
        case "upgrade": state = .upgrade
        case "error": state = .problem
        case "none": state = checkedBefore ? .current : .unknown
        default: state = .unknown
        }
        // PHP sends an empty list instead of an empty dictionary.
        let listed = raw[state == .upgrade ? "all_sets" : "all_packages"] as? Object ?? [:]
        packages = listed.values.compactMap { $0 as? Object }.map {
            Package(name: text($0, "name"), old: text($0, "old"), new: text($0, "new"), reason: text($0, "reason"))
        }.filter { !$0.name.isEmpty }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        if state == .upgrade {
            target = text(raw, "upgrade_major_version")
        } else if state == .update {
            target =
                packages.first { ["opnsense", "opnsense-business", "opnsense-devel"].contains($0.name) }?.new ?? ""
        }
        // "…total download size is 120.4MiB."
        if let range = message.range(of: #"\d+(\.\d+)?\s?([KMGT]iB|B)\b"#, options: .regularExpression) {
            size = String(message[range]).replacingOccurrences(of: "iB", with: "B")
            if let unit = size.firstIndex(where: \.isLetter), unit > size.startIndex,
                size[size.index(before: unit)] != " "
            {
                size.insert(" ", at: unit)
            }
        }
    }
    var headline: String {
        switch state {
        case .update: target.isEmpty ? "Updates are available" : "OPNsense \(target) is available"
        case .upgrade: target.isEmpty ? "A major upgrade is available" : "OPNsense \(target) is available"
        case .current: "Your firewall is up to date"
        case .problem: "Couldn’t check for updates"
        case .unknown: "No update check yet"
        }
    }
    var facts: String {
        var parts = version.isEmpty ? [] : ["You have \(version)"]
        if available {
            if state == .upgrade { parts.append("Major upgrade") }
            if !size.isEmpty { parts.append(size) }
            parts.append(reboot || state == .upgrade ? "Restarts the firewall" : "No restart needed")
        }
        return parts.joined(separator: " · ")
    }
    static let demo: FirmwareInfo = {
        var info = FirmwareInfo()
        info.state = .update
        info.version = "26.1 · Demo"
        info.target = "26.1.1"
        info.message = "There are 3 updates available, total download size is 84.2MiB. This update requires a reboot."
        info.reboot = true
        info.size = "84.2 MB"
        info.packages = [
            Package(name: "opnsense", old: "26.1", new: "26.1.1", reason: "upgrade"),
            Package(name: "openssl", old: "3.0.18", new: "3.0.19", reason: "upgrade"),
            Package(name: "unbound", old: "1.24.1", new: "1.24.2", reason: "upgrade"),
        ]
        return info
    }()
    static let demoNotes = """
        This is sample text. On a connected firewall you’ll see the release notes from OPNsense here.

        • Fixes for the firewall rule pages
        • Security updates for OpenSSL and Unbound
        """

    /// Release notes as plain text. They arrive as a small piece of HTML.
    static func plain(_ html: String) -> String {
        var text = html.replacingOccurrences(
            of: #"(?is)<(script|style|head)\b.*?</\1>"#, with: "", options: .regularExpression)
        text = text.replacingOccurrences(of: #"\s*\n\s*"#, with: " ", options: .regularExpression)
        for (pattern, new) in [
            (#"(?i)<li[^>]*>\s*(<p[^>]*>)?"#, "\n• "), (#"(?i)<br\s*/?>"#, "\n"),
            (#"(?i)</(p|h\d|ul|ol|pre|div)>"#, "\n\n"),
            (#"(?s)<[^>]+>"#, ""),
        ] { text = text.replacingOccurrences(of: pattern, with: new, options: .regularExpression) }
        for (entity, sign) in [
            ("&nbsp;", " "), ("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#39;", "’"), ("&#039;", "’"),
            ("&amp;", "&"),
        ] { text = text.replacingOccurrences(of: entity, with: sign) }
        text = text.replacingOccurrences(of: #"[ \t]*\n[ \t]*"#, with: "\n", options: .regularExpression)
        text = text.replacingOccurrences(of: #"\n+• "#, with: "\n• ", options: .regularExpression)
        return text.replacingOccurrences(of: #"\n{3,}"#, with: "\n\n", options: .regularExpression).clean
    }
}

/// Follows one update from the request to the firewall being back.
struct FirmwareRun: Equatable {
    enum Phase: Equatable {
        case installing, restarting, finished
        case failed(String)
    }
    enum Progress: Equatable { case idle, running, done, reboot }
    var phase = Phase.installing
    var log = ""
    var from = ""
    var major = false
    var active: Bool { phase == .installing || phase == .restarting }

    /// Reads an answer of `core/firmware/upgradestatus`. `before` is the log from ahead of the request:
    /// for a moment the firewall still shows how the last action ended.
    static func progress(_ answer: Object, before: String, waited: TimeInterval) -> Progress {
        let log = JSONFields.text(answer["log"]) ?? ""
        if log.clean == before.clean && waited < 20 { return .idle }
        switch JSONFields.text(answer["status"]) {
        case "done": return .done
        case "reboot": return .reboot
        case "running": return .running
        default: return .idle
        }
    }
    /// The scripts report "done" for failures too, and explain them in the log.
    static func failure(_ log: String) -> String? {
        let text = log.lowercased()
        if text.contains("partial update failure") {
            return
                "Only part of the update was installed. Start the update again. If it keeps failing, open the console."
        }
        if text.contains("aborted due to an error") {
            return "The upgrade stopped because of an error. Nothing else was changed."
        }
        if text.contains("another pkg instance") || text.contains("already running") {
            return "Another software task is running on the firewall. Wait for it to finish and try again."
        }
        return nil
    }
}

extension Monitor {
    /// Reads what the last check found. Doesn't contact the update server.
    func readUpdate() async {
        guard live else { return }
        let owner = profile
        let api = reader()
        let raw: Object?
        do {
            raw = try API.object(await api.request("core/firmware/status"))
            guard live, owner == profile else { return }
            permissions.firmware = AccessResult(nil, path: "core/firmware/status")
        } catch {
            guard live, owner == profile, !Task.isCancelled else { return }
            if error is AccessDenied || permissions.firmware?.blocked != true {
                permissions.firmware = AccessResult(error, path: "core/firmware/status")
            }
            raw = nil
        }
        var info = raw.map(FirmwareInfo.init)
        if info == nil || info!.version.isEmpty, let version = try? await api.firmware() {
            info = info ?? FirmwareInfo()
            info!.version = version
        }
        guard live, owner == profile, let info else { return }
        if update != info { update = info }
        if !info.version.isEmpty && firmware != info.version { firmware = info.version }
        if let parsed = OPNsenseVersion(parsing: info.version) {
            APICompatibilityCache.shared.setVersion(parsed, for: owner.address)
        }
        if run == nil { await rejoin() }
    }
    /// Asks the firewall to look for updates, then reads the result.
    func checkForUpdate() async {
        guard !updatesBlocked else { return }
        guard !checking, !updating else { return }
        checking = true
        updateIssue = ""
        defer { checking = false }
        guard live else {
            try? await Task.sleep(for: .seconds(1))
            return
        }
        do {
            let api = reader()
            let client = PolicyClient(api: api)
            let before =
                (try? await client.get("core/firmware/upgradestatus")).flatMap { JSONFields.text($0["log"]) } ?? ""
            _ = try await client.post("core/firmware/check")
            UserDefaults.standard.set(Date(), forKey: Self.lastCheck)
            let started = Date()
            while Date().timeIntervalSince(started) < 120 {
                try await Task.sleep(for: .seconds(2))
                guard let answer = try? await client.get("core/firmware/upgradestatus") else { continue }
                let progress = FirmwareRun.progress(answer, before: before, waited: Date().timeIntervalSince(started))
                if progress == .done || progress == .reboot { break }
            }
            await readUpdate()
        } catch {
            if (error as? Problem)?.readOnly == true { enforceReadOnly() }
            updateIssue = error.localizedDescription
        }
    }
    static let lastCheck = "firmwareChecked"
    static let daily = "firmwareDaily"
    /// Without this the firewall only learns about updates when someone opens its own update page.
    func checkDaily() async {
        guard live, !checking, UserDefaults.standard.object(forKey: Self.daily) as? Bool ?? true else { return }
        let last = UserDefaults.standard.object(forKey: Self.lastCheck) as? Date ?? .distantPast
        guard Date().timeIntervalSince(last) > 86_400 else { return }
        // Counts as today's check even if it fails, so a missing permission isn't tried every few seconds.
        UserDefaults.standard.set(Date(), forKey: Self.lastCheck)
        Task { await checkForUpdate() }
    }
    func releaseNotes(_ version: String) async -> String? {
        guard live else { return FirmwareInfo.demoNotes }
        guard version.range(of: "^[0-9A-Za-z._-]{1,24}$", options: .regularExpression) != nil,
            let answer = try? await PolicyClient(api: reader()).post("core/firmware/changelog/" + version),
            let html = answer["html"] as? String
        else { return nil }
        let text = FirmwareInfo.plain(html)
        return text.isEmpty ? nil : text
    }
    /// Starts the update that was shown and confirmed.
    func install(_ info: FirmwareInfo) async {
        guard !updatesBlocked else { return }
        guard info.available, !updating, !writing else { return }
        syncMigrationStatus()
        guard !migrationPending else {
            updateIssue = "Finish or recover the rule migration before updating."
            return
        }
        updateIssue = ""
        run = FirmwareRun(from: info.version, major: info.state == .upgrade)
        updating = true
        guard live else {
            await pretend(info)
            return
        }
        let api = API(profile)
        defer { api.session.invalidateAndCancel() }
        let client = PolicyClient(api: api)
        let before = (try? await client.get("core/firmware/upgradestatus")).flatMap { JSONFields.text($0["log"]) } ?? ""
        do {
            // What was confirmed must still be what the firewall would install.
            let now = FirmwareInfo(try await client.get("core/firmware/status"))
            guard now.state == info.state, now.target == info.target else {
                update = now
                throw Problem("The available update changed. Review it again.")
            }
            let answer = try await client.post(
                info.state == .upgrade ? "core/firmware/upgrade" : "core/firmware/update")
            guard PolicyClient.status(answer) == "ok" else { throw Problem("The firewall did not accept the update.") }
        } catch {
            run = nil
            updating = false
            if (error as? Problem)?.readOnly == true { enforceReadOnly() }
            updateIssue = error.localizedDescription
            return
        }
        report("Update started", info.headline)
        await follow(before: before, client: client)
    }
    /// Picks up an update that was started earlier or somewhere else.
    private func rejoin() async {
        let client = PolicyClient(api: reader())
        guard let state = try? await client.get("core/firmware/running"), PolicyClient.status(state) == "busy",
            let answer = try? await client.get("core/firmware/upgradestatus"),
            let log = JSONFields.text(answer["log"]), !updating, run == nil
        else { return }
        let major = log.contains("REQUEST TO UPGRADE")
        guard major || log.contains("REQUEST TO UPDATE") else { return }
        run = FirmwareRun(log: log, from: "", major: major)
        updating = true
        let api = API(profile)
        Task {
            defer { api.session.invalidateAndCancel() }
            await follow(before: "", client: PolicyClient(api: api))
        }
    }
    private func follow(before: String, client: PolicyClient) async {
        let owner = profile
        let started = Date()
        var silent: Date?
        while owner == profile && live {
            try? await Task.sleep(for: .seconds(2))
            guard Date().timeIntervalSince(started) < 3600 else {
                end(.failed("This is taking unusually long. Check the firewall’s own console."))
                return
            }
            guard let answer = try? await client.get("core/firmware/upgradestatus") else {
                // The web interface restarts during an update, so short gaps are normal.
                if silent == nil { silent = Date() }
                if Date().timeIntervalSince(silent!) > 40 {
                    await waitForReturn(client, down: true)
                    return
                }
                continue
            }
            silent = nil
            let log = JSONFields.text(answer["log"]) ?? ""
            switch FirmwareRun.progress(answer, before: before, waited: Date().timeIntervalSince(started)) {
            case .idle: continue
            case .running: if run?.log != log { run?.log = log }
            case .done:
                run?.log = log
                if let problem = FirmwareRun.failure(log) { end(.failed(problem)) } else { await settle(client) }
                return
            case .reboot:
                run?.log = log
                await waitForReturn(client, down: false)
                return
            }
        }
        end(.failed("The connection was changed before the update finished."))
    }
    private func waitForReturn(_ client: PolicyClient, down: Bool) async {
        run?.phase = .restarting
        let started = Date()
        var gone = down
        var steady: Date?
        while Date().timeIntervalSince(started) < 1800 && live {
            try? await Task.sleep(for: .seconds(4))
            guard let raw = try? await client.get("core/firmware/status") else {
                gone = true
                steady = nil
                continue
            }
            // It still answers for a while before it goes down.
            guard gone || Date().timeIntervalSince(started) > 150 else { continue }
            if steady == nil { steady = Date() }
            let version = FirmwareInfo(raw).version
            let changed = !version.isEmpty && version != run?.from
            // A major upgrade restarts more than once.
            let patience: TimeInterval = run?.major == true ? (changed ? 90 : 300) : (changed ? 0 : 45)
            if Date().timeIntervalSince(steady!) >= patience {
                await settle(client)
                return
            }
        }
        end(.failed("The firewall hasn’t come back yet. Check its power, screen or serial console."))
    }
    private func settle(_ client: PolicyClient) async {
        let from = run?.from ?? ""
        let version = (try? await client.get("core/firmware/status")).map { FirmwareInfo($0).version } ?? ""
        if !version.isEmpty { firmware = version }
        end(.finished)
        report(version.isEmpty || version == from ? "Update finished" : "Updated to OPNsense \(version)", address)
        await refresh()
        await checkForUpdate()
    }
    private func end(_ phase: FirmwareRun.Phase) {
        run?.phase = phase
        updating = false
        if case .failed(let reason) = phase {
            logFailure("Update problem", stage: "Firmware update", reason: reason, ai: false)
        }
    }
    /// The same steps in the demo, without a firewall.
    private func pretend(_ info: FirmwareInfo) async {
        for line in [
            "***GOT REQUEST TO UPDATE***", "Fetching packages…", "Upgrading openssl…", "Upgrading unbound…",
            "Upgrading opnsense…",
        ] {
            run?.log += line + "\n"
            try? await Task.sleep(for: .seconds(1))
        }
        if info.reboot {
            run?.phase = .restarting
            try? await Task.sleep(for: .seconds(3))
        }
        guard !live else { return }
        firmware = info.target + " · Demo"
        var now = FirmwareInfo()
        now.state = .current
        now.version = firmware
        update = now
        end(.finished)
        report("Updated to OPNsense \(info.target)", address)
    }
}
