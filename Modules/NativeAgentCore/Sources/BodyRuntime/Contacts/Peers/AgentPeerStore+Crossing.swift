import Foundation
import NativeAgentShared
import PersistenceCore
// Blueprint: | `AgentPeerStore+Crossing.swift` | The people a copy carries: who each contact is and how it is reached, without what this Mac approved, proved or trusts; and taking in those a copy brought, each asking for its own sign-in when first needed |

extension AgentPeerContact {
    var asKnown: AgentPeerContact {
        var person = AgentPeerContact(id: id, name: name, endpoint: endpoint, transport: transport, credentialKey: credentialKey,
                                      conversationLabel: conversationLabel)
        person.who = who
        person.earlierTranscripts = earlierTranscripts
        person.handles = handles
        person.alsoCalled = alsoCalled
        person.ability = ability
        person.acpWorkingDirectory = acpWorkingDirectory
        person.hostWorkspace = hostWorkspace
        person.grokSetup = grokSetup.map { _ in "disconnected" }
        person.grokConversation = grokConversation
        return person
    }
}

extension AgentPeerStore {
    static let peoplePath = "agents/people.json"

    func people() throws -> Data? {
        guard let peers = try listIfPresent(), !peers.isEmpty else { return nil }
        return try encoded(peers.map(\.asKnown))
    }

    func takePeople(arriving: Bool) throws -> [String] {
        let brought = dataRoot.appendingPathComponent(Self.peoplePath)
        guard try CopyFiles.exists(brought) else { return [] }
        var notes: [String] = []
        do {
            guard let bytes = try CopyFiles.smallFile(brought, limit: Self.maximumConfigurationBytes) else { return [] }
            let left = try take(JSONValue.parse(bytes).decodedExactly(as: [AgentPeerContact].self), arriving: arriving)
            if !left.isEmpty { notes.append("These contacts from the copy could not be taken in and need connecting again: " + left.joined(separator: ", ") + ".") }
        } catch {
            notes.append("The contacts the copy brought could not be taken in, so my contacts are the ones this Mac had; the copy still holds them. "
                + error.localizedDescription)
        }
        try FileManager.default.removeItem(at: brought)
        return notes
    }

    private func take(_ people: [AgentPeerContact], arriving: Bool) throws -> [String] {
        try prepareDirectory()
        return try CredentialFileLock.withLock(fileURL) {
            let hosts = AgentRecipeStore.snapshot(dataRoot: dataRoot).hosts
            let standing = try readIfPresent()?.peers ?? []
            var peers = standing, left: [String] = []
            for person in people.map(\.asKnown) where !peers.contains(where: { $0.id == person.id }) {
                let others = peers.filter { !Self.sameRoute($0, person) }
                guard arriving || others.count == peers.count else { continue }
                guard others.count < Self.maximumContacts, (try? Self.validate(person, hosts: hosts)) != nil else {
                    left.append(person.name)
                    continue
                }
                peers = others + [person]
            }
            if peers != standing { try DurableFiles.writeDataAtomicDurable(encoded(peers), to: fileURL) }
            return left
        }
    }
}
