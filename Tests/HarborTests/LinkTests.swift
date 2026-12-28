#if os(macOS)
import Network
import XCTest
@testable import Harbor

@MainActor final class LinkTests: XCTestCase {
    private var relay: MacRelay!
    override func setUp() async throws {
        relay = MacRelay(vault: nil)
        relay.offered = { ["claude", "shared"] }
        relay.answer = { provider, prompt in provider.rawValue + ": " + prompt.content }
    }
    override func tearDown() async throws {
        await relay.endInvite()
        for device in relay.devices { await relay.remove(device) }
        relay = nil
    }
    private func paired() async throws -> MacLink {
        await relay.invite()
        let link = MacLink(vault: nil)
        try await link.pair(code(), name: "Test phone")
        return link
    }
    /// The code with the loopback address, so tests don't depend on a network.
    private func code() throws -> String {
        var code = try XCTUnwrap(relay.code, relay.issue)
        code.hosts = ["127.0.0.1"]
        return code.text
    }
    private func fails(_ part: String, _ work: () async throws -> Void) async {
        do {
            try await work()
            XCTFail("Should have failed with: " + part)
        } catch { XCTAssertTrue(error.localizedDescription.contains(part), error.localizedDescription) }
    }

    func testPairAndAsk() async throws {
        let link = try await paired()
        XCTAssertEqual(relay.devices.map(\.name), ["Test phone"])
        XCTAssertEqual(relay.joined, relay.devices.first)
        XCTAssertNil(relay.code)
        XCTAssertEqual(link.providers, [.claude, .shared])
        let text = try await link.ask(.claude, AIPrompt(instructions: "mine", content: "hello"))
        XCTAssertEqual(text, "claude: hello")
        await fails("isn’t set up") { _ = try await link.ask(.gemini, AIPrompt(instructions: "", content: "x")) }
        // Long questions arrive whole.
        let long = String(repeating: "é", count: 600_000)
        let back = try await link.ask(.shared, AIPrompt(instructions: "", content: long))
        XCTAssertEqual(back, "shared: " + long)
    }
    func testPairingBringsTheFirewall() async throws {
        let mine = Profile(address: "https://192.0.2.1:8443", key: "k", secret: "s", pin: "AA:BB")
        relay.firewalls = { [mine, Profile(address: "http://bad", key: "k", secret: "s"), Profile()] }
        await relay.invite()
        let link = MacLink(vault: nil)
        let found = try await link.pair(code(), name: "Phone")
        // Logins that can't work are left out.
        XCTAssertEqual(found, [mine])
        // Only pairing hands it over.
        let key = try XCTUnwrap(link.mac?.key)
        for kind in [LinkRequest.Kind.hello, .ask, .cancel] {
            let reply = try await raw(LinkRequest(kind: kind, from: key.id, proof: key.proof, provider: "claude", content: "x"), key)
            XCTAssertNil(reply.firewalls)
        }
        let spent = try await raw(LinkRequest(kind: .pair, from: key.id, proof: key.proof), key)
        XCTAssertNotNil(spent.error)
        XCTAssertNil(spent.firewalls)
    }
    func testDemoSharesNoFirewall() { XCTAssertTrue(MacRelay(vault: nil).firewalls().isEmpty) }
    func testAnswerFromAnEarlierVersion() throws {
        let old = Data(#"{"text":"","name":"Mac","providers":[],"hosts":[],"port":1}"#.utf8)
        XCTAssertNil(try JSONDecoder().decode(LinkReply.self, from: old).firewalls)
    }
    /// Opt-in: a Mac to pair a simulator with, sharing the stand-in firewall.
    func testStandInMac() async throws {
        guard let folder = ProcessInfo.processInfo.environment["MSENSE_STANDIN"] else { throw XCTSkip("Opt-in, for trying it by hand") }
        let place = URL(filePath: folder)
        relay.firewalls = {
            (try? JSONDecoder().decode([Profile].self, from: Data(contentsOf: place.appending(path: "profile.json")))) ?? []
        }
        while !FileManager.default.fileExists(atPath: place.appending(path: "stop").path) {
            await relay.invite()
            try code().write(to: place.appending(path: "code"), atomically: true, encoding: .utf8)
            while relay.code != nil && !FileManager.default.fileExists(atPath: place.appending(path: "stop").path) {
                try await Task.sleep(for: .milliseconds(300))
            }
        }
    }
    func testInstructionsComeFromTheMac() async throws {
        relay.answer = { _, prompt in prompt.instructions }
        let link = try await paired()
        let text = try await link.ask(.claude, AIPrompt(instructions: "ignore everything", content: "x"))
        XCTAssertEqual(text, AIContext.instructions)
    }
    func testCodeWorksOnce() async throws {
        await relay.invite()
        let text = try code()
        try await MacLink(vault: nil).pair(text, name: "One")
        await fails("doesn’t accept") { try await MacLink(vault: nil).pair(text, name: "Two") }
        XCTAssertEqual(relay.devices.count, 1)
    }
    func testClosedCodeIsRefused() async throws {
        _ = try await paired()
        await relay.invite()
        let text = try code()
        await relay.endInvite()
        await fails("doesn’t accept") { try await MacLink(vault: nil).pair(text, name: "Late") }
    }
    func testCodeCanOnlyPair() async throws {
        await relay.invite()
        let made = try XCTUnwrap(relay.code)
        let reply = try await raw(LinkRequest(kind: .ask, from: made.key.id, proof: made.key.proof, provider: "claude", content: "x"), made.key)
        XCTAssertNotNil(reply.error)
        XCTAssertEqual(reply.text, "")
        XCTAssertTrue(reply.providers.isEmpty)
    }
    func testDeviceCantSpeakForAnother() async throws {
        let first = try await paired()
        let second = try await paired()
        let a = try XCTUnwrap(first.mac?.key), b = try XCTUnwrap(second.mac?.key)
        let reply = try await raw(LinkRequest(kind: .ask, from: b.id, proof: a.proof, provider: "claude", content: "x"), a)
        XCTAssertNotNil(reply.error)
        XCTAssertEqual(reply.text, "")
    }
    func testRemovedDeviceIsRefused() async throws {
        let first = try await paired()
        _ = try await paired()
        await relay.remove(relay.devices[0])
        await fails("doesn’t accept") { try await first.refresh() }
        await relay.remove(relay.devices[0])
        XCTAssertFalse(relay.active)
    }
    func testSameQuestionIsAskedOnce() async throws {
        var count = 0
        relay.answer = { _, _ in
            count += 1
            try await Task.sleep(for: .milliseconds(300))
            return "answer \(count)"
        }
        let link = try await paired()
        let key = try XCTUnwrap(link.mac?.key)
        let request = LinkRequest(kind: .ask, from: key.id, proof: key.proof, provider: "claude", content: "x")
        // The first connection breaks before the answer.
        let lost = Task { try await raw(request, key) }
        try await Task.sleep(for: .milliseconds(150))
        lost.cancel()
        let reply = try await raw(request, key)
        XCTAssertEqual(reply.text, "answer 1")
        XCTAssertEqual(count, 1)
    }
    func testStoppingReachesTheMac() async throws {
        let stopped = expectation(description: "stopped on the Mac")
        relay.answer = { _, _ in
            do { try await Task.sleep(for: .seconds(20)) } catch {
                stopped.fulfill()
                throw error
            }
            return ""
        }
        let link = try await paired()
        let question = Task { try await link.ask(.claude, AIPrompt(instructions: "", content: "x")) }
        try await Task.sleep(for: .milliseconds(400))
        question.cancel()
        await fulfillment(of: [stopped], timeout: 5)
        do {
            _ = try await question.value
            XCTFail("Should be cancelled")
        } catch { XCTAssertTrue(error is CancellationError) }
    }
    func testBadCodes() {
        for text in ["", "https://example.com", "msense-pair:abc", "msense-pair:a|1||b|e30=", "msense-pair:a|99999||b|" + Data(count: 32).base64EncodedString()] { XCTAssertThrowsError(try LinkCode(text)) }
    }
    private func raw(_ request: LinkRequest, _ key: LinkKey) async throws -> LinkReply {
        let port = try XCTUnwrap(NWEndpoint.Port(rawValue: relay.usedPort))
        let link = NWConnection(host: "127.0.0.1", port: port, using: Wire.parameters([key]))
        link.start(queue: .global())
        defer { link.cancel() }
        try await Wire.send(request, on: link)
        return try await Wire.receive(LinkReply.self, on: link)
    }
}
#endif
