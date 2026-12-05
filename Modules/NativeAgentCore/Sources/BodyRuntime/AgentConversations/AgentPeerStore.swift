import ProviderRouting
import Darwin
import Dispatch
import Foundation
import SenseCore
import MindCore
import NativeAgentShared
import NativeAgentCore
import PersistenceCore
import Synchronization
// Blueprint: | `AgentPeerStore.swift` | Checked contact persistence, saved route edits and Table or Trust switches. |

public struct AgentPeerStore: Sendable {
    struct TrustDidChange: NotificationCenter.AsyncMessage {
        typealias Subject = NSURL
        let fileURL: URL?
    }
    public static let maximumContacts = 128
    public static let maximumNameLength = 120
    public static let maximumEndpointLength = 2048
    public static let maximumConfigurationBytes = 1_048_576
    public let fileURL: URL
    var dataRoot: URL { fileURL.deletingLastPathComponent().deletingLastPathComponent() }

    public init(dataRoot: URL) {
        fileURL = dataRoot.appendingPathComponent("agents/peers.json")
    }

    public func list() throws -> [AgentPeerContact] {
        try prepareDirectory()
        return try CredentialFileLock.withLock(fileURL) { try read() }
    }

    public func references(named name: String) throws -> Set<String> {
        Set(try list().filter {
            name.caseInsensitiveCompare("peer:" + $0.id) == .orderedSame || $0.id == name.lowercased()
                || $0.name.caseInsensitiveCompare(name) == .orderedSame
                || ($0.handles ?? []).contains { $0.caseInsensitiveCompare(name) == .orderedSame }
        }.map { peer in peer.handles?.first { $0.caseInsensitiveCompare(name) == .orderedSame } ?? "peer:" + peer.id })
    }

    package func contactSummaries(turn: Turn?) throws -> [String] {
        let start = DispatchTime.now().uptimeNanoseconds
        let peers = try read()
        let health = try AgentContactHealth.read(dataRoot: dataRoot, peers: peers)
        let credentials = AgentPeerCredentials.credentialReads(peers)
        let summaries = peers.map { peer in
            let notes = (AgentContactHealth.checkIn(peer) == nil ? ""
                : "; messages wait for their next check-in, so sending does not interrupt them")
                + (peer.readsDesk == true || peer.atTable ? "; at the table: reads the Desk and its pieces"
                    + (peer.elevationAllowed ? ", puts signed notes and marks on the table and crosses things off" : ", asks the agent for changes") : "")
                + (peer.lastRead.map { "; last " + $0.words(desk: "your Desk") } ?? "")
            let observed = health["peer:" + peer.id]
            let available: Bool
            switch AgentPeerCredentials.availability(peer, reads: credentials) {
            case .success(let value): available = value
            case .failure(let failure):
                return """
                    \(peer.name) (reachability: unavailable; credential error: \(failure.localizedDescription); trusted: \
                    \(peer.elevationAllowed ? "on" : "off")\(notes))
                    """
            }
            let unavailable = peer.grokSetup == "disconnected" || peer.unavailableAt != nil
                || !available
            let reachability = unavailable ? "unavailable"
                : observed?.word?.lowercased() ?? "not checked"
            return "\(peer.name) (reachability: \(reachability); trusted: \(peer.elevationAllowed ? "on" : "off")\(notes))"
        }.sorted()
        TurnTraceBus.fireFromContext(kind: "context.contacts.summary", payload: .object([
            "elapsedMs": .int(Int64((DispatchTime.now().uptimeNanoseconds &- start) / 1_000_000)),
            "contactCount": .int(Int64(peers.count)), "credentialReads": .int(Int64(credentials.count))
        ]), turn: turn)
        return summaries
    }

    public func rename(_ agent: String, name: String) throws -> JSONValue {
        try prepareDirectory()
        return try CredentialFileLock.withLock(fileURL) {
            var peers = try read()
            let owners = Set(peers.filter {
                "peer:" + $0.id == agent || $0.name.caseInsensitiveCompare(agent) == .orderedSame
                    || ($0.handles ?? []).contains { $0.caseInsensitiveCompare(agent) == .orderedSame }
            }.map { peer in peers.first { $0.id == peer.who }?.id ?? peer.id })
            guard owners.count == 1, let index = peers.firstIndex(where: { owners.contains($0.id) }) else {
                throw ToolFailureError("Choose one saved agent from agent.contacts to rename.", argumentPath: "agent", effects: .none)
            }
            peers[index].name = name
            try Self.validate(peers[index])
            try write(peers)
            return .object(["status": .string("renamed"), "agent": .string("peer:" + peers[index].id), "name": .string(name)])
        }
    }

