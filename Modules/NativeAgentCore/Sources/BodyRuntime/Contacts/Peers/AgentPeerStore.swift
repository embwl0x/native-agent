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
// Blueprint: | `AgentPeerStore.swift` | Checked contact persistence, one held roster that stands only while the contacts file and the recipe files behind it have the stamps they were read at, route edits, Table and Trust switches, and turn summaries using the recipes that validated the contacts |

public struct AgentPeerStore: Sendable {
    struct TrustDidChange: NotificationCenter.AsyncMessage {
        typealias Subject = NSURL
        let fileURL: URL?
    }
    public static let maximumContacts = 128
    public static let maximumNameLength = 120
    public static let maximumEndpointLength = 2048
    public static let maximumConfigurationBytes = 1_048_576
    private struct Held: Sendable {
        let contacts: SnapshotTailOpLog.FileStamp
        let roster: (peers: [AgentPeerContact], recipes: AgentRecipeStore.Snapshot)?
    }
    private struct Kept {
        let reads = LatestRead()
        var held: Held?
    }
    private static let held = Mutex<[String: Kept]>([:])
    public let fileURL: URL
    var dataRoot: URL { fileURL.deletingLastPathComponent().deletingLastPathComponent() }

    public init(dataRoot: URL) {
        fileURL = dataRoot.appendingPathComponent("agents/peers.json")
    }

    public func list() throws -> [AgentPeerContact] {
        try listIfPresent() ?? []
    }

    func listIfPresent() throws -> [AgentPeerContact]? {
        try rosterIfPresent()?.peers
    }

    func rosterIfPresent() throws -> (peers: [AgentPeerContact], recipes: AgentRecipeStore.Snapshot)? {
        let contacts = SnapshotTailOpLog.fileStamp(fileURL)
        if let held = Self.held.withLock({ $0[fileURL.path]?.held }), held.contacts == contacts, held.roster.map({ $0.recipes.reading == AgentRecipeStore.snapshot().reading }) ?? true {
            return held.roster
        }
        let ticket = Self.held.withLock { kept in
            let known = kept[fileURL.path] ?? Kept()
            kept[fileURL.path] = known
            return known.reads.begin()
        }
        defer { Self.held.withLock { $0[fileURL.path]?.reads.retire(ticket) } }
        try prepareDirectory()
        let roster = try CredentialFileLock.withLock(fileURL) { try readIfPresent() }
        if let contacts {
            Self.held.withLock { kept in
                guard let reads = kept[fileURL.path]?.reads else { return }
                reads.publish(ticket) { kept[fileURL.path]?.held = Held(contacts: contacts, roster: roster) }
            }
        }
        return roster
    }

    func contacts(named name: String) throws -> [AgentPeerContact] {
        try list().filter { $0.isCalled(name) }
    }

    public func references(named name: String) throws -> Set<String> {
        Set(try contacts(named: name).map { peer in peer.handles?.first { $0.caseInsensitiveCompare(name) == .orderedSame } ?? "peer:" + peer.id })
    }

    func readingContact(_ name: String, field: String) throws -> String? {
        let key = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !key.isEmpty else { return nil }
        let roster = try list()
        let exact = roster.filter { $0.isCalled(key) }
        let bots = try key.hasPrefix("peer:") ? [] : BotDefinitionStore(dataRoot: dataRoot).list().filter {
            $0.name.lowercased() == key || $0.id.uuidString.lowercased() == key || "bot:" + $0.id.uuidString.lowercased() == key
        }
        var matches = exact
        if matches.isEmpty, bots.isEmpty, !key.contains(":"), key.contains(where: \.isLetter) {
            let word = key.hasPrefix("@") ? String(key.dropFirst()) : key
            let host = AgentHostDirectory.row(named: word)?.id
            matches = roster.filter { peer in
                host != nil && peer.recipeID == host || peer.names.contains { label in
                    let words = label.lowercased().split { !$0.isLetter && !$0.isNumber }
                    return words.first.map(String.init) == word || words.joined() == word
                }
            }
        }
        let peers = matches.map { ($0.name, "peer:" + $0.id) }
        let choices = peers + bots.map { ($0.name, "bot:" + $0.id.uuidString) }
        guard choices.count <= 1 else {
            let names = choices.map { "\($0.0) [\($0.1)]" }.sorted().joined(separator: " or ")
            throw ToolFailureError("Which \(name)? \(names)", argumentPath: field, effects: .none, code: "ambiguous_contact")
        }
        return choices.first?.1
    }

    func names(of sources: [String]) -> [String] {
        let agents = Set(sources.filter { $0.hasPrefix("peer:") })
        guard !agents.isEmpty else { return [] }
        let known = ((try? list()) ?? []).filter { agents.contains("peer:" + $0.id) }.flatMap(\.names)
        let taken = (try? AgentConversationStore(dataRoot: dataRoot).namedLabels(for: agents)) ?? [:]
        return known + taken.values.flatMap(\.self).sorted()
    }

