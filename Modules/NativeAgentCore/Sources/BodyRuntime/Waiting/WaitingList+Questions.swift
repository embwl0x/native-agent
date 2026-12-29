import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `WaitingList+Questions.swift` | An ended coding question stays in the session but leaves the waiting list when the user writes there, elsewhere in that program or project, or to the agent about it |

extension Presence {
    var questionAt: Date? {
        guard standing == .waiting, question != nil, closingQuestion || ended == .answered else { return nil }
        return exchange.endedAt ?? since
    }

    private var project: String? {
        guard let folder, folder.hasPrefix("/") else { return nil }
        let path = (folder as NSString).standardizingPath
        guard path != "/", path != InstallPaths.current.home.path else { return nil }
        if let checkout = path.range(of: "/.claude/worktrees/") {
            return String(path[..<checkout.lowerBound]).trimmedNonEmpty
        }
        return path
    }

    func continued(by other: Presence) -> Bool {
        guard let since = questionAt, let at = other.exchange.writtenAt, at > since else { return false }
        return known == other.known || project.map { $0 == other.project } == true
    }

    var subjects: [String] {
        guard case .recorded(let program) = known else { return [] }
        var names = [session, program.rawValue]
        if let title, title.split(whereSeparator: \.isWhitespace).count > 1 { names.append(title) }
        if let project {
            names.append(project)
            let name = (project as NSString).lastPathComponent
            if name.count >= 3, !["projects", "desktop", "downloads", "documents", "workspace", "tmp"].contains(name.lowercased()) {
                names.append(name)
            }
        }
        return names.map { Self.phrase($0) }.filter { !$0.isEmpty }
    }

    static func phrase(_ words: String) -> String {
        let parts = words.lowercased().split { !$0.isLetter && !$0.isNumber }
        return parts.isEmpty ? "" : " " + parts.joined(separator: " ") + " "
    }
}

extension WaitingList {
    struct Questions {
        private var checked: [Presence] = []
        private var passed: Set<String> = []
        private var observation: ObservationNotifications?

        mutating func chatChanged() { checked.removeAll() }

        mutating func waiting(_ reading: Presences.Reading, jobs: [AgentJob], root: URL, changed: @escaping @Sendable () -> Void) -> [Presence] {
            let now = Date()
            let later = reading.writing.values.filter {
                guard let at = $0.exchange.writtenAt, at <= now else { return false }
                return !$0.commissioned(jobs)
            }
            let waiting = reading.presences.filter { here in
                here.standing == .waiting && here.launcher == nil && !here.commissioned(jobs)
                    && !later.contains(where: { here.continued(by: $0) })
            }
            let ended = waiting.filter { $0.questionAt != nil }
            if ended.isEmpty {
                self = Questions()
                return waiting
            }
            if ended != checked {
                if observation == nil {
                    observation = ObservationNotifications(names: [ChatHistoryIndex.Absorbed.name, TranscriptsFacade.SessionIndexDidChange.name],
                                                           invalidate: changed)
                }
                do {
                    passed = try ChatHistoryIndex.shared(dataRoot: root).discussed(ended, through: now)
                    checked = ended
                } catch {
                    passed.removeAll()
                    checked.removeAll()
                    nativeLog("[waiting] I couldn't check which questions we discussed: %@", error.localizedDescription)
                }
            }
            if ended.allSatisfy({ passed.contains($0.address) }) { observation = nil }
            return waiting.filter { $0.questionAt == nil || !passed.contains($0.address) }
        }
    }
}
