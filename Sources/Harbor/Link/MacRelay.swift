#if os(macOS)
import AppKit
import Darwin
import Network

/// Answers questions from paired iPhones and iPads with the AIs that are set up on this Mac.
/// A device can ask and nothing else: the instructions, the tools and the answer format come from the Mac.
/// It gets the firewall’s login once, as the answer to the code on this screen.
@MainActor @Observable final class MacRelay {
    /// The demo keeps pairings in memory only.
    static let shared = MacRelay(
        vault: CommandLine.arguments.contains("--demo") ? nil : Vault(account: "paired devices"))
    struct Device: Codable, Identifiable, Equatable {
        var key: LinkKey
        var name: String
        var paired = Date()
        var id: String { key.id }
    }
    private(set) var devices: [Device] = []
    private(set) var code: LinkCode?
    private(set) var codeEnds = Date.distantPast
    /// The device that was paired while the code was on screen.
    private(set) var joined: Device?
    private(set) var issue = ""
    var active: Bool { listener != nil }
    var usedPort: UInt16 { port }

    @ObservationIgnored private var listener: NWListener?
    @ObservationIgnored private var port = Wire.port
    @ObservationIgnored private var links = 0
    @ObservationIgnored private var jobs: [UUID: Job] = [:]
    @ObservationIgnored private var last: Task<String, Error>?
    @ObservationIgnored private var clock: Task<Void, Never>?
    @ObservationIgnored private var awake: NSObjectProtocol?
    @ObservationIgnored private let vault: Vault?
    /// Replaced in tests.
    @ObservationIgnored var answer: (AIProvider, AIPrompt) async throws -> String = AIRunner.ask
    @ObservationIgnored var offered: () -> [String] = { MacRelay.ready() }
    @ObservationIgnored lazy var firewalls: () -> [Profile] = { [vault] in
        vault == nil ? [] : (try? Profile.all()) ?? []
    }
    private struct Job {
        let device: String
        let task: Task<String, Error>
        let started = Date()
    }
    private static let flag = "aiRelay"

    init(vault: Vault?) { self.vault = vault }

    /// At launch. The Keychain is only read when something was paired.
    func start() {
        guard UserDefaults.standard.bool(forKey: Self.flag), let vault, devices.isEmpty else { return }
        devices = vault.read([Device].self) ?? []
        if !devices.isEmpty { Task { try? await listen() } }
    }

    // MARK: Pairing

    func invite() async {
        joined = nil
        issue = ""
        let key = LinkKey.new("pair")
        do {
            code = LinkCode(service: service, hosts: Self.addresses(), port: port, key: key)
            try await listen()
            // The usual port may have been taken.
            code?.port = port
            codeEnds = Date().addingTimeInterval(300)
            clock?.cancel()
            clock = Task {
                do { try await Task.sleep(for: .seconds(300)) } catch { return }
                await endInvite()
            }
        } catch {
            code = nil
            issue = "Pairing couldn’t start. " + error.localizedDescription
        }
    }
    func endInvite() async {
        clock?.cancel()
        guard code != nil else { return }
        code = nil
        try? await listen()
    }
    func remove(_ device: Device) async {
        devices.removeAll { $0.id == device.id }
        for (id, job) in jobs where job.device == device.id {
            job.task.cancel()
            jobs[id] = nil
        }
        store()
        try? await listen()
    }
    private func store() {
        guard let vault else { return }
        UserDefaults.standard.set(!devices.isEmpty, forKey: Self.flag)
        if devices.isEmpty { vault.clear() } else {
            do { try vault.save(devices) } catch { issue = error.localizedDescription }
        }
    }

    // MARK: Listening

    @ObservationIgnored private lazy var service: String = {
        guard vault != nil else { return "mSense-" + UUID().uuidString.prefix(8) }
        if let known = UserDefaults.standard.string(forKey: "aiRelayName") { return known }
        let new = "mSense-" + UUID().uuidString.prefix(8)
        UserDefaults.standard.set(new, forKey: "aiRelayName")
        return new
    }()

    /// Starts again with the keys that are valid now. Without any, nothing listens.
    private func listen() async throws {
        if let old = listener {
            listener = nil
            await withCheckedContinuation { (next: CheckedContinuation<Void, Never>) in
                let once = Once()
                old.stateUpdateHandler = { if case .cancelled = $0, once.first() { next.resume() } }
                if case .failed = old.state, once.first() { next.resume() }
                old.cancel()
                DispatchQueue.main.asyncAfter(deadline: .now() + 2) { if once.first() { next.resume() } }
            }
        }
        let keys = devices.map(\.key) + (code.map { [$0.key] } ?? [])
        guard !keys.isEmpty else {
            if let awake { ProcessInfo.processInfo.endActivity(awake) }
            awake = nil
            return
        }
        do { try await open(keys, port) } catch {
            try await open(keys, 0)
        }
        // In the background macOS would otherwise slow the app down until a question times out.
        if awake == nil {
            awake = ProcessInfo.processInfo.beginActivity(
                options: .userInitiatedAllowingIdleSystemSleep, reason: "Answering paired devices")
        }
    }
    private func open(_ keys: [LinkKey], _ wanted: UInt16) async throws {
        let new = try NWListener(using: Wire.parameters(keys), on: wanted == 0 ? .any : NWEndpoint.Port(rawValue: wanted)!)
        new.service = NWListener.Service(name: service, type: Wire.type)
        new.newConnectionHandler = { [weak self] link in
            Task { @MainActor in await self?.serve(link) }
        }
        try await withCheckedThrowingContinuation { (next: CheckedContinuation<Void, Error>) in
            let once = Once()
            new.stateUpdateHandler = { state in
                switch state {
                case .ready: if once.first() { next.resume() }
                case .failed(let error), .waiting(let error):
                    if once.first() {
                        new.cancel()
                        next.resume(throwing: error)
                    }
                default: break
                }
            }
            new.start(queue: .main)
        }
        port = new.port?.rawValue ?? wanted
        listener = new
        // The network can go away later, for example during sleep.
        new.stateUpdateHandler = { [weak self, weak new] state in
            guard case .failed = state else { return }
            Task { @MainActor in
                guard let self, let new, self.listener === new else { return }
                try? await Task.sleep(for: .seconds(3))
                if self.listener === new { try? await self.listen() }
            }
        }
    }

