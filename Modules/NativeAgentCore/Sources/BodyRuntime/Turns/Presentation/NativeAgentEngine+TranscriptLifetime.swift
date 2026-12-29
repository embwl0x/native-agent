import Foundation
import NativeAgentShared
import NativeAgentCore
import SenseCore
import PersistenceCore
// Blueprint: | `NativeAgentEngine+TranscriptLifetime.swift` | Clear a conversation and share one archive path between the user and retention |

@MainActor
public extension NativeAgentEngine {
    func clearMacChatTranscript(
        sessionId: String,
        didClear: () -> Void
    ) async throws {
        await openings.end(in: sessionId)
        let clearError: (any Error)?
        do {
            try await transcripts.clear(sessionId: sessionId)
            clearError = nil
        } catch let error as ChatMessageClearError {
            guard case .transcriptClearedMetadataNotSaved = error else { throw error }
            clearError = error
        }
        await panes.cleared(session: sessionId)
        didClear()
        do { try await transcripts.refreshMessages(sessionId: sessionId) }
        catch { throw clearError ?? error }
        if let clearError { throw clearError }
        _ = try await transcripts.readSessionIndex()
    }

    func archiveMacChatTranscript(
        port: any MacChatTurnPresentationPort,
        sessionId: String
    ) async throws -> Bool {
        let runningTask = turns.runtime.tasks[sessionId]
        if runningTask != nil || turns.runtime.streamingSessions.contains(sessionId) || turns.runtime.busySessions.contains(sessionId) {
            port.stopChatStream(sessionId: sessionId)
        }
        await runningTask?.value
        guard try await letGo(of: sessionId) else { return false }
        if runningTask == nil, turns.runtime.activeTurnIDsBySession[sessionId] == nil {
            turns.runtime.taskGenerations[sessionId] = nil
        }
        turns.setStreamingBubbleID(nil, for: sessionId)
        return true
    }

    private func letGo(of session: String, past: ChatSessionRetention.Past? = nil) async throws -> Bool {
        await openings.end(in: session)
        await panes.archives(session)
        do {
            guard try await transcripts.archive(id: session, past: past) != nil else {
                await panes.stays(session)
                return false
            }
        } catch {
            await panes.stays(session)
            throw error
        }
        _ = transcripts.removeMessages(for: session)
        turns.runtime.pruneSessionState(session)
        await panes.retire(session: session)
        transcripts.sessions.removeAll { $0.id == session }
        return true
    }

    internal func letGoOfPast() async {
        do {
            let contacts = AgentPeerStore(dataRoot: dataRoot)
            for past in try await ChatSessionRetention.pastTheirTime(dataRoot: dataRoot, sparing: await inUse,
                                                                    contacts: { try contacts.list().map(\.id) }) {
                guard !(await inUse.contains(past.id)) else { continue }
                do { _ = try await letGo(of: past.id, past: past) }
                catch { nativeLog("[retention] conversation %@ stays: %@", past.id, error.localizedDescription) }
            }
        } catch { nativeLog("[retention] no conversation was let go: %@", error.localizedDescription) }
    }

    private var inUse: Set<String> {
        get async {
            let open = await panes.sessionsOpen
            return open.union(turns.inFlightTurns().map(\.sessionId)).union(turns.runtime.busySessions).union(turns.runtime.streamingSessions)
                .union([selectedConversationID])
        }
    }
}
