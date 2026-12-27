import XCTest

@testable import Harbor

final class MigrationTests: XCTestCase {
    static let fixture = """
        <opnsense>
        <revision><time>123.123</time></revision>
        <system><user><password>omit-me</password></user><backupcount>10</backupcount></system>
        <schedules><schedule><name>weekday</name></schedule></schedules>
        <ifgroups><ifgroupentry><ifname>staff</ifname><sequence>2</sequence></ifgroupentry></ifgroups>
        <interfaces><staff><type>group</type></staff></interfaces>
        <nat><rule><associated-rule-id>nat_old</associated-rule-id><target>example</target></rule></nat>
        <filter>
        <rule uuid="\(Demo.uuid(1))">
        <interface>lan</interface><type>pass</type><ipprotocol>inet</ipprotocol>
        <source><network>lan</network></source><destination><any>1</any></destination>
        <descr><![CDATA[Some & text]]></descr><updated><username>omit-me</username></updated>
        </rule>
        <rule uuid="\(Demo.uuid(2))"><type>block</type><interface>staff</interface><disabled>1</disabled>
        <source><any>1</any></source><destination><address>192.0.2.8</address><not>1</not></destination>
        <associated-rule-id>nat_old</associated-rule-id></rule>
        </filter><OPNsense><Firewall><Filter version="1"><rules/></Filter></Firewall></OPNsense>
        </opnsense>
        """
    func testReadProjection() throws {
        let s = try RuleSnapshot.parse(Data(Self.fixture.utf8))
        XCTAssertEqual(s.revision, "123.123")
        XCTAssertEqual(s.legacy.count, 2)
        XCTAssertEqual(s.native.count, 0)
        XCTAssertTrue(s.hasFilter)
        XCTAssertEqual(s.retention, 10)
        XCTAssertEqual(s.schedules, ["weekday"])
        XCTAssertEqual(s.legacy.first?["source.network"], "lan")
        XCTAssertEqual(s.legacy.first?["descr"], "Some & text")
        XCTAssertFalse(String(describing: s).contains("omit-me"))
        XCTAssertEqual(LegacyMapping.natMatches(s.legacy[1], snapshot: s).count, 1)
        XCTAssertEqual(LegacyMapping.priorities(s.legacy[1], snapshot: s).before, 300002)
        XCTAssertEqual(LegacyMapping.priorities(s.legacy[1], snapshot: s).after, 300002)
        let modified = Self.fixture.replacingOccurrences(of: "123.123", with: "234.4").replacingOccurrences(
            of: "Some & text", with: "Changed")
        XCTAssertEqual(try RuleSnapshot.parse(Data(modified.utf8)).unrelatedDigest, s.unrelatedDigest)
        let other = modified.replacingOccurrences(of: "omit-me", with: "changed")
        XCTAssertNotEqual(try RuleSnapshot.parse(Data(other.utf8)).unrelatedDigest, s.unrelatedDigest)
    }
    func testRejectsUntrustedBackup() throws {
        for xml in [
            "<root/>", "<opnsense/>", "<opnsense><revision><time>1</time></revision>",
            "<!DOCTYPE opnsense SYSTEM 'file:///invalid'>" + Self.fixture,
        ] {
            XCTAssertThrowsError(try RuleSnapshot.parse(Data(xml.utf8)))
        }
        XCTAssertEqual(
            HistoryRevision(object: ["id": "config-123.6155.xml", "time": "123.62", "filesize": 500])?.rollbackID,
            "123.6155")
        XCTAssertNil(HistoryRevision(object: ["id": "../config-123.xml", "time": "123", "filesize": 500]))
        XCTAssertNil(HistoryRevision(object: ["id": "config-123.xml", "time": "124", "filesize": 500]))
        XCTAssertNil(HistoryRevision(object: ["id": "config-123.xml", "time": "123", "filesize": Int.max]))
    }
}

extension MigrationTests {
    func testRehearsal() throws {
        let p = Rehearsal.plan
        XCTAssertTrue(p.ready, "\(p.issues) \(p.items.flatMap(\.issues))")
        XCTAssertEqual(p.count, 17)
        XCTAssertEqual(p.active, 12)
        XCTAssertEqual(p.marked, [6])
        XCTAssertEqual(p.scheduled, 2)
        XCTAssertEqual(p.items.filter { $0.priority == 200000 }.count, 5)
        XCTAssertEqual(p.items.filter(\.wasClassifiedAutomatic).count, 3)
        XCTAssertTrue(p.items.allSatisfy { !$0.disabledCopy.isEnabled })
        XCTAssertEqual(p.items.map { $0.fields["description"] }, Rehearsal.legacy.map { $0["descr"] })
        XCTAssertTrue(Rehearsal.installed.allSatisfy { $0.origin == .managed || $0.origin == .automatic })
    }
    func testSavedDefaultClassification() {
        var row: Row = [
            "legacy": "1", "is_automatic": "1", "seq": "2", "ref": "firewall_rules_edit.php?if=lan&id=2",
            "uuid": Demo.uuid(5),
        ]
        XCTAssertEqual(row.origin, .legacy)
        XCTAssertFalse(Resource.rule.editable(row))
        row["associated-rule-id"] = "old"
        XCTAssertEqual(row.origin, .linked)
        row["seq"] = "3"
        XCTAssertEqual(row.origin, .automatic)
    }
    func testEncryptedCopy() throws {
        let plain = Data(Self.fixture.utf8)
        let password = "Synthetic recovery passphrase"
        let sealed = try RecoveryCopy.seal(plain, password: password)
        XCTAssertEqual(try RecoveryCopy.open(sealed, password: password), plain)
        XCTAssertNil(sealed.range(of: Data("omit-me".utf8)))
        XCTAssertThrowsError(try RecoveryCopy.open(sealed, password: "invalid"))
        var modified = sealed
        modified[modified.count - 1] ^= 1
        XCTAssertThrowsError(try RecoveryCopy.open(modified, password: password))
        XCTAssertThrowsError(try RecoveryCopy.seal(plain, password: "short"))
        XCTAssertThrowsError(try RecoveryCopy.open(Data(), password: password))
    }
}
