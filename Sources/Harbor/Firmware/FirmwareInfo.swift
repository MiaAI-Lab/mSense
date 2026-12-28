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
            target = packages.first { ["opnsense", "opnsense-business", "opnsense-devel"].contains($0.name) }?.new ?? ""
        }
        // "…total download size is 120.4MiB."
        if let range = message.range(of: #"\d+(\.\d+)?\s?([KMGT]iB|B)\b"#, options: .regularExpression) {
            size = String(message[range]).replacingOccurrences(of: "iB", with: "B")
            if let unit = size.firstIndex(where: \.isLetter), unit > size.startIndex, size[size.index(before: unit)] != " " {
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
        var text = html.replacingOccurrences(of: #"(?is)<(script|style|head)\b.*?</\1>"#, with: "", options: .regularExpression)
        text = text.replacingOccurrences(of: #"\s*\n\s*"#, with: " ", options: .regularExpression)
        for (pattern, new) in [
            (#"(?i)<li[^>]*>\s*(<p[^>]*>)?"#, "\n• "), (#"(?i)<br\s*/?>"#, "\n"), (#"(?i)</(p|h\d|ul|ol|pre|div)>"#, "\n\n"),
            (#"(?s)<[^>]+>"#, ""),
        ] { text = text.replacingOccurrences(of: pattern, with: new, options: .regularExpression) }
        for (entity, sign) in [
            ("&nbsp;", " "), ("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#39;", "’"), ("&#039;", "’"), ("&amp;", "&"),
        ] { text = text.replacingOccurrences(of: entity, with: sign) }
        text = text.replacingOccurrences(of: #"[ \t]*\n[ \t]*"#, with: "\n", options: .regularExpression)
        text = text.replacingOccurrences(of: #"\n+• "#, with: "\n• ", options: .regularExpression)
        return text.replacingOccurrences(of: #"\n{3,}"#, with: "\n\n", options: .regularExpression).clean
    }
}
