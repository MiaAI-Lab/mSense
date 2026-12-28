import Foundation
import UserNotifications

/// Asks the firewall how it is doing while nobody has the app open. Only reads.
enum Probe {
    enum Answer: Sendable {
        case reading(Snapshot)
        /// Nothing at that address answered.
        case silent(String)
        /// Something answered, but not in a way that says anything about the firewall:
        /// another network’s router, or a login that no longer works.
        case refused(String)
    }
    static let sections: [SectionID] = [.gateways, .services, .devices, .system, .overview]

    static func read(_ api: API, _ sections: [SectionID] = sections, firmware: Bool = true) async -> Answer {
        let date = Date()
        async let info: FirmwareInfo? = {
            guard firmware, let data = try? await api.request("core/firmware/status") else { return nil }
            return (try? API.object(data)).map(FirmwareInfo.init)
        }()
        var rows: [SectionID: [Row]] = [:]
        var problem: Error?
        await withTaskGroup(of: (SectionID, Result<[Row], Error>).self) { group in
            for id in sections {
                group.addTask {
                    do { return (id, .success(try await api.fetch(id))) } catch { return (id, .failure(error)) }
                }
            }
            for await (id, result) in group {
                switch result {
                case .success(let list): rows[id] = list
                case .failure(let error): problem = error
                }
            }
        }
        let update = await info
        if !rows.isEmpty { return .reading(Snapshot(rows: rows, update: update, date: date)) }
        if !api.trust.observed.isEmpty { return .refused("Another device answered") }
        guard let error = problem as? URLError else { return .refused(problem?.localizedDescription ?? "Out of reach") }
        return unanswered(error) ? .silent("Out of reach") : .refused("Out of reach")
    }
    /// A refused connection means that something is there. Only silence counts as no answer.
    static func unanswered(_ error: URLError) -> Bool {
        guard [.timedOut, .cannotConnectToHost].contains(error.code) else { return false }
        return error.userInfo["_kCFStreamErrorCodeKey"] as? Int != Int(ECONNREFUSED)
    }

    /// One full check: read, compare with the last time, tell the news.
    @discardableResult static func run(_ profile: Profile) async -> Ledger {
        let api = API(profile)
        defer { api.session.invalidateAndCancel() }
        let kinds = Shelf.kinds
        let before = Shelf.read(profile.address) ?? Ledger(address: profile.address)
        var answer = await read(api)
        // Restarting a service takes a moment, and a gateway can miss a beat.
        if case .reading(var first) = answer, before.doubts(first) {
            try? await Task.sleep(for: .seconds(5))
            if case .reading(let second) = await read(api, [.gateways, .services], firmware: false) {
                first.gateways = second.gateways ?? first.gateways
                if second.stopped != nil { (first.running, first.stopped) = (second.running, second.stopped) }
                answer = .reading(first)
            }
        }
        let ledger: Ledger
        let news: [Warning]
        switch answer {
        case .reading(let new):
            let found = Network.address(of: profile)
            (ledger, news) = Shelf.change(profile.address) {
                $0.host = found ?? $0.host
                return $0.take(new, kinds: kinds)
            }
        case .silent(let why):
            let near = (before.host ?? Network.address(of: profile)).map(Network.near) ?? false
            (ledger, news) = Shelf.change(profile.address) { $0.miss(why, near: near, kinds: kinds) }
        case .refused(let why):
            (ledger, news) = Shelf.change(profile.address) { $0.miss(why, near: false, kinds: kinds) }
        }
        if !news.isEmpty {
            let several = ((try? Profile.all()) ?? []).count > 1
            for item in news { await tell(item, about: profile, named: several) }
        }
        return ledger
    }
    /// `named` says which firewall it is about, for people with more than one.
    static func tell(_ item: Warning, about profile: Profile, named: Bool) async {
        let content = UNMutableNotificationContent()
        content.title = item.title
        content.body = item.body
        if named { content.subtitle = profile.title }
        content.sound = .default
        content.threadIdentifier = item.kind.rawValue
        content.userInfo = ["section": item.section.link, "firewall": profile.id]
        try? await UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: profile.id + "/" + item.id, content: content, trigger: nil))
    }
}

extension SectionID {
    /// The name used in links from widgets and notifications.
    var link: String { String(describing: self) }
    init?(link: String?) {
        guard let found = Self.allCases.first(where: { $0.link == link }) else { return nil }
        self = found
    }
    var url: URL { URL(string: "msense://" + link)! }
    /// The page of one certain firewall.
    func url(_ firewall: String?) -> URL { firewall.map { url.appending(queryItems: [.init(name: "firewall", value: $0)]) } ?? url }
}

/// Which network this device is on, as far as its own addresses tell.
enum Network {
    static func number(_ text: String) -> UInt32? {
        var address = in_addr()
        return inet_pton(AF_INET, text, &address) == 1 ? UInt32(bigEndian: address.s_addr) : nil
    }
    /// The firewall’s IPv4 address. Looks the name up if it has one.
    static func address(of profile: Profile) -> String? {
        guard let host = try? profile.origin().host() else { return nil }
        if number(host) != nil { return host }
        var hints = addrinfo()
        hints.ai_family = AF_INET
        hints.ai_socktype = SOCK_STREAM
        var list: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, nil, &hints, &list) == 0, let first = list?.pointee.ai_addr else { return nil }
        defer { freeaddrinfo(list) }
        return text(first)
    }
    private static func text(_ address: UnsafePointer<sockaddr>) -> String? {
        var buffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        guard getnameinfo(address, socklen_t(MemoryLayout<sockaddr_in>.size), &buffer, socklen_t(buffer.count), nil, 0, NI_NUMERICHOST) == 0
        else { return nil }
        return String(cString: buffer)
    }
    static func same(_ a: String, _ b: String, mask: String) -> Bool {
        guard let a = number(a), let b = number(b), let mask = number(mask), mask != 0 else { return false }
        return a & mask == b & mask
    }
    /// True when this device’s Wi-Fi or cable shares a network with that address. A VPN doesn’t count.
    static func near(_ host: String) -> Bool {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0 else { return false }
        defer { freeifaddrs(list) }
        var next = list
        while let item = next?.pointee {
            next = item.ifa_next
            guard String(cString: item.ifa_name).hasPrefix("en"), let address = item.ifa_addr, let mask = item.ifa_netmask,
                address.pointee.sa_family == UInt8(AF_INET), let own = text(address), let range = text(mask)
            else { continue }
            if same(own, host, mask: range) { return true }
        }
        return false
    }
}
