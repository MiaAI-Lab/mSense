import Foundation

/// The small store that mSense shares with its widgets.
enum Shelf {
    /// The ID of the app, also inside its widgets. People who build mSense choose their own in Local.xcconfig.
    static let app: String = {
        #if os(iOS)
            let id = Bundle.main.bundleIdentifier ?? ""
            return id.hasSuffix(".widgets") ? String(id.dropLast(8)) : id
        #else
            "com.miaailab.msense"
        #endif
    }()
    static let group = "group." + app
    static let settings = UserDefaults(suiteName: group) ?? .standard
    /// Alerts as a whole. Off until someone asks for them.
    static let alerts = "alerts"
    /// The look of the app, so widgets match it.
    static let theme = "theme", accentLight = "accentLight", accentDark = "accentDark"

    static let file: URL? = {
        #if os(iOS)
            let base = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)
        #else
            let base: URL? = nil
        #endif
        guard var folder = base?.appending(path: "Library/Application Support", directoryHint: .isDirectory) else { return nil }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? folder.setResourceValues(values)
        return folder.appending(path: "status.json")
    }()
    static var kinds: Set<Warning.Kind> {
        guard settings.bool(forKey: alerts) else { return [] }
        return Set(Warning.Kind.allCases.filter { settings.object(forKey: $0.key) as? Bool ?? $0.standard })
    }
    static func read(_ address: String, file: URL? = file) -> Ledger? { all(file)[address] }
    /// What is known about each firewall, by address.
    private static func all(_ file: URL?) -> [String: Ledger] {
        guard let file, let data = try? Data(contentsOf: file) else { return [:] }
        if let list = try? JSONDecoder().decode([String: Ledger].self, from: data) { return list }
        // Earlier versions kept only one.
        guard let one = try? JSONDecoder().decode(Ledger.self, from: data) else { return [:] }
        return [one.address: one]
    }
    /// Changes the stored state in one step. The app and its widgets can both be checking,
    /// and the same event must not be told twice.
    @discardableResult static func change<T>(
        _ address: String, file: URL? = file, _ edit: (inout Ledger) -> T
    ) -> (Ledger, T) {
        var ledger = Ledger(address: address)
        var answer: T!
        update(file) { list in
            ledger = list[address] ?? ledger
            answer = edit(&ledger)
            list[address] = ledger
        }
        return (ledger, answer)
    }
    private static func update(_ file: URL?, _ edit: (inout [String: Ledger]) -> Void) {
        guard let file else {
            var none: [String: Ledger] = [:]
            return edit(&none)
        }
        let lock = open(file.path + ".lock", O_CREAT | O_RDWR, 0o600)
        if lock >= 0 { flock(lock, LOCK_EX) }
        defer {
            if lock >= 0 {
                flock(lock, LOCK_UN)
                close(lock)
            }
        }
        var list = all(file)
        edit(&list)
        if let data = try? JSONEncoder().encode(list) {
            #if os(iOS)
                try? data.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            #else
                try? data.write(to: file, options: .atomic)
            #endif
        }
    }
    static func clear(_ address: String, file: URL? = file) {
        if file != nil { update(file) { $0[address] = nil } }
    }
}
