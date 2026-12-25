import Dispatch
import Foundation
import NativeAgentShared
import Synchronization
// Blueprint: | `ChatHeldFile.swift` | The file behind the chat record: each write takes the newest record there is, however many were asked for while the last one was written: attachments first, then the record in one write, then the files nothing names any more |

final class ChatHeldFile: @unchecked Sendable {
    private let file: URL
    private let defaults: UserDefaults
    private let queue = DispatchQueue(label: "nativeagent.mobile.chat-held", qos: .userInitiated)
    private let newest = Mutex<ChatHeld?>(nil)
    private var written: Data?
    private var owned: [MultimodalAttachment] = []

    init(file: URL = URL.applicationSupportDirectory.appendingPathComponent("chat/held.json"), defaults: UserDefaults) {
        self.file = file
        self.defaults = defaults
    }

    func read() async throws -> ChatHeld {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<ChatHeld, Error>) in
            queue.async { [self] in continuation.resume(with: Result { try load().settled() }) }
        }
    }

    @MainActor func commit(_ held: ChatHeld) async throws {
        newest.withLock { $0 = held }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            queue.async { [self] in continuation.resume(with: Result { try writeNewest() }) }
        }
    }

    private func writeNewest() throws {
        guard let held = newest.withLock({ held in defer { held = nil }; return held }) else { return }
        do { try write(held) } catch {
            newest.withLock { if $0 == nil { $0 = held } }
            throw error
        }
    }

    private func load() throws -> ChatHeld {
        let held: ChatHeld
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
