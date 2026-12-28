import Foundation
import Network
import SwiftUI

/// True once. State handlers can be called several times, a continuation can't.
final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var used = false
    func first() -> Bool {
        lock.withLock {
            defer { used = true }
            return !used
        }
    }
}

/// The paired Mac, as an iPhone or iPad knows it.
@MainActor @Observable final class MacLink {
    static let shared = MacLink()
    struct Mac: Codable, Equatable {
        var key: LinkKey
        var name: String
        var service: String
        var hosts: [String]
        var port: UInt16
        var providers: [String]
    }
    private(set) var mac: Mac?
    @ObservationIgnored private let vault: Vault?
    var providers: [AIProvider] { (mac?.providers ?? []).compactMap(AIProvider.init) }
    var name: String { mac?.name ?? "your Mac" }

    init(vault: Vault? = Vault(account: "paired mac")) {
        self.vault = vault
        mac = Touch.on ? vault?.read(Mac.self) : nil
    }

    /// Pairs with the Mac and returns the firewalls it manages.
    @discardableResult func pair(_ text: String, name: String) async throws -> [Profile] {
        let code = try LinkCode(text)
        let place = Mac(
            key: code.key, name: "Your Mac", service: code.service, hosts: code.hosts, port: code.port, providers: [])
        let reply = try await call(LinkRequest(kind: .pair, name: name), place, limit: 25)
        guard let key = reply.key else { throw Problem("Your Mac didn’t finish pairing. Try again.") }
        var new = place
        new.key = key
        try keep(new, reply)
        return (reply.firewalls ?? []).filter { (try? $0.origin()) != nil && !$0.key.isEmpty && !$0.secret.isEmpty }
    }
    func forget() {
        mac = nil
        vault?.clear()
        for item in AIProvider.allCases where item != .custom {
            UserDefaults.standard.removeObject(forKey: item.consentKey)
        }
    }
    /// Reads which AIs the Mac offers now, and its current addresses.
    func refresh() async throws {
        guard let mac else { return }
        try keep(mac, try await call(LinkRequest(kind: .hello), mac, limit: 8))
    }
    private func keep(_ place: Mac, _ reply: LinkReply) throws {
        var new = place
        if !reply.name.isEmpty { new.name = reply.name }
        if !reply.hosts.isEmpty { new.hosts = reply.hosts }
        if reply.port != 0 { new.port = reply.port }
        new.providers = reply.providers
        guard new != mac else { return }
        try vault?.save(new)
        mac = new
    }

    func ask(_ provider: AIProvider, _ prompt: AIPrompt) async throws -> String {
        guard let mac else { throw Problem("Pair this device with your Mac first.") }
        let request = LinkRequest(kind: .ask, provider: provider.rawValue, content: prompt.content)
        do {
            var tries = 0
            while true {
                do {
                    let reply = try await call(request, mac, limit: tries == 0 ? 8 : 15)
                    if self.mac?.key == mac.key { try? keep(mac, reply) }
                    return reply.text
                } catch is Wire.Lost {
                    // The phone was locked or changed networks. The Mac keeps the answer for a while.
                    try Task.checkCancellation()
                    tries += 1
                    guard tries < 6 else { throw Problem("The connection to \(mac.name) was lost. Try again.") }
                    try await Task.sleep(for: .seconds(1))
                }
            }
        } catch {
            if Task.isCancelled {
                let stop = LinkRequest(kind: .cancel, id: request.id)
                Task.detached { _ = try? await self.call(stop, mac, limit: 8) }
                throw CancellationError()
            }
            throw error
        }
    }

    private func call(_ request: LinkRequest, _ mac: Mac, limit: Double) async throws -> LinkReply {
        var request = request
        request.from = mac.key.id
        request.proof = mac.key.proof
        var places = mac.hosts.compactMap { host in
            NWEndpoint.Port(rawValue: mac.port).map { NWEndpoint.hostPort(host: NWEndpoint.Host(host), port: $0) }
        }
        places.insert(.service(name: mac.service, type: Wire.type, domain: "local.", interface: nil), at: 0)
        let link = try await Self.open(places, mac.key, name: mac.name, limit: limit)
        defer { link.cancel() }
        try await Wire.send(request, on: link)
        let reply = try await Wire.receive(LinkReply.self, on: link)
        if let error = reply.error { throw Problem(error) }
        return reply
    }

    /// Tries every way to the Mac at once and takes the first that works.
    private nonisolated static func open(_ places: [NWEndpoint], _ key: LinkKey, name: String, limit: Double) async throws
        -> NWConnection
    {
        let race = Race()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { next in
                race.queue.async {
                    race.next = next
                    guard !race.over else { return race.end(.failure(CancellationError())) }
                    race.links = places.map { NWConnection(to: $0, using: Wire.parameters([key])) }
                    for link in race.links {
                        link.stateUpdateHandler = { state in
                            switch state {
                            case .ready: race.end(.success(link))
                            case .waiting(let error), .failed(let error):
                                // Waiting can still end well, for example when someone allows access to the network.
                                if case .tls = error {
                                    race.refused += 1
                                    link.stateUpdateHandler = nil
                                    link.cancel()
                                    // The Mac answered with no. The other ways get a moment, in case this was another computer.
                                    race.queue.asyncAfter(deadline: .now() + 3) { race.end(.failure(race.reason(name))) }
                                }
                            default: break
                            }
                            if race.refused == race.links.count { race.end(.failure(race.reason(name))) }
                        }
                        link.start(queue: race.queue)
                    }
                    race.queue.asyncAfter(deadline: .now() + limit) { race.end(.failure(race.reason(name))) }
                }
            }
        } onCancel: {
            race.queue.async { race.end(.failure(CancellationError())) }
        }
    }
    /// Everything in here runs on its own queue.
    private final class Race: @unchecked Sendable {
        let queue = DispatchQueue(label: "mSense link")
        var links: [NWConnection] = []
        var next: CheckedContinuation<NWConnection, Error>?
        var over = false
        var refused = 0
        func reason(_ name: String) -> Problem {
            refused > 0
                ? Problem("\(name) doesn’t accept this device. Make a new pairing code on the Mac and scan it.")
                : Problem("\(name) can’t be reached. Check that it’s awake with mSense open, and that you’re on the same network or your VPN.")
        }
        func end(_ result: Result<NWConnection, Error>) {
            over = true
            guard let next else { return }
            self.next = nil
            let winner = try? result.get()
            for link in links where link !== winner {
                link.stateUpdateHandler = nil
                link.cancel()
            }
            winner?.stateUpdateHandler = nil
            links = []
            next.resume(with: result)
        }
    }
}
