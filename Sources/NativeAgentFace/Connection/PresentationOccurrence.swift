import Foundation
import NativeAgentShared
// Blueprint: | `PresentationOccurrence.swift` | Connection-bound optional presentation, answered once by the initiating control and journaled until acknowledged |

@MainActor final class PresentationOccurrence {
    let choice: PresentationChoice
    let withheld: Bool
    private let owner: UUID
    private let connection: UUID
    private let id = UUID()
    private var answered = false
    private static var unsettled: [PresentationAnswer] = []

    init?(_ choice: PresentationChoice, appModel: AppModel) {
        guard let reading = appModel.presentationHistory, reading.issue == nil else { return nil }
        self.choice = choice
        owner = choice.owner(in: reading.replacements)
        connection = reading.connection
        withheld = reading.leaves.contains(choice.key)
    }

    func current(_ appModel: AppModel) -> Bool {
        guard let reading = appModel.presentationHistory, reading.issue == nil else { return false }
        return reading.connection == connection && choice.owner(in: reading.replacements) == owner
            && reading.leaves.contains(choice.key) == withheld
    }

    private static func journal() throws -> URL {
        guard let root = ProcessInfo.processInfo.environment["NATIVEAGENT_FACE_DATA_ROOT"], !root.isEmpty else {
            throw CocoaError(.fileNoSuchFile)
        }
        return PresentationAnswer.journal(in: URL(fileURLWithPath: root, isDirectory: true))
    }

    static func received(_ reading: SettingsFace.Window, appModel: AppModel) {
        guard reading.issue == nil else { return }
        unsettled.removeAll { $0.owner != $0.choice.owner(in: reading.replacements) }
        guard let acknowledged = reading.settledThrough else { return }
        do {
            let file = try journal()
            let pending = try PresentationAnswer.pending(at: file)
            guard let index = pending.firstIndex(where: { $0.id == acknowledged }) else { return }
            try JSONEncoder().encode(Array(pending.dropFirst(index + 1))).write(to: file, options: .atomic)
        } catch { appModel.setFailureStatus(error, action: "clear settled presentation choices") }
    }

    func displaced(byPerson: Bool, appModel: AppModel) {
        guard !answered, byPerson, current(appModel) else { return }
        answered = true
        Self.unsettled.append(.init(id: id, choice: choice, owner: owner, tookBack: !withheld))
        do {
            let journal = try Self.journal()
            let pending = try PresentationAnswer.pending(at: journal) + Self.unsettled
            try JSONEncoder().encode(pending).write(to: journal, options: .atomic)
            Self.unsettled.removeAll()
            Task { [id] in
                do {
                    try await appModel.client.act(.followSettled(id: id)).checkedAcknowledgement()
                } catch { appModel.setFailureStatus(error, action: "settle presentation choices") }
            }
        } catch { appModel.setFailureStatus(error, action: "record the presentation choice") }
    }
}
