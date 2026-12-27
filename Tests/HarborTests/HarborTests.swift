import XCTest

@testable import Harbor

final class HarborTests: XCTestCase {
    func testOrigin() throws {
        XCTAssertEqual(try Profile().origin().host, "192.168.1.1")
        for bad in [
            "http://example.org", "https://user@example.org", "https://example.org/test", "https://example.org?x=y",
            "https://example.org:99999",
        ] {
            XCTAssertThrowsError(try Profile(address: bad).origin())
        }
    }
    func testParsing() throws {
        for (section, json) in [
            (SectionID.gateways, #"{"status":"ok","items":[{"name":"WAN"}]}"#),
            (.services, #"{"rows":[{"name":"DNS","running":1}]}"#), (.rules, #"{"rows":[{"action":"pass"}]}"#),
            (.devices, #"[{"ip":"192.0.2.10"}]"#),
        ] {
            XCTAssertEqual(try API.parse(Data(json.utf8), section).count, 1)
            XCTAssertThrowsError(try API.parse(Data("{}".utf8), section))
        }
        XCTAssertThrowsError(try API.parse(Data(#"{"status":"failed","items":[]}"#.utf8), .gateways))
    }
    @MainActor func testTraffic() async throws {
        let model = Monitor()
        model.rows[.overview] = try API.parse(
            Data(#"{"statistics":{"[WAN] (igb0) / link":{"name":"igb0","received-bytes":100,"sent-bytes":200}}}"#.utf8),
            .overview)
        let start = Date()
        model.record(start)
        XCTAssertTrue(model.samples.isEmpty)
        model.rows[.overview]?[0]["received-bytes"] = "1250100"
        model.record(start.addingTimeInterval(10))
        XCTAssertEqual(model.samples.last?.incoming, 1)
        model.rows[.overview]?[0]["received-bytes"] = "0"
        model.record(start.addingTimeInterval(20))
        XCTAssertTrue(model.samples.isEmpty)
    }
}

extension HarborTests {
    func testEachResponseKeepsItsSection() async throws {
        let results = await Monitor.load { id in
            if id == .services { throw Problem("Denied") }
            return [["source": id.rawValue]]
        }
        XCTAssertEqual(results.count, SectionID.allCases.count)
        for id in SectionID.allCases {
            if id == .services {
                XCTAssertThrowsError(try results[id]?.get())
            } else {
                XCTAssertEqual(try results[id]?.get().first?["source"], id.rawValue)
            }
        }
    }
}
