import Foundation
import PersistenceCore
import NativeAgentShared
import NativeAgentCore
import MindCore
import SenseCore
// Blueprint: | `MacSyncEngine+ChatSnapshots.swift` | Bounded phone session index, pins and transcript reads at the pass revision. |

extension MacSyncEngine {
    func writeChatSessionSnapshots(
        includeTranscripts: Bool,
        snapshotDir: URL,
        lifecycleGeneration: UInt64
    ) async {
        let readRevision = Date().timeIntervalSince1970
        var changed: [String: Data] = [:]
        var skipped: [String: String] = [:]
        var attempted = Set<String>()
        func write<T: Encodable & Sendable>(_ value: T, filename: String) async {
            await writeSnapshot(value, to: filename, in: snapshotDir,
                lifecycleGeneration: lifecycleGeneration, readRevision: readRevision,
                changed: &changed, skipped: &skipped, attempted: &attempted)
        }
        do {
            let api = try sync.owner
            let sessions = try await api.transcripts.list()
            guard lifecycleGeneration == snapshotLifecycleGeneration, isActive else { return }
            let navigation = api.transcripts.navigation(for: sessions)
            await write(sessions, filename: "sessions.json")
            await write(navigation, filename: "pinned_chat_sessions.json")
            if includeTranscripts {
                do {
                    let selected = try transcriptSnapshotSessions(from: sessions, navigation: navigation)
                    let transcripts = try await chatTranscriptSnapshots(for: selected, api: api)
                    await writeSnapshot(.built(transcripts), to: "chat_transcripts.json", in: snapshotDir,
                        lifecycleGeneration: lifecycleGeneration, readRevision: readRevision,
                        changed: &changed, skipped: &skipped, attempted: &attempted, alreadyWireBytes: true)
                } catch {
                    attempted.insert("chat_transcripts")
                    skipped["chat_transcripts"] = "transcripts unavailable: \(error.localizedDescription)"
                }
            }
        } catch {
            attempted = ["sessions", "pinned_chat_sessions"]
            if includeTranscripts { attempted.insert("chat_transcripts") }
            for group in attempted { skipped[group] = "sessions unavailable: \(error.localizedDescription)" }
        }
        await commitSnapshots(changed, skipped: skipped, attempted: attempted, in: snapshotDir,
            lifecycleGeneration: lifecycleGeneration, readRevision: readRevision)
        await sync.retryRequestedResults()
    }

    func transcriptSnapshotSessions(from sessions: [ChatSession], navigation: ChatSessionNavigation) throws -> [ChatSession] {
        let mobileSourceKey = try NativeAgentICloudBridgeConstants.mobileSourceKey
        var seen = Set<String>()
        var out: [ChatSession] = []
        func append(_ session: ChatSession?) {
            guard let session,
                  session.archived != true,
                  seen.insert(session.id).inserted else { return }
            out.append(session)
        }
        let currentID = navigation.anchor?.sessionId
        append(sessions.first { $0.id == currentID })
        // Retain one Mac main and one phone main; isMainAppSourceKey includes both.
        append(sessions.first(where: {
            $0.sourceKey?.trimmingCharacters(in: .whitespacesAndNewlines) == "app"
                && $0.archived != true
        }))
        append(sessions.first(where: {
            ($0.sourceKey?.trimmingCharacters(in: .whitespacesAndNewlines) == mobileSourceKey
                || (($0.source ?? "").lowercased() == "ios" && ($0.sourceKey ?? "").isEmpty))
                && $0.archived != true
        }))
        let remainingPins = navigation.rows.filter(\.isPinned).map(\.session).filter { !seen.contains($0.id) && $0.archived != true }
        let room = max(0, Self.transcriptSnapshotSessionCeiling - out.count)
        // Newest pins win both count and byte limits; omitted history remains explicitly unsynced.
        let selectedPins = Array(
            remainingPins
                .sorted { ($0.updatedAt ?? $0.createdAt) > ($1.updatedAt ?? $1.createdAt) }
                .prefix(room)
        )
        for session in selectedPins {
            append(session)
        }
        // Fill remaining transcript capacity with recent history; agent-bridge and bot chats require an anchor or pin.
        for session in sessions.sorted(by: { ($0.updatedAt ?? $0.createdAt) > ($1.updatedAt ?? $1.createdAt) }) {
            guard out.count < Self.transcriptSnapshotSessionCeiling else { break }
            guard !["agent-bridge", "bot"].contains((session.source ?? "").lowercased()) else { continue }
            append(session)
        }
        return out
    }