    struct ContactSummary: Sendable {
        let id: String
        let name: String
        let full: String
        let speaking: Bool
        let references: [String]

        func isNamed(in text: String) -> Bool {
            speaking || references.contains { !text.ranges(naming: $0).isEmpty }
        }
    }

    func contactSummaries(turn: Turn) throws -> [ContactSummary] {
        let start = DispatchTime.now().uptimeNanoseconds
        let roster = try rosterIfPresent()
        let peers = roster?.peers ?? []
        var checkIns = Set<String>()
        let health = try AgentContactHealth.read(dataRoot: dataRoot, peers: peers, recipes: roster?.recipes) { _ = checkIns.insert($0) }
        let credentials = AgentPeerCredentials.credentialReads(peers)
        let senders = Set([turn.origin?.agent, turn.envelope?.agent, PeerDataTaint.attestedPeerID(turn: turn).map { "peer:" + $0 }]
            .compactMap { $0 }.map { PeerTrust.principal($0, dataRoot: dataRoot, peers: peers).lowercased() })
        let sameNames = Dictionary(grouping: peers) { $0.name.lowercased() }
        let summaries = peers.map { peer -> ContactSummary in
            let id = "peer:" + peer.id
            let name = (sameNames[peer.name.lowercased(), default: []].count > 1 ? "\(peer.name) [\(id)]" : peer.name)
                + (peer.alsoCalled.map { ", also called " + $0.joined(separator: " and ") } ?? "")
            let references = [id, peer.id] + peer.names
            let atTable = peer.readsDesk == true || peer.atTable
            let canAnswerBack = peer.canAnswerBack
            let grants = "trusted: " + (peer.elevationAllowed ? "on" : "off")
                + (atTable ? "; at the table: reads the Desk and its pieces"
                    + (peer.elevationAllowed ? ", puts signed notes and marks on the table and crosses things off" : ", asks the agent for changes") : "")
            let checkIn = checkIns.contains(id)
            let deliveryIssue: String? = if peer.transport == .grokBot, peer.grokSetup != "set up", peer.grokSetup != "disconnected" {
                "Grok Bot setup: " + (peer.grokSetup ?? "unfinished")
            } else {
                nil
            }
            let notes = (checkIn ? "; messages wait for their next check-in, so sending does not interrupt them" : "")
                + (canAnswerBack ? "" : "; send only")
                + (deliveryIssue.map { "; " + $0 } ?? "")
                + (peer.lastRead.map { "; last " + $0.words(desk: "your Desk") } ?? "")
            let observed = health[id]
            let available: Bool
            switch AgentPeerCredentials.availability(peer, reads: credentials) {
            case .success(let value): available = value
            case .failure(let failure):
                return ContactSummary(id: id, name: name, full: "\(name) (reachability: unavailable; credential error: \(failure.localizedDescription); \(grants)\(notes))",
                    speaking: senders.contains(id), references: references)
            }
            let unavailable = peer.grokSetup == "disconnected" || peer.unavailableAt != nil
                || !available || deliveryIssue != nil
            let reachability = unavailable ? "unavailable"
                : observed?.word?.lowercased() ?? "not checked"
            let problem = observed?.problemWord?.lowercased()
            let replyProblem = problem.flatMap { $0 == reachability ? nil : "; reply health: " + $0 } ?? ""
            let full = "\(name) (reachability: \(reachability)\(replyProblem); \(grants)\(notes))"
            return ContactSummary(id: id, name: name, full: full, speaking: senders.contains(id), references: references)
        }.sorted { $0.full < $1.full }
        TurnTraceBus.fireFromContext(kind: "context.contacts.summary", payload: .object([
            "elapsedMs": .int(Int64((DispatchTime.now().uptimeNanoseconds &- start) / 1_000_000)),
            "contactCount": .int(Int64(peers.count)), "credentialReads": .int(Int64(credentials.count))
        ]), turn: turn)
        return summaries
    }

