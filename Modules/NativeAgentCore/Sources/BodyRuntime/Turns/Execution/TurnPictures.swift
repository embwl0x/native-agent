import Foundation
import NativeAgentCore
import NativeAgentShared
import MacNerves
import MindCore
import PersistenceCore
import ProviderRouting
import SenseCore
// Blueprint: | `TurnPictures.swift` | `TurnPictures`: the pictures a turn carries stay as sent until they pass 4 MB of base64 or 90 of them; then the oldest the model already answered after leave together, down to 2 MB, so the prefix is rewritten once. One place lets them go: out of the messages, the opening they are rebuilt from and the registry of pixels still held, and it records it |

struct TurnPictures: Sendable {
    static let carriedBytes = 4_000_000
    static let keptBytes = 2_000_000
    static let carriedCount = 90

    var messages: [LLMMessage]
    private(set) var opening: [LLMContentBlock]
    private(set) var released: (count: Int, bytes: Int) = (0, 0)

    init(_ messages: [LLMMessage], opening: [LLMContentBlock]) {
        self.messages = messages
        self.opening = opening
    }

    static func reading(_ blocks: [LLMContentBlock], by turn: Turn?) -> [LLMContentBlock] {
        guard turn?.admission?.capabilities?.takesImages != true else { return blocks }
        return blocks.map { block in
            guard case .image(_, _, let name, _) = block else { return block }
            return .unseenPicture(name.map(LocalToolImage.shown) ?? "attachment")
        }
    }

    var carried: (count: Int, bytes: Int) {
        messages.reduce(into: (0, 0)) { total, message in
            for case .image(_, let base64, _, _) in message.content {
                total.0 += 1
                total.1 += base64.utf8.count
            }
        }
    }

    func round(turn: Turn, window: Int, size: SessionContextMeasurement) -> LocalToolImage.Round {
        let limits: (images: Int, bytes: Int, perImage: Int)
        switch turn.admission.map({ ProviderFamilyIdentity.normalize($0.provider) }) {
        case "anthropic": limits = ((turn.admission?.capabilities?.contextLength ?? window) <= 200_000 ? 100 : 600, 128_000_000, 10_000_000)
        case "openai", "codex": limits = (1_500, 512_000_000, .max)
        case "google": limits = (3_600, 100_000_000, .max)
        default: limits = (.max, .max, .max)
        }
        let input = ContextBudgetPolicy.physicalInputTokens(windowTokens: window, outputTokens: size.outputTokens)
        let held = carried
        return LocalToolImage.Round(limit: turn.pictureLimit, images: limits.images - held.count,
            tokens: input - size.tokens, bytes: limits.bytes - held.bytes - size.requestCharacters,
            density: size.charactersPerToken, imageBytes: limits.perImage)
    }

    mutating func bound() {
        let held = carried
        guard held.count > Self.carriedCount || held.bytes > Self.carriedBytes else { return }
        let keptCount = held.count > Self.carriedCount ? Self.carriedCount / 2 : Self.carriedCount
        let before = released
        while held.count - (released.count - before.count) > keptCount || held.bytes - (released.bytes - before.bytes) > Self.keptBytes {
            guard releaseOldest() else { return }
        }
    }

    mutating func releaseOldest() -> Bool {
        guard let answered = messages.lastIndex(where: { $0.role == .assistant }) else { return false }
        for index in messages.indices where index < answered {
            var content = messages[index].content
            for at in content.indices {
                guard case .image(_, let base64, let name, _) = content[at] else { continue }
                let picture = content[at]
                content[at] = .text("""
                    [Earlier image \(name.map(LocalToolImage.shown) ?? "attachment") released from visual context to bound this turn. Its pixels are no longer \
                    visible; reread the original file if needed.]
                    """)
                if let given = opening.firstIndex(of: picture) { opening[given] = content[at] }
                messages[index] = LLMMessage(role: messages[index].role, content: content)
                released = (released.count + 1, released.bytes + base64.utf8.count)
                return true
            }
        }
        return false
    }

    func settle(into conversation: inout [LLMMessage], seed: inout ConversationPrefixSeeding.Seed, wire: ConversationWire,
                surface: String, sessionID: String?, turn: Turn) {
        conversation = messages
        turn.execution?.keepPixels(LocalToolImage.imageNames(messages))
        guard released.count > 0 else { return }
        wire.keepPictures(in: messages)
        seed = seed.opening(with: opening)
        let held = carried
        TurnTraceBus.fireFromContext(kind: "context.pictures.released", sessionId: sessionID, surface: surface, payload: .object([
            "pictures": .int(Int64(released.count)), "bytes": .int(Int64(released.bytes)),
            "heldPictures": .int(Int64(held.count)), "heldBytes": .int(Int64(held.bytes))
        ]), turn: turn)
    }
}

extension Turn {
    var admittedPictureLimit: PictureLimit? { admission?.capabilities?.takesImages == true ? pictureLimit : nil }
}