    @discardableResult public func upsert(_ contact: AgentPeerContact, resetProof: Bool = false) throws -> AgentPeerContact {
        try Self.validate(contact)
        try prepareDirectory()
        return try CredentialFileLock.withLock(fileURL) {
            var peers = try read()
            // Only setElevation and setReadsDesk may change the user’s levers, and only recordProof may stamp traffic evidence. Configure cannot grant,
            // erase grants or manufacture proof; explicit reconnect retires prior consent proof under the same lock.
            var merged = contact
            if let index = peers.firstIndex(where: { $0.id == contact.id }) {
                // A key belongs to the route it was minted for. Changing a workspace or endpoint requires a new contact and key.
                if peers[index].credentialKey != nil,
                   (!Self.sameRoute(peers[index], contact) || peers[index].credentialKey != contact.credentialKey) {
                    throw AgentPeerStoreError.invalidContact.failure(file: fileURL)
                }
                merged.allowElevation = peers[index].allowElevation
                merged.readsDesk = peers[index].readsDesk
                merged.lastRead = peers[index].lastRead
                merged.ability = peers[index].ability
                merged.provenInboundAt = resetProof ? nil : peers[index].provenInboundAt
                merged.provenOutboundAt = resetProof ? nil : peers[index].provenOutboundAt
                merged.roundTripProof = resetProof ? nil : peers[index].roundTripProof
                merged.mcpReturnProof = resetProof ? nil : peers[index].mcpReturnProof
                merged.connectionProbe = resetProof ? nil : peers[index].connectionProbe
                merged.unavailableAt = resetProof ? nil : peers[index].unavailableAt
                merged.unavailableStep = resetProof ? nil : peers[index].unavailableStep
                peers[index] = merged
            } else {
                merged.allowElevation = nil
                merged.readsDesk = nil
                merged.lastRead = nil
                merged.ability = nil
                merged.provenInboundAt = nil
                merged.provenOutboundAt = nil
                merged.roundTripProof = nil
                merged.mcpReturnProof = nil
                merged.connectionProbe = nil
                merged.unavailableAt = nil
                guard peers.count < Self.maximumContacts else { throw AgentPeerStoreError.tooManyContacts.failure(file: fileURL) }
                peers.append(merged)
            }
            try write(peers)
            return merged
        }
    }

    /// Serialize setup and credential effects with removal so stale cards cannot recreate contacts.
    @discardableResult public func updateGrok(_ id: String, allowDisconnected: Bool = false,
                                             _ edit: (inout AgentPeerContact) throws -> Void) throws -> AgentPeerContact {
        try prepareDirectory()
        return try CredentialFileLock.withLock(fileURL) {
            var peers = try read()
            guard let index = peers.firstIndex(where: { $0.id == id && $0.transport == .grokBot }),
                  allowDisconnected || peers[index].grokSetup != "disconnected" else { throw AgentPeerStoreError.invalidContact.failure(file: fileURL) }
            try edit(&peers[index])
            try Self.validate(peers[index])
            try write(peers)
            return peers[index]
        }
    }

    /// Only Trust Center may write user-granted elevation; chat tools cannot reach this writer.
    @discardableResult public func setElevation(peerID: String, allowed: Bool) throws -> AgentPeerContact? {
        try prepareDirectory()
        return try CredentialFileLock.withLock(fileURL) {
            var peers = try read()
            guard let index = peers.firstIndex(where: { $0.id == peerID }) else { return nil }
            if allowed, let failure = peers[index].elevationUnavailable(peers: peers) { throw failure }
            peers[index].allowElevation = allowed ? true : nil
            try write(peers)
            return peers[index]
        }
    }

    /// The user's table lever: only the contact's lower-only setting reaches this writer, so the agent takes a contact away from the table and
    /// bringing one asks the user. Off removes the last read with the lever.
    @discardableResult public func setReadsDesk(peerID: String, on: Bool) throws -> AgentPeerContact? {
        try prepareDirectory()
        return try CredentialFileLock.withLock(fileURL) {
            var peers = try read()
            guard let index = peers.firstIndex(where: { $0.id == peerID }) else { return nil }
            peers[index].readsDesk = on ? true : nil
            if !on { peers[index].lastRead = nil }
            try write(peers)
            return peers[index]
        }
    }

