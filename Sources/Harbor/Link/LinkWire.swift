import CryptoKit
import Foundation
import Network
import Security

// How an iPhone or iPad talks to mSense on the Mac. One question per connection, over TLS with a key that
// only the two devices know. A key is 256 random bits, and every connection gets fresh session keys on top.

struct LinkKey: Codable, Equatable, Sendable {
    var id: String
    var secret: Data
    static func new(_ kind: String) -> LinkKey {
        LinkKey(id: kind + "-" + UUID().uuidString.prefix(13), secret: SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) })
    }
    /// TLS accepts any known key, so each request also shows which one it holds.
    var proof: Data {
        Data(HMAC<SHA256>.authenticationCode(for: Data(("mSense link " + id).utf8), using: SymmetricKey(data: secret)))
    }
    func matches(_ proof: Data) -> Bool {
        HMAC<SHA256>.isValidAuthenticationCode(
            proof, authenticating: Data(("mSense link " + id).utf8), using: SymmetricKey(data: secret))
    }
}

struct LinkRequest: Codable, Sendable {
    enum Kind: String, Codable { case pair, hello, ask, cancel }
    var kind: Kind
    /// Stays the same when a question is sent again after the connection was lost.
    var id = UUID()
    var from = ""
    var proof = Data()
    /// The name of the device, when pairing.
    var name = ""
    var provider = ""
    var content = ""
}
struct LinkReply: Codable, Sendable {
    var error: String?
    var text = ""
    var name = ""
    var providers: [String] = []
    var hosts: [String] = []
    var port: UInt16 = 0
    /// The key for this device, only as the answer to pairing.
    var key: LinkKey?
    /// The firewall this Mac manages, only as the answer to pairing. Earlier versions leave it out.
    var firewalls: [Profile]?
}

/// What the QR code holds, kept short so it's easy to scan. The key in it works once and only for pairing.
struct LinkCode: Equatable {
    var service: String
    var hosts: [String]
    var port: UInt16
    var key: LinkKey
    static let prefix = "msense-pair:"
    var text: String {
        Self.prefix + [service, String(port), hosts.joined(separator: ","), key.id, key.secret.base64EncodedString()].joined(separator: "|")
    }
    init(service: String, hosts: [String], port: UInt16, key: LinkKey) {
        (self.service, self.hosts, self.port, self.key) = (service, hosts, port, key)
    }
    init(_ text: String) throws {
        let text = text.clean
        let parts = text.dropFirst(Self.prefix.count).components(separatedBy: "|")
        guard text.count < 1000, text.hasPrefix(Self.prefix), parts.count == 5, !parts[0].isEmpty, let port = UInt16(parts[1]),
            !parts[3].isEmpty, let secret = Data(base64Encoded: parts[4]), secret.count == 32
        else { throw Problem("That isn’t a pairing code from mSense. Open Settings in mSense on your Mac and click Pair.") }
        self.init(
            service: parts[0], hosts: parts[2].split(separator: ",").map(String.init), port: port,
            key: LinkKey(id: parts[3], secret: secret))
    }
}

enum Wire {
    static let type = "_msense._tcp"
    static let port: UInt16 = 48631
    static let largest = 8 << 20
    /// The connection broke. The question may still be answered on the Mac.
    struct Lost: Error {}

    static func parameters(_ keys: [LinkKey]) -> NWParameters {
        let tls = NWProtocolTLS.Options()
        let options = tls.securityProtocolOptions
        func raw(_ data: Data) -> dispatch_data_t { data.withUnsafeBytes { DispatchData(bytes: $0) } as dispatch_data_t }
        for key in keys { sec_protocol_options_add_pre_shared_key(options, raw(key.secret), raw(Data(key.id.utf8))) }
        // ECDHE_PSK_WITH_CHACHA20_POLY1305_SHA256
        if let suite = tls_ciphersuite_t(rawValue: 0xCCAC) { sec_protocol_options_append_tls_ciphersuite(options, suite) }
        sec_protocol_options_set_min_tls_protocol_version(options, .TLSv12)
        sec_protocol_options_set_max_tls_protocol_version(options, .TLSv12)
        let tcp = NWProtocolTCP.Options()
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 10
        tcp.keepaliveInterval = 5
        tcp.keepaliveCount = 4
        let all = NWParameters(tls: tls, tcp: tcp)
        all.allowLocalEndpointReuse = true
        return all
    }

    // Each message is its length in four bytes, then JSON.
    static func send(_ message: some Encodable, on link: NWConnection) async throws {
        let body = try JSONEncoder().encode(message)
        guard body.count <= largest else { throw Problem("This question is too large to send.") }
        let head = withUnsafeBytes(of: UInt32(body.count).bigEndian) { Data($0) }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (next: CheckedContinuation<Void, Error>) in
                link.send(content: head + body, completion: .contentProcessed { error in
                    if error == nil { next.resume() } else { next.resume(throwing: Lost()) }
                })
            }
        } onCancel: {
            link.cancel()
        }
    }
    static func receive<T: Decodable>(_ type: T.Type, on link: NWConnection) async throws -> T {
        let head = try await read(4, on: link)
        let size = head.reduce(0) { $0 << 8 | Int($1) }
        guard size > 0, size <= largest else { throw Problem("mSense received an unexpected message.") }
        let body = try await read(size, on: link)
        do { return try JSONDecoder().decode(type, from: body) } catch {
            throw Problem("The two versions of mSense don’t match. Update both.")
        }
    }
    private static func read(_ count: Int, on link: NWConnection) async throws -> Data {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { next in
                link.receive(minimumIncompleteLength: count, maximumLength: count) { data, _, _, _ in
                    if let data, data.count == count { next.resume(returning: data) } else { next.resume(throwing: Lost()) }
                }
            }
        } onCancel: {
            link.cancel()
        }
    }
}

/// A small secret in the Keychain, for this device only.
struct Vault {
    let account: String
    private var query: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "local.harbor.opnsense",
            kSecAttrAccount as String: account,
        ]
    }
    func read<T: Decodable>(_ type: T.Type) -> T? {
        var q = query
        q[kSecReturnData as String] = true
        var value: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &value) == errSecSuccess, let data = value as? Data else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }
    func save(_ value: some Encodable) throws {
        let changes: [String: Any] = [kSecValueData as String: try JSONEncoder().encode(value)]
        var result = SecItemUpdate(query as CFDictionary, changes as CFDictionary)
        if result == errSecItemNotFound {
            var q = query.merging(changes) { _, new in new }
            q[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            result = SecItemAdd(q as CFDictionary, nil)
        }
        guard result == errSecSuccess else { throw Problem("The Keychain could not save the pairing.") }
    }
    func clear() { SecItemDelete(query as CFDictionary) }
}
