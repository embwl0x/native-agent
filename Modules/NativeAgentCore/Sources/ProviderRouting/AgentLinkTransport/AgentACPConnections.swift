import Foundation
import NativeAgentCore
import NativeAgentShared
// Blueprint: | `AgentACPConnections.swift` | Retained ACP connection leases, restoration and memory-pressure release |

private let agentLinkLog = ModuleLog(category: "AgentLinkTransport")

package actor AgentACPConnections {
    package static let shared = AgentACPConnections()
    package struct Lease: Sendable { let generation: UUID; package let client: AgentACPClient }
    private struct Entry {
        let client: AgentACPClient
        let peer: String
        let configuration: String
        var generation: UUID = UUID()
        var busy: Bool
    }
    private var entries: [String: Entry] = [:]
    private var pressureObservation: Task<Void, Never>?

    deinit { pressureObservation?.cancel() }

    private func observePressure() {
        guard pressureObservation == nil else { return }
        let changes = MemoryPressureSense.changes
        pressureObservation = Task { [weak self] in
            for await level in changes {
                guard !Task.isCancelled else { return }
                await self?.releaseIdle(under: level)
            }
        }
    }

    private func releaseIdle(under level: MemoryPressureSense.Level) async {
        guard level != .normal else { return }
        let before = entries.count
        defer { agentLinkLog("ACP memory pressure %@: %ld retained conversations before, %ld after", "\(level)", before, entries.count) }
        var other: [(String, Entry)] = []
        for (key, entry) in entries.filter({ !$0.value.busy }) {
            if await entry.client.canRestoreSession {
                await releaseIdle(key, generation: entry.generation, resumable: true)
            } else if level == .critical {
                other.append((key, entry))
            }
        }
        for (key, entry) in other {
            await releaseIdle(key, generation: entry.generation, resumable: false)
        }
    }

    private func releaseIdle(_ key: String, generation: UUID, resumable: Bool) async {
        guard let pressure = MemoryPressureSense.current,
              pressure == .critical || (resumable && pressure == .warning),
              let entry = entries[key], entry.generation == generation, !entry.busy else { return }
        entries.removeValue(forKey: key)
        agentLinkLog("ACP contact %@: released under memory pressure", entry.peer)
        await entry.client.close()
    }

    package func acquire(peer: String, conversation: String?, configuration: String, dataRoot: URL) async throws -> Lease {
        observePressure()
        let key = peer + ":" + (conversation ?? UUID().uuidString)
        if let entry = entries[key] {
            guard !entry.busy else { throw AgentACPClient.Failure.busy }
            if entry.configuration == configuration, entry.client.dataRoot == dataRoot.standardizedFileURL, !entry.client.hasEnded {
                let generation = UUID()
                entries[key]?.busy = true
                entries[key]?.generation = generation
                return Lease(generation: generation, client: entry.client)
            }
            entries.removeValue(forKey: key)
            await entry.client.close()
            guard entries[key] == nil else { throw AgentACPClient.Failure.busy }
        }
        let client = AgentACPClient(dataRoot: dataRoot)
        let entry = Entry(client: client, peer: peer, configuration: configuration, busy: true)
        entries[key] = entry
        return Lease(generation: entry.generation, client: client)
    }

    private func entryKey(_ lease: Lease) -> String? {
        entries.first { $0.value.generation == lease.generation }?.key
    }

    package func bind(_ lease: Lease, peer: String, conversation: String) throws {
        let key = peer + ":" + conversation
        guard let current = entryKey(lease) else { throw AgentACPClient.Failure.busy }
        guard current != key else { return }
        guard entries[key] == nil, let entry = entries.removeValue(forKey: current) else { throw AgentACPClient.Failure.busy }
        entries[key] = entry
    }

    @discardableResult
    package func finish(_ lease: Lease, peer: String, conversation: String?) async -> Bool {
        guard let current = entryKey(lease), let entry = entries.removeValue(forKey: current) else { return false }
        guard let conversation else { await entry.client.close(); return true }
        let key = peer + ":" + conversation
        guard entries[key] == nil else { await entry.client.close(); return false }
        entries[key] = Entry(client: entry.client, peer: peer, configuration: entry.configuration, busy: false)
        if let pressure = MemoryPressureSense.current { await releaseIdle(under: pressure) }
        return true
    }

    package func cancelTurn(peer: String, conversation: String?) async -> Bool {
        let busy = entries.filter { $0.value.busy && $0.key.hasPrefix(peer + ":") }
        guard let conversation, let entry = busy[peer + ":" + conversation] else { return false }
        return await entry.client.requestCancel()
    }

    package func closeAll() async {
        pressureObservation?.cancel()
        pressureObservation = nil
        let owned = entries.values
        entries.removeAll()
        await withTaskGroup(of: Void.self) { group in
            for entry in owned { group.addTask { await entry.client.close(.appQuit) } }
        }
    }

    package func revoke(peer: String) async {
        let keys = entries.keys.filter { $0.hasPrefix(peer + ":") }
        for key in keys {
            guard let entry = entries.removeValue(forKey: key) else { continue }
            await entry.client.close()
        }
    }

}