    /// Records a read under the store lock, only while the contact may still make it: a read of the standing table (`table`) by any contact
    /// with a table door, any other Desk read by one still at the table. False means it no longer may (or the contact is gone), so the
    /// read's words must not go back.
    public func recordTableRead(peerID: String, _ entry: AgentTableRead, table: Bool = false) throws -> Bool {
        try prepareDirectory()
        return try CredentialFileLock.withLock(fileURL) {
            var peers = try read()
            guard let index = peers.firstIndex(where: { $0.id == peerID }), table ? peers[index].canReadTable : peers[index].atTable else {
                return false
            }
            peers[index].lastRead = entry
            try write(peers)
            return true
        }
    }

    /// A trusted contact's change to the table lands only inside this lock, after the lever and the grant are read again here: `apply` is the
    /// table's own write. Nil when the contact is no longer at the table; nothing was written then.
    public func recordTableWrite(peerID: String, _ entry: AgentTableRead,
                                 apply: () throws -> JSONValue) throws -> JSONValue? {
        try prepareDirectory()
        return try CredentialFileLock.withLock(fileURL) {
            var peers = try read()
            guard let index = peers.firstIndex(where: { $0.id == peerID }), peers[index].atTable else { return nil }
            guard peers[index].elevationAllowed else {
                throw ToolFailureError("Only a contact the user trusts changes the table. Ask the agent with agent_message.",
                    effects: .none, code: "not_trusted")
            }
            let result = try apply()
            if result.objectValue?["effects"] == .string("occurred") {
                peers[index].lastRead = entry
                try write(peers)
            }
            return result
        }
    }

    public func route(peerID: String, ability: String?) throws -> AgentPeerContact? {
        try prepareDirectory()
        return try CredentialFileLock.withLock(fileURL) {
            var peers = try read()
            guard let index = peers.firstIndex(where: { $0.id == peerID }) else { return nil }
            peers[index].ability = ability
            try write(peers)
            return peers[index]
        }
    }

    /// Reapproval holds the store lock so concurrent disconnect cannot restore a removed contact.

    @discardableResult public func insertDiscovered(_ contact: AgentPeerContact) throws -> AgentPeerContact {
        try Self.validate(contact)
        try prepareDirectory()
        return try CredentialFileLock.withLock(fileURL) {
            var peers = try read()
            let matches = peers.filter { Self.sameRoute($0, contact) }
            guard matches.count <= 1 else { throw AgentPeerStoreError.invalidConfiguration.failure(file: fileURL) }
            if let existing = matches.first { return existing }
            guard !peers.contains(where: { $0.id == contact.id }) else { throw AgentPeerStoreError.invalidContact.failure(file: fileURL) }
            guard peers.count < Self.maximumContacts else { throw AgentPeerStoreError.tooManyContacts.failure(file: fileURL) }
            var fresh = contact
            fresh.allowElevation = nil
            fresh.readsDesk = nil
            fresh.lastRead = nil
            fresh.provenInboundAt = nil
            fresh.provenOutboundAt = nil
            fresh.roundTripProof = nil
            fresh.mcpReturnProof = nil
            fresh.connectionProbe = nil
            fresh.unavailableAt = nil
            peers.append(fresh)
            try write(peers)
            return fresh
        }
    }

    public static func sameRoute(_ lhs: AgentPeerContact, _ rhs: AgentPeerContact) -> Bool {
        lhs.endpoint == rhs.endpoint && lhs.transport == rhs.transport &&
            (lhs.transport != .desktop || lhs.conversationLabel == rhs.conversationLabel) &&
            (lhs.transport != .mcpHost || lhs.hostWorkspace == rhs.hostWorkspace)
    }

    public static func hostRowID(_ endpoint: URL) -> String? {
        hostRowID(endpoint, readRecipes: AgentRecipeStore.snapshot())
    }

    public static func hostRowID(_ endpoint: URL, recipes: AgentRecipeStore.Snapshot) -> String? {
        hostRowID(endpoint, readRecipes: recipes)
    }

    private static func hostRowID(_ endpoint: URL, readRecipes: @autoclosure () -> AgentRecipeStore.Snapshot) -> String? {
        if let bundle = desktopBundleID(endpoint) {
            return readRecipes().hosts.first { $0.route == .desktopChat && $0.bundleIDs.contains(bundle) }?.id
        }
        guard let host = endpoint.host, ["mcp://" + host, "acp://" + host, "grok://" + host].contains(endpoint.absoluteString) else { return nil }
        return readRecipes().hostsByID[host] != nil ? host : nil
    }

