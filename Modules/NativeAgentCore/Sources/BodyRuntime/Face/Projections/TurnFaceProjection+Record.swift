import Foundation
import NativeAgentShared
import SenseCore
// Blueprint: | `TurnFaceProjection+Record.swift` | Each posted turn face folded into its turn's `TurnRecord` with the lifecycle owner's clock (each conversation's shown turn and the newest 32 turns kept), a turn's record settled at its canonical settlement (its terminal trace persisted), when its conversation's lifecycle leaves or moves to another turn, or when the conversation goes, and each move told once as `TurnRecord.Moved` with the signals of the parts that moved; a settlement with no record is still told as an end |

extension TurnFaceProjection {
    static let recordsKept = 32

    func record(turn: String) -> TurnRecord? { records[turn] }

    func note(_ face: TurnFace, doing: String?, clock: TurnRecord.Clock?, at now: Date) {
        listenForSettlements()
        let session = face.sessionID
        guard let turn = face.turnID, !turn.isEmpty else {
            settleRecord(of: session, at: now)
            return
        }
        if let earlier = recordedTurn[session], earlier != turn { settleTurn(earlier, at: now) }
        recordedTurn[session] = turn
        let prior = records[turn] ?? TurnRecord(turn: turn, session: session, at: now)
        keep(prior.folded(face, doing: doing, clock: clock, at: now), prior: records[turn], at: now)
    }

    func settleRecord(of session: String, at now: Date) {
        guard let turn = recordedTurn.removeValue(forKey: session) else { return }
        settleTurn(turn, at: now)
    }

    func settleTurn(_ turn: String, at now: Date) {
        guard let record = records[turn] else {
            NotificationCenter.default.post(TurnRecord.Moved(root: dataRoot.standardizedFileURL.path, turn: turn, signals: [], ended: true))
            return
        }
        guard !record.ended else { return }
        keep(record.settled(at: now), prior: record, at: now)
    }

    private func listenForSettlements() {
        guard settlements == nil else { return }
        settlements = NotificationCenter.default.addObserver(for: TurnTracePersistLane.TerminalPersisted.self) { [weak self] message in
            await self?.settleTurn(message.row.turnID, at: Date())
        }
    }

    private func keep(_ next: TurnRecord, prior: TurnRecord?, at now: Date) {
        guard next != prior else { return }
        var record = next
        record.movedAt = now
        records[record.turn] = record
        recordOrder.removeAll { $0 == record.turn }
        recordOrder.append(record.turn)
        let kept = Set(recordedTurn.values).union(recordOrder.suffix(Self.recordsKept))
        for turn in recordOrder where !kept.contains(turn) { records[turn] = nil }
        recordOrder.removeAll { !kept.contains($0) }
        let signals = record.moved(from: prior)
        let ended = record.ended && prior?.ended != true
        guard !signals.isEmpty || ended else { return }
        NotificationCenter.default.post(TurnRecord.Moved(root: dataRoot.standardizedFileURL.path, turn: record.turn,
                                                         signals: signals, ended: ended))
    }
}