    // MARK: Answering

    private func serve(_ link: NWConnection) async {
        guard links < 16 else { return link.cancel() }
        links += 1
        link.start(queue: .global(qos: .userInitiated))
        defer {
            links -= 1
            // Lets the answer leave before the connection closes.
            link.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in link.cancel() })
        }
        let slow = Task {
            try await Task.sleep(for: .seconds(15))
            link.cancel()
        }
        guard let request = try? await Wire.receive(LinkRequest.self, on: link) else { return slow.cancel() }
        slow.cancel()
        try? await Wire.send(await reply(to: request), on: link)
    }
    private func reply(to request: LinkRequest) async -> LinkReply {
        if request.kind == .pair {
            guard let code, code.key.id == request.from, code.key.matches(request.proof), Date() < codeEnds else {
                return LinkReply(error: "This code is no longer valid. Make a new one on your Mac.")
            }
            self.code = nil
            clock?.cancel()
            let name = String(request.name.clean.filter { !$0.isNewline }.prefix(40))
            let device = Device(key: .new("device"), name: name.isEmpty ? "iPhone" : name)
            devices.append(device)
            store()
            do { try await listen() } catch { return LinkReply(error: "Your Mac couldn’t finish pairing. Try again.") }
            joined = device
            var reply = about()
            reply.key = device.key
            reply.firewalls = firewalls()
            return reply
        }
        guard let device = devices.first(where: { $0.id == request.from }), device.key.matches(request.proof) else {
            return LinkReply(error: "Your Mac no longer knows this device. Pair it again.")
        }
        var reply = about()
        switch request.kind {
        case .pair, .hello: break
        case .cancel:
            if let job = jobs[request.id], job.device == device.id { job.task.cancel() }
        case .ask:
            guard reply.providers.contains(request.provider), let provider = AIProvider(rawValue: request.provider) else {
                reply.error = "That AI isn’t set up on your Mac anymore. Choose another one."
                return reply
            }
            do { reply.text = try await job(request, provider, device.id).value } catch is CancellationError {
                reply.error = "The question was stopped."
            } catch { reply.error = error.localizedDescription }
        }
        return reply
    }
    /// The same question gets the same answer, so a phone that was locked in between can come back for it.
    private func job(_ request: LinkRequest, _ provider: AIProvider, _ device: String) -> Task<String, Error> {
        jobs = jobs.filter { Date().timeIntervalSince($0.value.started) < 1800 }
        if let known = jobs[request.id], known.device == device { return known.task }
        for job in jobs.values where job.device == device { job.task.cancel() }
        let before = last
        let prompt = AIPrompt(instructions: AIContext.instructions, content: request.content)
        // One after the other, so two devices never have two models working at once.
        let task = Task {
            _ = await before?.result
            try Task.checkCancellation()
            return try await answer(provider, prompt)
        }
        last = task
        jobs[request.id] = Job(device: device, task: task)
        return task
    }
    private func about() -> LinkReply {
        LinkReply(name: Self.name, providers: offered(), hosts: Self.addresses(), port: port)
    }

    // MARK: This Mac

    static var name: String { Host.current().localizedName ?? "Mac" }
    /// The AIs that can answer: installed tools, and an own model that was set up.
    static func ready() -> [String] {
        var list = AIProvider.offered.filter { $0.tool != nil && $0.executable != nil }
        let address = UserDefaults.standard.string(forKey: AIEndpoint.addressKey) ?? ""
        if !address.clean.isEmpty && !AIProvider.custom.model.isEmpty { list.append(.shared) }
        return list.map(\.rawValue)
    }
    /// Addresses in the own network. Used when the phone can't find the Mac by name, such as through a VPN.
    static func addresses() -> [String] {
        var first: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&first) == 0 else { return [] }
        defer { freeifaddrs(first) }
        var found: [String] = []
        for item in sequence(first: first, next: { $0?.pointee.ifa_next }) {
            guard let face = item?.pointee, let address = face.ifa_addr, address.pointee.sa_family == UInt8(AF_INET),
                String(cString: face.ifa_name).hasPrefix("en"), face.ifa_flags & UInt32(IFF_UP) != 0
            else { continue }
            var text = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(address, socklen_t(address.pointee.sa_len), &text, socklen_t(text.count), nil, 0, NI_NUMERICHOST) == 0 {
                let host = String(cString: text)
                if AIEndpoint.nearby(host) && !found.contains(host) { found.append(host) }
            }
        }
        return Array(found.prefix(3))
    }
}

/// Keeps mSense running for paired devices after its window is closed.
final class MacDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) { MainActor.assumeIsolated { MacRelay.shared.start() } }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        MainActor.assumeIsolated { MacRelay.shared.devices.isEmpty && !UserDefaults.standard.bool(forKey: "showHarborMenu") }
    }
}
#endif
