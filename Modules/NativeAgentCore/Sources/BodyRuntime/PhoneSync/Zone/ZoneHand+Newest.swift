import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `ZoneHand+Newest.swift` | The names of our conversation's newest rows, written as soon as those rows are laid, whatever other conversations do, and taken away when there is no conversation of ours; a phone that lacks many reads these first |

extension ZoneHand {
    static let newestOperation = "conversation newest"
    private static let newestRows = 80
    private static let newestNote = "laid.newest"

    func layNewest(_ road: Road) async throws {
        let root = sync.dataRoot
        let ours = try await VolumeIO.run { try ConversationAnchor.checkedCurrent(dataRoot: root)?.sessionId }
        guard let ours else {
            guard self.road === road, try road.store.note(Self.newestNote) != nil else { return }
            return try await sendNewest([], removing: [ZoneName.newest], digest: nil, road)
        }
        guard self.road === road, try road.store.note("laid." + ours) != nil else { return }
        let body = try ZoneThing.text(ZoneNewest(session: ours, names: road.store.newest(in: ours, last: Self.newestRows)))
        let digest = SHA256Hex.of(utf8: body)
        guard try road.store.note(Self.newestNote) != digest else { return }
        try await sendNewest([ZoneThing(name: ZoneName.newest, kind: .order, pen: .agent, body: body).sealed(with: road.secret)], digest: digest, road)
    }

    private func sendNewest(_ things: [ZoneThing], removing names: [String] = [], digest: String?, _ road: Road) async throws {
        try await road.transport.saveZone(things, removing: names, in: road.zone)
        guard self.road === road else { return }
        try road.store.setNote(Self.newestNote, digest)
        await sync.bridge.recordSendResult(operation: Self.newestOperation)
    }
}
