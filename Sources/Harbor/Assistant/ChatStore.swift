import CryptoKit
import Foundation

/// One conversation with the assistant, as it is kept on this device.
struct Conversation: Identifiable, Codable {
    var id = UUID()
    var date = Date()
    var messages: [AIMessage] = []
    /// The first question names it.
    var title: String { messages.first { $0.role == .person }?.text ?? "Conversation" }
}

/// Conversations on disk, one file each and one folder per firewall. They hold names and addresses from
/// the network, so they never leave the device, not even in a backup.
struct ChatStore {
    static let root = URL.applicationSupportDirectory.appending(path: "Harbor/Conversations", directoryHint: .isDirectory)
    static let limit = 100
    let folder: URL
    init(_ place: String, in root: URL = Self.root) {
        let name = SHA256.hash(data: Data(place.lowercased().utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
        folder = root.appending(path: name, directoryHint: .isDirectory)
    }
    private func file(_ id: UUID) -> URL { folder.appending(path: id.uuidString + ".json") }

    /// Newest first. A file that can't be read doesn't take the others with it.
    func load() -> [Conversation] {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "json" }.compactMap {
            guard let data = try? Data(contentsOf: $0) else { return nil }
            return try? JSONDecoder().decode(Conversation.self, from: data)
        }.sorted { $0.date > $1.date }
    }
    func save(_ item: Conversation) {
        do {
            try FileManager.default.createDirectory(
                at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            var place = folder
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? place.setResourceValues(values)
            try JSONEncoder().encode(item).write(to: file(item.id), options: .atomic)
        } catch {
            // The conversation goes on without being kept.
        }
    }
    func delete(_ id: UUID) { try? FileManager.default.removeItem(at: file(id)) }
    func erase() { try? FileManager.default.removeItem(at: folder) }

    /// The conversation that was open last.
    private var key: String { "aiConversation." + folder.lastPathComponent }
    var last: UUID? { UserDefaults.standard.string(forKey: key).flatMap(UUID.init) }
    func remember(_ id: UUID?) { UserDefaults.standard.set(id?.uuidString, forKey: key) }
}
