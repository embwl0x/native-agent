import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `UnsentSpeech.swift` | Spoken messages normal admission refused: kept on disk in their own conversation, under the identity they are sent with, with the reason and the user's corrections until sent or discarded; the saved words and a correction not saved yet are two fields, words equal to the saved ones are no correction, so a refused one stays with its reason wherever the window goes; each correction or discard is answered by the write that held it, and a discard that could not be written leaves the words where they are |

@MainActor
public final class UnsentSpeech {
    private struct Held: Codable {
        var row: UnsentSpeechFace.Row
        var clip: FaceAttachment?
    }

    private let engine: NativeAgentEngine
    private let file: URL
    private var held: [Held] = []
    private var sending: Set<UUID> = []
    private var restored: Task<Void, Never>?
    private var changes = 0
    private var waiters: [(change: Int, written: CheckedContinuation<Void, any Error>)] = []
    private var isWriting = false
    private var leaving: Set<UUID> = []
    private var unmovable: String?

    init(engine: NativeAgentEngine) {
        self.engine = engine
        file = engine.dataRoot.appendingPathComponent("chat", isDirectory: true).appendingPathComponent("unsent_speech.json")
        restored = Task { await restore() }
    }

    private func restore() async {
        guard FileManager.default.fileExists(atPath: file.path) else { return }
        let saved: [Held]
        do { saved = try await Self.read(file) }
        catch { return await setAside(because: error) }
        for item in saved {
            if let sent = try? await isInConversation(item.row.id, session: item.row.session), sent { continue }
            held.append(item)
        }
        await saveOrSay()
    }

    private func setAside(because failure: any Error) async {
        let aside = file.deletingPathExtension().appendingPathExtension("unreadable-\(Int(Date().timeIntervalSince1970)).json")
        ModuleLog.app("[voice] unsent speech could not be read: %@", failure.localizedDescription)
        do {
            try await Self.move(file, to: aside)
            SystemToastCenter.shared.push(info: "Earlier unsent speech could not be read. It is kept as \(aside.lastPathComponent).")
        } catch {
            unmovable = "The earlier file could not be read or moved aside: \(error.localizedDescription)"
        }
    }

    public func keep(_ text: String, clip: FaceAttachment?, id: UUID, session: String, reason: String) async {
        await restored?.value
        held.append(Held(row: .init(id: id, session: session, text: text, reason: reason, hasRecording: clip != nil), clip: clip))
        await saveOrSay()
    }

    public func send(_ text: String, clip: FaceAttachment?, id: UUID, session: String) async throws {
        do { try await submit(text, clip: clip, id: id, session: session) }
        catch {
            guard let sent = try? await isInConversation(id, session: session), sent else { throw error }
        }
    }

    private func submit(_ text: String, clip: FaceAttachment?, id: UUID, session: String) async throws {
        let reply = try await engine.faceActs.handle(.send(.init(session: session, text: text, attachments: clip.map { [$0] } ?? [],
            expectedSelection: nil, options: .init(hideUserBubble: false), messageID: id.uuidString)))
        switch reply {
        case .accepted, .committed: return
        case .refused(let failure), .failed(let failure): throw failure
        default: throw FaceActRouter.failure("speech_not_accepted", "The conversation did not accept these words.")
        }
    }

    private func isInConversation(_ id: UUID, session: String) async throws -> Bool {
        try await engine.transcripts.savedMessage(id.uuidString, in: session) != nil
    }

    public func edit(_ id: UUID, text: String) async throws {
        await restored?.value
        guard !sending.contains(id) else {
            throw FaceActRouter.failure("speech_sending", "These words are being sent as they were when Send was pressed.")
        }
        guard held.contains(where: { $0.row.id == id }) else {
            throw FaceActRouter.failure("speech_missing", "These words are no longer waiting here.")
        }
        correct(id, text: text)
        guard isWriting || isUnsaved(id) else { return await post() }
        do { try await save() }
        catch where !isUnsaved(id) && held.contains(where: { $0.row.id == id && $0.row.text == text }) {}
    }

    private func isUnsaved(_ id: UUID) -> Bool { held.contains { $0.row.id == id && $0.row.correction != nil } }

