import Foundation
import NativeAgentCore
import NativeAgentShared
import SenseCore
// Blueprint: | `NativeAgentEngine+PhoneInbox.swift` | The Inbox as the phone holds it: Earlier drawn with every settled card its conversations and alerts point at, since the phone finds a card only among the rows it was sent |

extension NativeAgentEngine {
    @concurrent func phoneInbox(_ snapshot: PartFaceSnapshot) async -> PartFaceSnapshot {
        guard var face = snapshot.face, let place = face.sections.firstIndex(where: { $0.id == "put-away" }) else { return snapshot }
        let rows: [PartFace.Row], digest: String
        do {
            rows = try await inboxPutAwayRows { $0.owes[Door.phone.key] != nil || WaitingList.conversation(of: $0) != nil }
            guard !rows.isEmpty else { return snapshot }
            let encoder = JSONEncoder()
            encoder.outputFormatting = .sortedKeys
            digest = SHA256Hex.of(try encoder.encode(rows))
        } catch {
            nativeLog("[phone] The settled Inbox cards could not be read for the phone: %@", error.localizedDescription)
            return snapshot
        }
        face.sections[place] = .init(id: "earlier", title: "Earlier", style: .list, footer: face.sections[place].rows.first?.detail,
                                     rows: rows, folded: true)
        return PartFaceSnapshot(part: snapshot.part, version: snapshot.version, sourceEpoch: snapshot.sourceEpoch, status: snapshot.status,
                                face: face, error: snapshot.error, owed: snapshot.owed, levers: snapshot.levers, keyLevers: snapshot.keyLevers,
                                pageRevision: snapshot.pageRevision.map { $0 + "-" + digest })
    }
}
