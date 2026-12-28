import SwiftUI
import XCTest

@testable import Harbor

/// Several firewalls. Everything here uses a list in memory and an address where nothing answers.
@MainActor final class FirewallTests: XCTestCase {
    private var saved: [Profile] = []
    private func firewall(_ port: Int, _ name: String? = nil) -> Profile {
        Profile(address: "https://127.0.0.1:\(port)", key: "k\(port)", secret: "s", name: name)
    }
    private func monitor(_ list: [Profile]) async -> Monitor {
        saved = list
        let model = Monitor()
        model.keyring = Keyring(read: { self.saved }, write: { self.saved = $0 })
        await model.restore()
        return model
    }
    func testAddresses() {
        XCTAssertEqual(Profile(address: "https://Firewall.lan").id, Profile(address: "https://firewall.lan:443/").id)
        XCTAssertNotEqual(Profile(address: "https://firewall.lan").id, Profile(address: "https://firewall.lan:8443").id)
        XCTAssertEqual(Profile(address: "nonsense").id, "nonsense")
        XCTAssertEqual(firewall(1).title, "127.0.0.1:1")
        XCTAssertEqual(Profile(name: "", known: "fw").title, "fw")
    }
    func testStorage() throws {
        // A login saved by an earlier version.
        let old = Data(#"{"address":"https://a.test","key":"k","secret":"s","pin":"p"}"#.utf8)
        let list = try JSONDecoder().decode(Profile.Stored.self, from: old).list
        XCTAssertEqual(list, [Profile(address: "https://a.test", key: "k", secret: "s", pin: "p")])
        let both = list + [firewall(2, "Office")]
        let data = try JSONEncoder().encode(Profile.Stored(both))
        XCTAssertEqual(try JSONDecoder().decode(Profile.Stored.self, from: data).list, both)
        // An earlier version still finds the open one.
        let plain = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        XCTAssertEqual(plain?["address"] as? String, "https://a.test")
    }
    func testSwitching() async {
        let model = await monitor([firewall(1, "Home"), firewall(2, "Office")])
        XCTAssertEqual(model.firewalls.map(\.title), ["Home", "Office"])
        XCTAssertEqual(model.applianceName, "Home")
        model.rows[.rules] = [["description": "Home rule"]]
        model.report("Changed at home", "")
        await model.open("127.0.0.1:2")
        XCTAssertEqual(model.profile.title, "Office")
        XCTAssertEqual(saved.map(\.title), ["Office", "Home"], "Opens again at the next launch")
        XCTAssertNil(model.rows[.rules], "Nothing of the other firewall stays on screen")
        XCTAssertTrue(model.history.isEmpty)
        XCTAssertEqual(model.notice, "")
        await model.open("127.0.0.1:1")
        XCTAssertEqual(model.history.map(\.title), ["Changed at home"])
        await model.open("unknown")
        XCTAssertEqual(model.profile.title, "Home")
    }
    func testSettingsFitTheScreen() async throws {
        _ = NSApplication.shared
        let model = await monitor((1...10).map { firewall($0) })
        let host = NSHostingView(rootView: ConnectionSheet(model: model, draft: model.profile).environment(model).environment(Workspace()))
        let screen = try XCTUnwrap(NSScreen.main, "Needs a display").visibleFrame.height
        XCTAssertGreaterThan(host.fittingSize.height, 470)
        XCTAssertLessThanOrEqual(host.fittingSize.height, max(480, screen - 70))
    }
    func testNoSwitchDuringAChange() async {
        let model = await monitor([firewall(1), firewall(2)])
        model.writing = true
        await model.open("127.0.0.1:2")
        await model.forget("127.0.0.1:1")
        XCTAssertEqual(model.profile.id, "127.0.0.1:1")
        model.writing = false
        model.updating = true
        await model.open("127.0.0.1:2")
        XCTAssertEqual(model.profile.id, "127.0.0.1:1")
        XCTAssertEqual(saved.count, 2)
    }
    func testQuickSwitchingEndsAtTheLast() async {
        let model = await monitor([firewall(1), firewall(2), firewall(3)])
        async let first: Void = model.open("127.0.0.1:2")
        async let second: Void = model.open("127.0.0.1:3")
        _ = await (first, second)
        XCTAssertEqual(model.profile.id, saved[0].id)
        XCTAssertEqual(Set(saved.map(\.id)), ["127.0.0.1:1", "127.0.0.1:2", "127.0.0.1:3"])
    }
    func testNamesAndForgetting() async {
        let model = await monitor([firewall(1, "Home"), firewall(2, "Home")])
        XCTAssertEqual(model.label(model.firewalls[0]), "Home (127.0.0.1:1)")
        model.rename("127.0.0.1:2", "  Office ")
        XCTAssertEqual(saved[1].name, "Office")
        XCTAssertEqual(model.label(model.firewalls[0]), "Home")
        model.rename("127.0.0.1:1", "")
        XCTAssertEqual(model.profile.title, "127.0.0.1:1")
        await model.forget("127.0.0.1:1")
        XCTAssertEqual(model.profile.title, "Office", "The next one opens")
        XCTAssertTrue(model.live)
        await model.forget("127.0.0.1:2")
        XCTAssertFalse(model.live)
        XCTAssertTrue(saved.isEmpty && model.firewalls.isEmpty)
    }
    func testAFailedNewOneChangesNothing() async {
        let model = await monitor([firewall(1, "Home")])
        await model.refresh(connecting: firewall(2), adding: true)
        XCTAssertFalse(model.error.isEmpty)
        XCTAssertEqual(saved.map(\.title), ["Home"])
        XCTAssertEqual(model.profile.title, "Home")
    }
}
