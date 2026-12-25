import Foundation
import NativeAgentCore
import Synchronization
// Blueprint: | `OpenedSelf.swift` | `OpenedSelf`: the standing text a conversation opened with, held while the provider still keeps that conversation. Lines written into the self since are told with the current words, behind the kept history; a line taken back or changed changes the standing text at once |

enum OpenedSelf {
    static let kept: TimeInterval = 3_600
    static let heading = "# Written into who I am since this conversation opened"

    private static let held = Mutex<[String: (stable: String, sent: Date)]>([:])

    static func conversation(_ context: TurnContext, session: String?, turn: Turn) -> String? {
        (context.historyReplaySpec?.strand?.key ?? session).map {
            [turn.dataRoot.standardizedFileURL.path, $0, context.providerId ?? "", context.modelId].joined(separator: "\u{1F}")
        }
    }

    static func opening(_ system: SystemPromptSegments, in conversation: String?, at now: Date = Date()) -> SystemPromptSegments {
        guard let conversation, let opened = held.withLock({ $0[conversation] }), now.timeIntervalSince(opened.sent) < kept,
              let added = added(to: opened.stable, in: system.stable), !added.isEmpty else { return system }
        return SystemPromptSegments(stable: opened.stable, dynamic: [heading + "\n" + added, system.dynamic].filter { !$0.isEmpty }.joined(separator: "\n\n"))
    }

    static func sent(_ stable: String, in conversation: String?, at now: Date = Date()) {
        guard let conversation else { return }
        held.withLock { held in
            held = held.filter { now.timeIntervalSince($0.value.sent) < kept }
            held[conversation] = (stable, now)
        }
    }

    private static func added(to opened: String, in current: String) -> String? {
        let before = opened.split(separator: "\n", omittingEmptySubsequences: true)
        var next = before.startIndex, added: [Substring] = []
        for line in current.split(separator: "\n", omittingEmptySubsequences: true) {
            if next < before.endIndex, before[next] == line { next += 1 } else { added.append(line) }
        }
        return next == before.endIndex ? added.joined(separator: "\n") : nil
    }
}
