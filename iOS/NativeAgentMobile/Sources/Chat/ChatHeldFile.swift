import Dispatch
import Foundation
import NativeAgentShared
import Synchronization
// Blueprint: | `ChatHeldFile.swift` | The file behind the chat record: each write takes the newest record there is, however many were asked for while the last one was written: attachments first, then the record in one write, then the files nothing names any more |

final class ChatHeldFile: @unchecked Sendable {
    private let file: URL
    private let defaults: UserDefaults
    private let queue = DispatchQueue(label: "nativeagent.mobile.chat-held", qos: .userInitiated)
    private struct Batch {
        var held: ChatHeld
        var waiting: [CheckedContinuation<ChatHeld, Error>] = []
    }
    private let newest = Mutex<Batch?>(nil)
    private var written: Data?
    private var owned: [MultimodalAttachment] = []

    init(file: URL = URL.applicationSupportDirectory.appendingPathComponent("chat/held.json"), defaults: UserDefaults) {
        self.file = file
        self.defaults = defaults
    }

    func read() async throws -> ChatHeld {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<ChatHeld, Error>) in
            queue.async { [self] in continuation.resume(with: Result { try load() }) }
        }
    }

    @MainActor func commit(_ held: ChatHeld) async throws -> ChatHeld {
        try await withCheckedThrowingContinuation { continuation in
            let start = newest.withLock { batch in
                if batch == nil { batch = Batch(held: held) }
                else { batch?.held = held }
                batch?.waiting.append(continuation)
                return batch?.waiting.count == 1
            }
            if start { queue.async { [self] in writeNewest() } }
        }
    }

    private func writeNewest() {
        guard let batch = newest.withLock({ batch in defer { batch = nil }; return batch }) else { return }
        let result = Result {
            var held = batch.held
            held.outgoing.removeAll(where: \.removingHere)
            try write(held)
            return batch.held
        }
        for waiter in batch.waiting { waiter.resume(with: result) }
    }

    private func load() throws -> ChatHeld {
        var held: ChatHeld
        do {
            let data = try Data(contentsOf: file)
            held = try JSONDecoder().decode(ChatHeld.self, from: data)
            written = data
            owned = held.attachments.map(\.withoutBytes)
        } catch CocoaError.fileReadNoSuchFile {
            held = try ChatHeld(earlier: defaults)
            try write(held)
        }
        ChatHeld.removeEarlier(from: defaults)
        OutgoingAttachments.letGo(keeping: owned)
        for i in held.outgoing.indices {
            held.outgoing[i].releaseBytes()
            if !OutgoingAttachments.owns(held.outgoing[i].attachments) {
                held.outgoing[i].missingFile = true
            }
        }
        return held
    }

    private func write(_ held: ChatHeld) throws {
        let named = held.attachments
        do {
            try OutgoingAttachments.keep(named)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            let data = try encoder.encode(held)
            if data != written {
                try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try data.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
                written = data
            }
        } catch {
            if written != nil { OutgoingAttachments.letGo(keeping: owned) }
            throw error
        }
        guard Set(named.map(\.id)) != Set(owned.map(\.id)) else { return }
        owned = named.map(\.withoutBytes)
        OutgoingAttachments.letGo(keeping: owned)
    }
}
