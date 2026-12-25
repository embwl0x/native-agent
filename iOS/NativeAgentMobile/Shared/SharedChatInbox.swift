import Foundation
import NativeAgentShared
// Blueprint: | `SharedChatInbox.swift` | What the user shared, kept until it has gone: what the user typed beside what they shared, the signed message, where it goes and whose pairing it was made for; and what the app tells the share sheet: the open conversation, the agent's name, and whether pictures may say where they were taken |

struct SharedChatItem: Codable, Identifiable, Sendable {
    let id: UUID
    let createdAt: Date
    let text: String
    var handed: String? = nil
    let attachments: [MultimodalAttachment]
    var pairingFingerprint: String? = nil
    var place: SharedChatPlace? = nil
    var message: BridgeMessage? = nil

    var files: [MultimodalAttachment] { message?.attachments ?? attachments }

    func signed(_ message: BridgeMessage) -> SharedChatItem {
        SharedChatItem(id: id, createdAt: createdAt, text: text, handed: handed, attachments: [], pairingFingerprint: pairingFingerprint,
                       place: place, message: message)
    }
}

struct SharedChatPlace: Codable, Equatable, Sendable {
    let sessionID: String
    let title: String
    let pairing: String
    var metadata: [String: String]? = nil
}

enum SharedChatInbox {
    static let maxItems = 4
    static let maxTextBytes = 64 * 1024
    static let identityNameKey = "nativeagent.lastAgentName"
    static let identityPairingKey = "nativeagent.lastAgentName.pairing"
    private static let picturePlaceKey = "nativeagent.sharesPicturePlace"
    static var sharesPicturePlace: Bool {
        get { identityDefaults?.bool(forKey: picturePlaceKey) == true }
        set { identityDefaults?.set(newValue, forKey: picturePlaceKey) }
    }
    private static let placeKey = "nativeagent.openConversation"
    static var openPlace: SharedChatPlace? {
        get {
            guard let place = identityDefaults?.data(forKey: placeKey).flatMap({ try? JSONDecoder().decode(SharedChatPlace.self, from: $0) }),
                  place.pairing == identityDefaults?.string(forKey: identityPairingKey) else { return nil }
            return place
        }
        set { identityDefaults?.set(newValue.flatMap { try? JSONEncoder().encode($0) }, forKey: placeKey) }
    }
    static var identityDefaults: UserDefaults? {
        guard let group = Bundle.main.object(forInfoDictionaryKey: "NativeAgentAppGroupID") as? String else { return nil }
        return UserDefaults(suiteName: group)
    }

    static func container() throws -> URL {
        guard let group = Bundle.main.object(forInfoDictionaryKey: "NativeAgentAppGroupID") as? String,
              let url = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) else {
            throw failure("Shared storage is unavailable. Check NativeAgent's App Group signing.")
        }
        return url
    }

    static func directory() throws -> URL {
        let url = try container().appendingPathComponent("ChatShareInbox", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    static func pendingFiles() throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at: directory(), includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "json" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    static func readPendingItems() throws -> (items: [(URL, SharedChatItem)], errors: [String]) {
        var items: [(URL, SharedChatItem)] = []
        var errors: [String] = []
        for url in try pendingFiles() {
            do { items.append((url, try JSONDecoder().decode(SharedChatItem.self, from: Data(contentsOf: url)))) }
            catch {
                do {
                    try retain(url, in: "Unreadable")
                    errors.append("A shared item could not be read. Its original file was kept in ChatShareInbox/Unreadable: \(url.lastPathComponent)")
                } catch {
                    errors.append("A shared item could not be moved aside and is still waiting: \(url.lastPathComponent) — \(error.localizedDescription)")
                }
            }
        }
        return (items.sorted { $0.1.createdAt < $1.1.createdAt }, errors)
    }

    static func rejectUnbound(_ url: URL) throws -> String {
        try retain(url, in: "Unbound")
        return "This shared item had no saved pairing. Its file is in ChatShareInbox/Unbound. Share it again after connecting this iPhone."
    }

    static func file(_ id: UUID) throws -> URL { try directory().appendingPathComponent(id.uuidString + ".json") }

    static func retireTransferred(_ url: URL) throws {
        do { try FileManager.default.removeItem(at: url) }
        catch let error as CocoaError where error.code == .fileNoSuchFile { return }
    }

    private static func retain(_ url: URL, in folder: String) throws {
        let directory = url.deletingLastPathComponent().appendingPathComponent(folder, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: url, to: directory.appendingPathComponent(UUID().uuidString + "-" + url.lastPathComponent))
    }

    static func save(_ item: SharedChatItem) throws {
        guard try pendingFiles().count < 20 else {
            throw failure("20 things you shared are still waiting to go. Share this once they have.")
        }
        guard (!item.text.isEmpty || item.handed != nil || !item.files.isEmpty),
              item.text.utf8.count + (item.handed?.utf8.count ?? 0) <= maxTextBytes,
              item.files.count <= maxItems,
              item.files.allSatisfy({ $0.byteSize > 0 && $0.byteSize <= ChatAttachmentTypeResolver.fileByteLimit }) else {
            throw failure("This share is too large. Use less text or a smaller file.")
        }
        try write(item)
    }

    static func write(_ item: SharedChatItem) throws {
        let url = try file(item.id)
        try JSONEncoder().encode(item).write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    static func agentName() throws -> String {
        guard identityDefaults?.string(forKey: identityPairingKey) != nil else { return "NativeAgent" }
        return NativeAgentIdentity.displayName(identityDefaults?.string(forKey: identityNameKey))
    }

    static func failure(_ message: String) -> NSError {
        NSError(domain: "NativeAgentShare", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }
}