    private func correct(_ id: UUID, text: String) {
        guard let index = held.firstIndex(where: { $0.row.id == id }) else { return }
        held[index].row.correction = text == held[index].row.text && !isWriting ? nil : .init(text: text)
    }

    private func corrected(_ item: Held) -> Held {
        guard let words = item.row.correction?.text else { return item }
        var item = item
        item.row.text = words
        item.row.correction = nil
        item.clip?.utterance?.correctedText = words
        return item
    }

    public func sendHeld(_ id: UUID, text: String) async throws {
        await restored?.value
        guard sending.insert(id).inserted else { return }
        defer { sending.remove(id) }
        correct(id, text: text)
        guard let item = held.first(where: { $0.row.id == id }).map({ corrected($0) }) else {
            throw FaceActRouter.failure("speech_missing", "These words are no longer waiting here.")
        }
        if isUnsaved(id) { await saveOrSay() }
        do {
            if try await !isInConversation(id, session: item.row.session) {
                try await submit(text, clip: item.clip, id: id, session: item.row.session)
            }
        } catch {
            if let index = held.firstIndex(where: { $0.row.id == id }) { held[index].row.reason = error.localizedDescription }
            await saveOrSay()
            throw error
        }
        do { try await discard(id) }
        catch {
            held.removeAll { $0.row.id == id }
            await post()
        }
    }

    public func discard(_ id: UUID) async throws {
        await restored?.value
        guard held.contains(where: { $0.row.id == id }) else { return }
        leaving.insert(id)
        try await save()
    }

    private func saveOrSay() async {
        do { try await save() }
        catch {
            guard !held.isEmpty else { return }
            SystemToastCenter.shared.push(info: "Unsent speech is on screen but could not be saved: \(error.localizedDescription)")
        }
    }

    private func post() async { await engine.face.post(UnsentSpeechFace(rows: held.map(\.row)), at: .unsentSpeech) }

    private func save() async throws {
        changes += 1
        let change = changes
        try await withCheckedThrowingContinuation { (written: CheckedContinuation<Void, any Error>) in
            waiters.append((change, written))
            guard !isWriting else { return }
            isWriting = true
            Task { await write() }
        }
    }

    private func write() async {
        while !waiters.isEmpty {
            await post()
            let upTo = changes, gone = leaving
            let writing = held.filter { !gone.contains($0.row.id) }.map { corrected($0) }
            var failure: (any Error)?
            do {
                if let unmovable { throw FaceActRouter.failure("speech_store_blocked", unmovable) }
                try await Self.write(writing, to: file)
                held.removeAll { gone.contains($0.row.id) }
            } catch {
                failure = error
                ModuleLog.app("[voice] unsent speech could not be saved: %@", error.localizedDescription)
            }
            leaving.subtract(gone)
            for item in writing { settle(item, because: failure) }
            await post()
            let answered = waiters.filter { $0.change <= upTo }
            waiters.removeAll { $0.change <= upTo }
            for waiter in answered {
                if let failure { waiter.written.resume(throwing: failure) } else { waiter.written.resume() }
            }
        }
        isWriting = false
    }

    private func settle(_ written: Held, because failure: (any Error)?) {
        guard let index = held.firstIndex(where: { $0.row.id == written.row.id }) else { return }
        let isLatest = held[index].row.correction?.text == written.row.text
        if let failure {
            if isLatest {
                held[index].row.correction = written.row.text == held[index].row.text ? nil
                    : .init(text: written.row.text, issue: failure.localizedDescription)
            }
            return
        }
        held[index].row.text = written.row.text
        held[index].clip = written.clip
        if isLatest { held[index].row.correction = nil }
    }

    @concurrent private static func read(_ file: URL) async throws -> [Held] {
        try JSONDecoder().decode([Held].self, from: Data(contentsOf: file))
    }

    @concurrent private static func move(_ file: URL, to aside: URL) async throws {
        try FileManager.default.moveItem(at: file, to: aside)
    }

    @concurrent private static func write(_ held: [Held], to file: URL) async throws {
        guard !held.isEmpty else {
            if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
            return
        }
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(held).write(to: file, options: .atomic)
    }
}