    public static func desktopBundleID(_ endpoint: URL) -> String? {
        guard let host = endpoint.host, endpoint.absoluteString == "app://" + host,
              host.utf8.count <= 255 else { return nil }
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count >= 2, parts.allSatisfy({ part in
            !part.isEmpty && part.utf8.allSatisfy { (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 }
        }) else { return nil }
        return host
    }

    @discardableResult public func remove(_ id: String) throws -> Bool {
        guard Self.validID(id) else { throw AgentPeerStoreError.invalidContact.failure(file: fileURL) }
        try prepareDirectory()
        return try CredentialFileLock.withLock(fileURL) {
            var peers = try read()
            guard let index = peers.firstIndex(where: { $0.id == id }) else { return false }
            peers.remove(at: index)
            try write(peers)
            return true
        }
    }

    public static func validate(_ contact: AgentPeerContact, hosts: [AgentHostRow] = AgentHostDirectory.rows) throws {
        guard validID(contact.id), !contact.name.isEmpty,
              contact.name.count <= maximumNameLength,
              contact.name.utf8.count <= maximumNameLength * 4,
              contact.name == contact.name.trimmingCharacters(in: .whitespacesAndNewlines),
              !contact.name.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
        else { throw AgentPeerStoreError.invalidContact.failure() }
        if contact.transport == .desktop || contact.transport == .desktopChat {
            guard desktopBundleID(contact.endpoint) != nil else { throw AgentPeerStoreError.invalidEndpoint.failure() }
            guard contact.credentialKey == nil else { throw AgentPeerStoreError.invalidCredentialReference.failure() }
            if let label = contact.conversationLabel {
                guard !label.isEmpty, label.utf8.count <= 480,
                      label == label.trimmingCharacters(in: .whitespacesAndNewlines),
                      !label.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
                    throw AgentPeerStoreError.invalidContact.failure()
                }
            }
            return
        }
        if contact.transport == .grokBot {
            guard contact.endpoint.absoluteString == "grok://grok-bot",
                  contact.credentialKey == AgentPeerContact.credentialKey(for: contact.id),
                  ["creating", "secure-paste", "set up", "disconnected"].contains(contact.grokSetup ?? "") else {
                throw AgentPeerStoreError.invalidContact.failure()
            }
            if let label = contact.conversationLabel {
                guard !label.isEmpty, label.utf8.count <= 480,
                      label == label.trimmingCharacters(in: .whitespacesAndNewlines),
                      !label.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
                    throw AgentPeerStoreError.invalidContact.failure()
                }
            }
            return
        }
        guard contact.conversationLabel == nil else { throw AgentPeerStoreError.invalidContact.failure() }
        if contact.transport == .mcpHost || contact.transport == .acp {
            // Endpoint text is identity only, never a dialled address; the owned key resolves inbound requests.
            let scheme = contact.transport == .acp ? "acp" : "mcp"
            guard let host = contact.endpoint.host, !host.isEmpty,
                  contact.endpoint.absoluteString == scheme + "://" + host,
                  contact.endpoint.absoluteString.utf8.count <= maximumEndpointLength,
                  host.utf8.allSatisfy({ (97...122).contains($0) || (48...57).contains($0) || $0 == 45 })
            else { throw AgentPeerStoreError.invalidEndpoint.failure() }
            let row = hosts.first { $0.id == host }
            guard let row, contact.transport != .acp || row.acp != nil else { throw AgentPeerStoreError.invalidEndpoint.failure() }
            if row.requiresWorkspace {
                guard let folder = contact.hostWorkspace, folder.hasPrefix("/"),
                      !folder.contains("\0"), folder.utf8.count <= 4096 else { throw AgentPeerStoreError.invalidEndpoint.failure() }
            } else if contact.hostWorkspace != nil { throw AgentPeerStoreError.invalidEndpoint.failure() }
            if let key = contact.credentialKey, key != AgentPeerContact.credentialKey(for: contact.id) {
                throw AgentPeerStoreError.invalidCredentialReference.failure()
            }
            return
        }
        guard contact.endpoint.absoluteString.utf8.count <= maximumEndpointLength,
              let parts = URLComponents(url: contact.endpoint, resolvingAgainstBaseURL: false),
              let host = parts.host?.lowercased(), !host.isEmpty,
              parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil,
              parts.port.map({ (1...65535).contains($0) }) ?? true,
              parts.scheme?.lowercased() == "https" ||
                (parts.scheme?.lowercased() == "http" && ["localhost", "127.0.0.1", "[::1]", "::1"].contains(host))
        else { throw AgentPeerStoreError.invalidEndpoint.failure() }
        if let key = contact.credentialKey, key != AgentPeerContact.credentialKey(for: contact.id) {
            throw AgentPeerStoreError.invalidCredentialReference.failure()
        }
    }

    static func validID(_ id: String) -> Bool {
        UUID(uuidString: id)?.uuidString.lowercased() == id
    }

    func prepareDirectory() throws {
        let directory = fileURL.deletingLastPathComponent()
        var info = stat()
        if unsafe lstat(directory.path, &info) == 0 {
            guard info.st_mode & S_IFMT == S_IFDIR else { throw AgentPeerStoreError.unreadableConfiguration.failure(file: fileURL) }
        } else {
            guard errno == ENOENT else { throw AgentPeerStoreError.unreadableConfiguration.failure(file: fileURL) }
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
        }
        guard chmod(directory.path, 0o700) == 0 else { throw AgentPeerStoreError.unreadableConfiguration.failure(file: fileURL) }
    }

    func read() throws -> [AgentPeerContact] {
        let fd = unsafe Darwin.open(fileURL.path, O_RDONLY | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW)
        if fd < 0 {
            if errno == ENOENT { return [] }
            throw AgentPeerStoreError.unreadableConfiguration.failure(file: fileURL)
        }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var info = stat()
        guard unsafe fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else {
            throw AgentPeerStoreError.unreadableConfiguration.failure(file: fileURL)
        }
        guard info.st_size <= Self.maximumConfigurationBytes else { throw AgentPeerStoreError.configurationTooLarge.failure(file: fileURL) }
        var data = Data()
        while let chunk = try handle.read(upToCount: min(65536, Self.maximumConfigurationBytes + 1 - data.count)), !chunk.isEmpty {
            data.append(chunk)
            guard data.count <= Self.maximumConfigurationBytes else { throw AgentPeerStoreError.configurationTooLarge.failure(file: fileURL) }
        }
        do {
            let peers = try JSONValue.parse(data).decodedExactly(as: [AgentPeerContact].self)
            guard peers.count <= Self.maximumContacts, Set(peers.map(\.id)).count == peers.count else {
                throw AgentPeerStoreError.invalidConfiguration.failure(file: fileURL)
            }
            let hosts = AgentRecipeStore.snapshot().hosts
            for peer in peers { try Self.validate(peer, hosts: hosts) }
            return peers
        } catch { throw AgentPeerStoreError.invalidConfiguration.failure(file: fileURL) }
    }

    func write(_ peers: [AgentPeerContact]) throws {
        let previous = try read()
        guard peers != previous else { return }
        var peers = peers
        var retired: [String: [RetiredLink]]?
        // Only an identity/link move needs retired contacts; unrelated settings and evidence must remain writable.
        if Dictionary(uniqueKeysWithValues: previous.map { ($0.id, Self.linkKey($0)) })
            != Dictionary(uniqueKeysWithValues: peers.map { ($0.id, Self.linkKey($0)) }) {
            let held = try Self.retiredLinks(fileURL.deletingLastPathComponent().appendingPathComponent("retired-links.json"))
            peers = carryLevers(from: previous, to: peers, retired: held)
            retired = held
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(peers)
        guard data.count <= Self.maximumConfigurationBytes else { throw AgentPeerStoreError.configurationTooLarge.failure(file: fileURL) }
        try SwiftNativePersistenceCore.writeDataAtomicDurable(data, to: fileURL)
        let healthChanged = previous.map { var p = $0; p.lastRead = nil; return p }
            != peers.map { var p = $0; p.lastRead = nil; return p }
        if healthChanged {
            let root = fileURL.deletingLastPathComponent().deletingLastPathComponent()
            Task.detached(priority: .utility) { await AgentContactHealth.shared.refresh(dataRoot: root) }
        }
        if let retired { renameRelinked(from: previous, to: peers, retired: retired) }
        if Self.trustIdentity(peers) != Self.trustIdentity(previous) {
            NotificationCenter.default.post(TrustDidChange(fileURL: fileURL), subject: fileURL as NSURL)
            let locator = fileURL.standardizedFileURL.path
            Task {
                await DerivedStateInvalidationCenter.shared.publish(DerivedSourceChange(
                    namespace: "agent-trust", stableID: "contacts", operation: .changed,
                    canonicalLocator: locator, reason: "contact_trust_changed"))
            }
        }
    }


    private static func trustIdentity(_ peers: [AgentPeerContact]) -> JSONValue {
        .array(peers.sorted { $0.id < $1.id }.map { peer in
            .object(["id": .string(peer.id), "name": .string(peer.name), "who": peer.who.map(JSONValue.string) ?? .null,
                     "handles": .array((peer.handles ?? []).sorted().map(JSONValue.string)),
                     "transport": .string(peer.transport.rawValue), "credentialKey": peer.credentialKey.map(JSONValue.string) ?? .null,
                     "allowed": .bool(peer.elevationAllowed)])
        })
    }
}
