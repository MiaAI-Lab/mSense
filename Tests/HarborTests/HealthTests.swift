import XCTest

@testable import Harbor

final class HealthTests: XCTestCase {
    let up: Row = ["name": "WAN", "status_translated": "Online"]
    let down: Row = ["name": "LTE", "status_translated": "Offline"]
    func testOnlyClaimsWhatIsKnown() {
        XCTAssertEqual(Health.assess(gateways: nil, issues: [], error: "", loaded: false).level, .waiting)
        XCTAssertEqual(Health.assess(gateways: [], issues: [], error: "", loaded: true).headline, "Connected")
        XCTAssertEqual(Health.assess(gateways: [up], issues: [], error: "", loaded: true).level, .good)
    }
    func testProblemsWin() {
        let one = Health.assess(gateways: [up, down], issues: [.logs], error: "", loaded: true)
        XCTAssertEqual(one.level, .attention)
        XCTAssertEqual(one.headline, "LTE needs attention")
        XCTAssertEqual(Health.assess(gateways: [up], issues: [.dns], error: "", loaded: true).level, .attention)
        XCTAssertEqual(Health.assess(gateways: [up], issues: [], error: "Timeout", loaded: true).level, .offline)
    }
    func testInspectorFollowsTheSameRecord() {
        let item = Inspected(section: .services, row: ["id": "dns", "running": "1"])
        XCTAssertEqual(item.current(in: [["id": "ntp"], ["id": "dns", "running": "0"]])["running"], "0")
        XCTAssertEqual(item.current(in: [["id": "ntp"]])["running"], "1")
        // Rows without a dependable identity are never matched to a lookalike.
        let event = Inspected(section: .logs, row: ["src": "192.0.2.1", "action": "pass"])
        XCTAssertEqual(event.current(in: [["src": "192.0.2.1", "action": "block"]])["action"], "pass")
    }
    func testAnyAccentStaysReadable() {
        for hex in Accent.presets.map(\.hex) + ["000000", "FFFFFF", "FFFF00", "0000FF", "not a color"] {
            let accent = Accent(hex: hex)
            XCTAssertGreaterThan(accent.fill.contrast(.init(1, 1, 1)), 4.5, hex)
            XCTAssertGreaterThan(accent.light.contrast(.init(0.93, 0.95, 0.97)), 4.5, hex)
            XCTAssertGreaterThan(accent.dark.contrast(.init(0.16, 0.16, 0.17)), 4.5, hex)
        }
        XCTAssertEqual(Accent.RGB(hex: "4DA3FF")?.hex, "4DA3FF")
        XCTAssertTrue(Accent(hex: "8B8CFF").nearPurple)
        XCTAssertFalse(Accent(hex: Accent.standard).nearPurple)
    }
    func testThemes() {
        XCTAssertEqual(Theme.scheme("OLED"), .dark)
        XCTAssertEqual(Theme.scheme("Dark"), .dark)
        XCTAssertEqual(Theme.scheme("Light"), .light)
        XCTAssertNil(Theme.scheme("System"))
        XCTAssertNil(Theme.scheme("unknown"))
    }
    func testMemoryUnits() {
        let row: Row = ["used": "3625975808", "used_frmt": "3458", "total": "8", "total_frmt": "8 GB"]
        XCTAssertTrue(Format.memory(row, "used").hasSuffix("GB"))
        XCTAssertEqual(Format.memory(row, "total"), "8 GB")
    }
    @MainActor func testEndpointNames() {
        let model = Monitor()
        let rule: Row = [
            "source_net": "opt1", "destination_net": "wanip", "destination_port": "443", "destination_not": "1",
        ]
        XCTAssertEqual(model.displayEndpoint(rule, "source"), "Guest network")
        XCTAssertEqual(model.displayEndpoint(rule, "destination"), "Except WAN address · 443")
        XCTAssertEqual(model.displayEndpoint(["source_net": "Workstations"], "source"), "Workstations")
        XCTAssertEqual(model.displayEndpoint([:], "source"), "Any")
        XCTAssertEqual(model.displayEndpoint(["source_net": "(self)"], "source"), "This firewall")
    }
}