    static let transcriptSnapshotSessionCeiling = 16
    public nonisolated static let transcriptSnapshotRowLimit = 80

    /// Raw chat_transcripts.json budget; the status codec also enforces 8 MiB raw and 800 KiB published limits.
    nonisolated static let chatTranscriptGroupByteBudget = 2 * 1024 * 1024

    func chatTranscriptSnapshots(for sessions: [ChatSession], api: NativeAgentEngine) async throws -> Data {
        guard !sessions.isEmpty else { return Data("[]".utf8) }
        var out: [ChatTranscriptSnapshot] = []
        let exchanges: Result<[OtherRoomExchange], Error>
        do { exchanges = .success(try await api.mobileOtherRoomExchanges()) }
        catch { exchanges = .failure(error) }
        var used = 2
        for session in sessions {
            var snapshot = ChatTranscriptSnapshot(sessionId: session.id, messages: [],
                transcriptGeneration: session.transcriptGeneration)
            do {
                snapshot = try await api.mobileChatMessages(sessionId: session.id, limit: Self.transcriptSnapshotRowLimit)
                snapshot.transcriptGeneration = session.transcriptGeneration
                snapshot.messages = await MobileSnapshotBuilder.shared.build { [messages = snapshot.messages] in
                    messages.map { row in
                        var copy = row
                        copy.content = Self.truncateTranscriptContent(row.content)
                        return copy
                    }
                }
                let since = snapshot.messages.first.flatMap { UserDisplayFormatters.parseISOTimestamp($0.createdAt) }
                snapshot.otherRooms = try exchanges.get().filter { event in
                    event.sessionID != session.id && since.map { event.at >= $0 } == true
                }
            } catch {
                snapshot.readError = error.localizedDescription
            }
            let encodedBytes = (try? await MobileSnapshotBuilder.shared.encode(snapshot))?.count
                ?? Self.chatTranscriptGroupByteBudget
            var candidates = out + [snapshot]
            var size = used + encodedBytes + (out.isEmpty ? 0 : 1)
            if size > Self.chatTranscriptGroupByteBudget {
                // Prefer conversation rows to optional image previews, including sessions already selected.
                candidates = await MobileSnapshotBuilder.shared.build { [candidates] in
                    candidates.map { $0.omittingAttachmentPreviews() }
                }
                size = (try? await MobileSnapshotBuilder.shared.encode(candidates))?.count
                    ?? (Self.chatTranscriptGroupByteBudget + 1)
            }
            guard size <= Self.chatTranscriptGroupByteBudget else { break }
            used = size
            out = candidates
        }
        // The final index read is required evidence for every transcript.
        do {
            let generationsAfter = try await api.transcripts.transcriptGenerations()
            out = out.filter { snapshot in
                guard let after = generationsAfter[snapshot.sessionId] else { return false }
                return after == snapshot.transcriptGeneration
            }
        } catch {
            out = out.map { snapshot in
                var unavailable = ChatTranscriptSnapshot(sessionId: snapshot.sessionId, messages: [], transcriptGeneration: nil)
                unavailable.readError = "Transcript generation is unavailable: \(error.localizedDescription)"
                return unavailable
            }
        }
        // Keep priority sessions within the compressed budget; omissions remain unsynced, never authoritative empty transcripts.
        return try await MobileSnapshotBuilder.shared.chatWithinStatusBudget(out)
    }

    private nonisolated static func truncateTranscriptContent(_ content: String, maxCharacters: Int = 6_000) -> String {
        guard content.count > maxCharacters else { return content }
        return String(content.prefix(maxCharacters)) + "\n[truncated for iPhone snapshot]"
    }
}
