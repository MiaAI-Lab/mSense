import Foundation

/// Checks the 26.1 migration export against independent source data, including
/// disabled rules that the active filter feed never returns.
enum LegacyMapping {
    static let boolean: Set<String> = [
        "log", "allowopts", "nosync", "nopfsync", "disablereplyto", "interfacenot",
    ]
    static let direct: Set<String> = [
        "state-policy", "interface", "icmptype", "gateway", "statetimeout", "max-src-nodes", "max-src-states",
        "max-src-conn", "max", "max-src-conn-rate", "max-src-conn-rates", "overload", "adaptivestart",
        "adaptiveend", "prio", "set-prio", "set-prio-low", "tag", "tagged", "tcpflags1", "tcpflags2", "sched", "tos",
        "shaper1", "shaper2",
    ]
    static let defaults: Row = ["type": "pass", "direction": "in", "ipprotocol": "inet"]
    static let aliases = ["reply-to": "replyto", "category": "categories", "descr": "description"]
    static let icmp6: Row = [
        "unreach": "1", "toobig": "2", "timex": "3", "paramprob": "4", "echoreq": "128", "echorep": "129",
        "listqry": "130", "listenrep": "131", "listendone": "132", "routersol": "133", "routeradv": "134",
        "neighbrsol": "135",
        "neighbradv": "136", "redir": "137", "routrrenum": "138", "niqry": "139", "nirep": "140", "mtraceresp": "200",
        "mtrace": "201",
    ]
    static let extras = ["udp-first", "udp-single", "udp-multiple", "divert-to", "tcpflags_any"]
    static var sourceFields: Set<String> {
        var result = boolean.union(direct).union(defaults.keys).union(aliases.keys).union(extras)
        result.formUnion([
            "@uuid", "disabled", "statetype", "quick", "floating", "protocol", "icmp6-type", "associated-rule-id",
        ])
        for side in ["source", "destination"] {
            for k in ["any", "network", "address", "port", "not"] { result.insert(side + "." + k) }
        }
        return result
    }
    static func phpFlag(_ s: String?) -> Bool { s != nil && s != "" && s != "0" }

    struct Comparison {
        var mismatches: [String] = []
        var unmapped: [String] = []
        var target: Row = [:]
        var originalExport: Row = [:]
    }

    static func compare(_ source: Row, with exported: Row, at index: Int) -> Comparison {
        var result = Comparison()
        var expected: Row = [
            "@uuid": source["@uuid"] ?? "", "enabled": phpFlag(source["disabled"]) ? "0" : "1",
            "sequence": String(1 + index * 10),
            "statetype": source.firstValue("statetype", fallback: "keep").components(separatedBy: " ").first ?? "",
            "protocol": source.firstValue("protocol", fallback: "any") == "any"
                ? "any" : source.firstValue("protocol").uppercased(),
            "quick": (source["quick"] == nil ? !phpFlag(source["floating"]) : phpFlag(source["quick"])) ? "1" : "0",
            "action": source["type"] ?? "pass", "direction": source.firstValue("direction", fallback: "in"),
            "ipprotocol": source["ipprotocol"] ?? "inet",
        ]
        for k in boolean { expected[k] = phpFlag(source[k]) ? "1" : "0" }
        for k in direct { expected[k] = source[k] ?? "" }
        for (k, to) in aliases { expected[to] = source[k] ?? "" }
        let types = source.firstValue("icmp6-type").csv
        if !types.allSatisfy({ icmp6[$0] != nil }) { result.unmapped.append("icmp6-type") }
        expected["icmp6type"] = types.compactMap { icmp6[$0] }.joined(separator: ",")
        for side in ["source", "destination"] {
            let any = source[side + ".any"] != nil
            let network = source.firstValue(side + ".network")
            let address = source.firstValue(side + ".address")
            if (any ? 1 : 0) + (network.isEmpty ? 0 : 1) + (address.isEmpty ? 0 : 1) != 1 {
                result.unmapped.append(side)
            }
            expected[side + "_net"] = any ? "any" : network.isEmpty ? address : network
            expected[side + "_not"] = source[side + ".not"] != nil ? "1" : "0"
            expected[side + "_port"] = (source[side + ".port"] ?? "").replacingOccurrences(of: "-any", with: "-65535")
                .replacingOccurrences(of: "any-", with: "1-")
        }
        result.originalExport = expected
        result.mismatches = Set(exported.keys).union(expected.keys).filter {
            expected[$0] != exported[$0]
        }.sorted()
        result.target = expected.filter { $0.key != "@uuid" }
        for field in extras where !(source[field] ?? "").isEmpty {
            result.target[field] = field == "tcpflags_any" ? (phpFlag(source[field]) ? "1" : "0") : source[field]
        }
        for (k, v) in source where !sourceFields.contains(k) && !v.isEmpty { result.unmapped.append(k) }
        if ![
            "keep", "keep state", "none", "sloppy", "sloppy state", "modulate", "modulate state", "synproxy",
            "synproxy state",
        ].contains(source.firstValue("statetype", fallback: "keep")) {
            result.unmapped.append("statetype")
        }
        if source["floating"] != nil && !phpFlag(source["floating"]) { result.unmapped.append("floating") }
        return result
    }

    static func export(_ row: Row, at index: Int) -> Row {
        compare(row, with: [:], at: index).originalExport
    }
    static func priorities(_ row: Row, snapshot: RuleSnapshot) -> (before: Int, after: Int) {
        let interfaces = row.firstValue("interface").csv
        let id = interfaces.first ?? ""
        let group = snapshot.groups[id].map { 300000 + $0 }
        let was = row["floating"] != nil ? 200000 : group ?? 400000
        let now =
            interfaces.count != 1 || phpFlag(row["interfacenot"])
            ? 200000
            : snapshot.groupInterfaces.contains(id) ? (group ?? 300000) : 400000
        return (was, now)
    }

    static func natMatches(_ source: Row, snapshot: RuleSnapshot) -> [Row] {
        let ref = source.firstValue("associated-rule-id")
        guard !ref.isEmpty else { return [] }
        return snapshot.forwards.filter { $0["associated-rule-id"] == ref || $0["@uuid"] == ref }
    }
}

extension Dictionary where Key == String, Value == String {
    /// The rule generator always includes a config index in the reference. A
    /// missing update timestamp alone can also describe a saved default rule.
    var legacyIndex: Int? {
        guard flag("legacy"), let ref = self["ref"], ref.hasPrefix("firewall_rules_edit.php?if="),
            let index = self["seq"], index.numeric, ref.hasSuffix("&id=" + index)
        else { return nil }
        return Int(index)
    }
}
