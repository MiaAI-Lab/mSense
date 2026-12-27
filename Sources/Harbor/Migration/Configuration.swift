import CryptoKit
import Foundation

/// A projection of a configuration revision. No raw XML, other configuration
/// branches, secret values, user names or descriptions of revisions are stored.
struct RuleSnapshot: Sendable {
    var revision = ""
    var legacy: [Row] = []
    var native: [Row] = []
    var forwards: [Row] = []
    var groups: [String: Int] = [:]
    var groupInterfaces: Set<String> = []
    var schedules: Set<String> = []
    var hasFilter = false
    var retention: Int = 100
    var unrelatedDigest = ""
    var hasSync = false

    static let limit = 32_000_000
    static func parse(_ data: Data) throws -> Self {
        guard !data.isEmpty, data.count <= limit, data.range(of: Data("<!DOCTYPE".utf8)) == nil,
            data.range(of: Data("<!ENTITY".utf8)) == nil, !data.contains(0)
        else { throw Problem("Expected an uncompressed OPNsense configuration with no XML entities.") }
        let delegate = SnapshotReader()
        let parser = XMLParser(data: data)
        parser.shouldResolveExternalEntities = false
        parser.externalEntityResolvingPolicy = .never
        parser.delegate = delegate
        guard parser.parse(), parser.parserError == nil, delegate.path.isEmpty, delegate.valid,
            PolicyClient.validRevision(delegate.value.revision)
        else { throw Problem("The configuration revision could not be verified. No import was attempted.") }
        delegate.value.unrelatedDigest = Data(delegate.rest.finalize()).base64EncodedString()
        return delegate.value
    }
}

/// Only read the fields used to reconstruct filter behavior. Hash other subtrees
/// in transit so concurrent changes invalidate a migration without retaining them.
private final class SnapshotReader: NSObject, XMLParserDelegate {
    var value = RuleSnapshot()
    var path: [String] = []
    var valid = true
    var rest = SHA256()
    private let legacy = "opnsense/filter/rule"
    private let forward = "opnsense/nat/rule"
    private let group = "opnsense/ifgroups/ifgroupentry"
    private let native = "opnsense/OPNsense/Firewall/Filter/rules/rule"
    private let revision = "opnsense/revision"
    private var current = ""
    private var branch = ""
    private var record: Row = [:]
    private var depth = 0
    private var text = ""
    private var collecting = false
    private var excluded = 0
    private var child: [Bool] = []

    func parser(
        _ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
        qualifiedName qName: String?, attributes attrs: [String: String] = [:]
    ) {
        if path.count >= 80 || (path.isEmpty && name != "opnsense") {
            valid = false
            parser.abortParsing()
            return
        }
        if !child.isEmpty { child[child.count - 1] = true }
        child.append(false)
        path.append(name)
        current = path.joined(separator: "/")
        if current == "opnsense/OPNsense/Firewall/Filter" { value.hasFilter = true }
        if [legacy, native, forward, group].contains(current) {
            branch = current
            depth = path.count
            record = [:]
            if let id = attrs["uuid"] { record["@uuid"] = id }
        }
        if [legacy, native, revision].contains(current) { excluded = path.count }
        if excluded == 0 {
            rest.update(data: Data(("<" + name + "\0").utf8))
            for k in attrs.keys.sorted() {
                rest.update(data: Data((k + "\0" + (attrs[k] ?? "") + "\0").utf8))
            }
        }
        let leaf = path.last ?? ""
        collecting =
            (!branch.isEmpty && JSONFields.visible(leaf)
                && !path.dropFirst(depth).contains(where: {
                    ["created", "updated"].contains($0) || !JSONFields.visible($0)
                }))
            || [
                "opnsense/revision/time", "opnsense/system/backupcount", "opnsense/schedules/schedule/name",
                "opnsense/hasync/synchronizetoip", "opnsense/hasync/synchronizepeerip",
            ].contains(current)
            || (path.count == 4 && path[1] == "interfaces" && name == "type")
        text = ""
    }
    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if collecting { text += string }
        if excluded == 0 && !string.clean.isEmpty { rest.update(data: Data(string.utf8)) }
    }
    func parser(_ parser: XMLParser, foundCDATA data: Data) {
        guard let s = String(data: data, encoding: .utf8) else {
            valid = false
            parser.abortParsing()
            return
        }
        self.parser(parser, foundCharacters: s)
    }
    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName qName: String?) {
        guard !path.isEmpty, let hasChildren = child.popLast() else {
            valid = false
            parser.abortParsing()
            return
        }
        if excluded == 0 { rest.update(data: Data(("\0/" + name + "\0").utf8)) }
        if excluded == path.count { excluded = 0 }
        if current == branch && !branch.isEmpty {
            switch branch {
            case legacy: value.legacy.append(record)
            case native: value.native.append(record)
            case forward: value.forwards.append(record)
            case group:
                if let id = record["ifname"], !id.isEmpty { value.groups[id] = Int(record["sequence"] ?? "") ?? 0 }
            default: break
            }
            branch = ""
            record = [:]
        } else if collecting && !hasChildren {
            if !branch.isEmpty {
                let key = path.dropFirst(depth).joined(separator: ".")
                if record[key] != nil { valid = false }
                record[key] = text
            } else if current == "opnsense/revision/time" {
                value.revision = text
            } else if current == "opnsense/system/backupcount" {
                value.retention = Int(text) ?? 0
            } else if current == "opnsense/schedules/schedule/name" {
                value.schedules.insert(text)
            } else if path.count == 4 && path[1] == "interfaces" && text == "group" {
                value.groupInterfaces.insert(path[2])
            } else if current.hasPrefix("opnsense/hasync/") && !text.isEmpty {
                value.hasSync = true
            }
        }
        text = ""
        collecting = false
        path.removeLast()
        current = path.joined(separator: "/")
    }
}

struct HistoryRevision: Equatable, Sendable {
    let id: String
    let time: String
    let bytes: Int
    /// Filter::rollback resolves the backup by filename. On 26.1 the XML
    /// revision time may have been rounded independently to hundredths.
    var rollbackID: String { String(id.dropFirst(7).dropLast(4)) }

    init?(object: Object) {
        guard let id = object["id"] as? String, let time = JSONFields.text(object["time"]),
            PolicyClient.validRevision(time), id.hasPrefix("config-"), id.hasSuffix(".xml"),
            id.utf8.allSatisfy({ $0 < 128 }),
            PolicyClient.validRevision(String(id.dropFirst(7).dropLast(4))),
            let fileTime = Double(String(id.dropFirst(7).dropLast(4))), let stamp = Double(time),
            abs(fileTime - stamp) < 0.1,
            let bytes = Int(JSONFields.text(object["filesize"]) ?? ""), (1...RuleSnapshot.limit).contains(bytes)
        else { return nil }
        self.id = id
        self.time = time
        self.bytes = bytes
    }

    static func latest(_ client: PolicyClient) async throws -> Self {
        let result = try await client.get("core/backup/backups/this")
        guard let objects = result["items"] as? [Object], let first = objects.first,
            let latest = Self(object: first)
        else { throw Problem("No verifiable configuration history. Check backup retention and API privileges.") }
        return latest
    }

    func read(_ client: PolicyClient) async throws -> (snapshot: RuleSnapshot, data: Data) {
        let data = try await client.send("core/backup/download/this/" + id, nil)
        guard bytes == data.count else { throw Problem("The configuration download was incomplete.") }
        let snapshot = try RuleSnapshot.parse(data)
        guard snapshot.revision == time else { throw Problem("The downloaded backup is from a different revision.") }
        return (snapshot, data)
    }
}