    public func rename(_ agent: String, name: String?, alsoCalled: [String]?) throws -> JSONValue {
        guard name != nil || alsoCalled != nil else {
            throw ToolFailureError("Give the agent a name, also_called, or both. Nothing changed.", argumentPath: "name", effects: .none)
        }
        try prepareDirectory()
        return try CredentialFileLock.withLock(fileURL) {
            var peers = try read()
            func owner(_ peer: AgentPeerContact) -> String { peers.first { $0.id == peer.who }?.id ?? peer.id }
            let owners = Set(peers.filter { $0.isCalled(agent) }.map(owner))
            guard owners.count == 1, let index = peers.firstIndex(where: { owners.contains($0.id) }) else {
                throw ToolFailureError("Choose one saved agent from agent.contacts to rename.", argumentPath: "agent", effects: .none)
            }
            if let name { peers[index].name = name }
            if let alsoCalled {
                let helpers = try BotDefinitionStore(dataRoot: dataRoot).list()
                peers[index].alsoCalled = nil
                for word in alsoCalled.compactMap(\.trimmedNonEmpty) where !peers[index].isCalled(word) {
                    let taken = peers.first { !owners.contains(owner($0)) && $0.isCalled(word) }.map { "\($0.name) (peer:\($0.id))" }
                        ?? helpers.first { [$0.name, $0.id.uuidString].contains { $0.caseInsensitiveCompare(word) == .orderedSame } }.map { "my helper \($0.name)" }
                    guard taken == nil, !word.contains(":") else {
                        throw ToolFailureError((taken.map { "\(word) already names \($0), so it would not tell them apart." }
                            ?? "\(word) holds a colon, which marks an exact ID and not a name.") + " Nothing changed.",
                            argumentPath: "also_called", effects: .none)
                    }
                    peers[index].alsoCalled = (peers[index].alsoCalled ?? []) + [word]
                }
            }
            try Self.validate(peers[index])
            try write(peers)
            return try AgentRenamed(agent: "peer:" + peers[index].id, name: peers[index].name, alsoCalled: peers[index].alsoCalled)
                .answer(status: "updated")
        }
    }

    @discardableResult public func upsert(_ contact: AgentPeerContact, resetProof: Bool = false) throws -> AgentPeerContact {
        try Self.validate(contact)
        try prepareDirectory()
        return try CredentialFileLock.withLock(fileURL) {
            var peers = try read()
            var merged = contact
            if let index = peers.firstIndex(where: { $0.id == contact.id }) {
                if peers[index].credentialKey != nil,
                   (!Self.sameRoute(peers[index], contact) || peers[index].credentialKey != contact.credentialKey) {
                    throw AgentPeerStoreError.invalidContact.failure(file: fileURL)
                }
                merged.allowElevation = peers[index].allowElevation
                merged.readsDesk = peers[index].readsDesk
                merged.lastRead = peers[index].lastRead
                merged.ability = peers[index].ability
                merged.alsoCalled = peers[index].alsoCalled
                merged.earlierTranscripts = peers[index].earlierTranscripts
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
                do { try write(peers) }
                catch { recordEvidenceFailure(peerID: peerID, operation: "table-write", error: error) }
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
        guard validID(contact.id), ([contact.name] + (contact.alsoCalled ?? [])).allSatisfy({ name in
                  !name.isEmpty && name.count <= maximumNameLength && name.utf8.count <= maximumNameLength * 4
                      && name == name.trimmingCharacters(in: .whitespacesAndNewlines)
                      && !name.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
              })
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
        guard unsafe chmod(directory.path, 0o700) == 0 else { throw AgentPeerStoreError.unreadableConfiguration.failure(file: fileURL) }
    }

    func read() throws -> [AgentPeerContact] {
        try readIfPresent()?.peers ?? []
    }

    func readIfPresent() throws -> (peers: [AgentPeerContact], recipes: AgentRecipeStore.Snapshot)? {
        let fd = unsafe Darwin.open(fileURL.path, O_RDONLY | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW)
        if fd < 0 {
            if errno == ENOENT { return nil }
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
            let recipes = AgentRecipeStore.snapshot()
            for peer in peers { try Self.validate(peer, hosts: recipes.hosts) }
            return (peers, recipes)
        } catch { throw AgentPeerStoreError.invalidConfiguration.failure(file: fileURL) }
    }

    func encoded(_ peers: [AgentPeerContact]) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(peers)
        guard data.count <= Self.maximumConfigurationBytes else { throw AgentPeerStoreError.configurationTooLarge.failure(file: fileURL) }
        return data
    }

    func write(_ peers: [AgentPeerContact]) throws {
        let previous = try read()
        guard peers != previous else { return }
        var peers = peers
        let relinked = Dictionary(uniqueKeysWithValues: previous.map { ($0.id, Self.linkKey($0)) })
            != Dictionary(uniqueKeysWithValues: peers.map { ($0.id, Self.linkKey($0)) })
        if relinked { peers = try carryRelinks(from: previous, to: peers, retired: retiredLinks.read()) }
        try DurableFiles.writeDataAtomicDurable(encoded(peers), to: fileURL)
        let healthChanged = previous.map { var p = $0; p.lastRead = nil; return p }
            != peers.map { var p = $0; p.lastRead = nil; return p }
        if healthChanged {
            let root = fileURL.deletingLastPathComponent().deletingLastPathComponent()
            Task.detached(priority: .utility) { await AgentContactHealth.shared.refresh(dataRoot: root) }
        }
        if relinked { renameRelinked(from: previous, to: peers) }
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
