import Foundation
import NativeAgentShared
import Observation
// Blueprint: | `MakeEdits.swift` | The one edit queue for a Make piece changed by hand, a table, a board and a film alike: edits draw over the saved version from the press and are laid one save at a time; a save carries one id until it is known what became of it, so sending it again finds the version it made or makes it once, and it is asked again by itself when a newer version came meanwhile; a refused save keeps every edit with its reason until it is saved or the user puts the saved piece back; words land only where the piece still says what it said when they were written (`MakePiece.place`), and any others are held beside the piece until their own write is saved; a change whose thing is gone from the newest version is named by itself (`Miss`); and what is about to be done with the piece waits for its open editor and its saves and takes the version they earned, and is not done while any of the user's own changes is outside it (`settled`) |

protocol MakePiece: Equatable, Sendable {
    associatedtype Spot: Equatable
    static var noun: String { get }
    static var spotChanged: String { get }
    var text: String { get }
    func place(_ spot: Spot) -> Spot?
    func holds(_ spot: Spot, _ words: String) -> Bool
    func nearest(_ spot: Spot) -> (spot: Spot, words: String, name: String?)?
    static func opened(_ spot: Spot) -> String?
    mutating func write(_ spot: Spot, _ words: String) -> Bool
}

struct MakeArrival<Piece: MakePiece>: Equatable {
    let document: Piece
    let version: String
}

@MainActor enum MakePieces {
    private static var boards: [String: MakeEdits<BoardDocument>] = [:]
    private static var sheets: [String: MakeEdits<SheetTable>] = [:]
    private static var reels: [String: MakeEdits<Reel>] = [:]

    static func board(_ reference: String) -> MakeEdits<BoardDocument> {
        if let held = boards[reference] { return held }
        let made = MakeEdits<BoardDocument>(reference)
        boards[reference] = made
        return made
    }

    static func sheet(_ reference: String) -> MakeEdits<SheetTable> {
        if let held = sheets[reference] { return held }
        let made = MakeEdits<SheetTable>(reference)
        sheets[reference] = made
        return made
    }

    static func reel(_ reference: String) -> MakeEdits<Reel> {
        if let held = reels[reference] { return held }
        let made = MakeEdits<Reel>(reference)
        reels[reference] = made
        return made
    }

    private static func edits(_ version: FaceMakeVersion) -> (any MakeEditing)? {
        guard version.changesByHand else { return nil }
        if version.kind == BoardDocument.type { return board(version.reference) }
        return version.isReel ? reel(version.reference) : sheet(version.reference)
    }

    static func number(_ version: String) -> Int { Int(version) ?? 0 }

    static func standing(_ version: FaceMakeVersion) async throws -> FaceMakeVersion {
        guard let edits = Self.edits(version) else { return version }
        var standing = version
        standing.version = try await edits.settled(over: version.version)
        return standing
    }

    static func unsaved(_ version: FaceMakeVersion) -> Bool { edits(version)?.refusal != nil }
    static func saveAgain(_ version: FaceMakeVersion, _ appModel: AppModel) { edits(version)?.saveAgain(appModel) }
    static func pointed(_ version: FaceMakeVersion) -> MakePointed? { edits(version)?.pointed }
}

struct MakePointed: Equatable {
    let place: String
    let words: String
}

@MainActor protocol MakeEditing: AnyObject {
    var refusal: String? { get }
    var pointed: MakePointed? { get }
    func settled(over version: String) async throws -> String
    func saveAgain(_ appModel: AppModel)
}

@MainActor @Observable final class MakeEdits<Piece: MakePiece>: MakeEditing {
    struct Conflict: Identifiable {
        let id = UUID()
        var spot: Piece.Spot
        let words: String
        var isBeingLaid = false
    }

    struct Miss: Identifiable {
        let id = UUID()
        let words: String
    }

    struct Change {
        let words: String
        var stands: (Piece) -> Bool = { _ in true }
        let apply: (inout Piece) -> Bool
    }

    private enum Pending {
        case change(Change)
        case write(Piece.Spot, String, for: UUID?)
    }

    private enum Landing { case changed, there, gone, moved }

    private struct Attempt {
        let id = UUID()
        let base: String
        let document: Piece
        let edits: [Pending]
        let told: Bool
    }

    let reference: String
    private(set) var conflicts: [Conflict] = []
    private(set) var misses: [Miss] = []
    private(set) var latest: MakeArrival<Piece>?
    private(set) var read = 0
    private(set) var isSaving = false
    private(set) var isReading = false
    private(set) var refusal: String?
    private(set) var asked = 0
    @ObservationIgnored private var earned: String?
    var pointed: MakePointed?
    @ObservationIgnored var finishOpen: (() -> Void)?
    @ObservationIgnored private var saving: Task<Void, Never>?
    private var waiting: [Pending] = []
    private var attempt: Attempt?
    private var refusedOn: String?
    private var arrived: Set<String> = []
    private var laid: Set<String> = []
    private var onNewer = false

    init(_ reference: String) { self.reference = reference }

    var newer: Int { arrived.subtracting(laid).count }

    var isBehind: Bool {
        guard let refusedOn, !waiting.isEmpty else { return false }
        return latest?.version == refusedOn
    }

    func drawn(over arrival: MakeArrival<Piece>) -> Piece {
        guard let latest, MakePieces.number(latest.version) >= MakePieces.number(arrival.version) else { return arrival.document }
        var document = latest.document
        if let attempt {
            if attempt.base == latest.version { document = attempt.document }
            else { for case .write(let spot, let words, _) in attempt.edits { _ = Self.land(.write(spot, words, for: nil), on: &document) } }
        }
        for pending in waiting { _ = Self.land(pending, on: &document) }
        return document
    }

    func arrive(_ arrival: MakeArrival<Piece>, appModel: AppModel) {
        read = max(read, MakePieces.number(arrival.version))
        if let latest, MakePieces.number(arrival.version) < MakePieces.number(latest.version) { return }
        if arrival.version != latest?.version {
            arrived.insert(arrival.version)
            refusal = nil
        }
        latest = arrival
        lay(appModel)
    }

    func settled(over version: String) async throws -> String {
        guard read <= MakePieces.number(version) else { return version }
        finishOpen?()
        while let saving { await saving.value }
        guard attempt != nil || !waiting.isEmpty || conflicts.isEmpty && misses.isEmpty else {
            throw WireFailure(code: "piece_unsettled", message: "Your last change isn't in this \(Piece.noun), which changed while you made it, "
                + "so I didn't do that. It waits above the \(Piece.noun): settle it there first.", cause: nil, effects: .none)
        }
        guard attempt == nil, waiting.isEmpty else {
            throw WireFailure(code: "piece_unsaved", message: "Your last change isn't saved yet, so I didn't do that. "
                + (refusal ?? "This \(Piece.noun) changed while you were changing it.") + " It is still here; save it first.", cause: nil, effects: .none)
        }
        guard let earned, MakePieces.number(earned) > MakePieces.number(version) else { return version }
        return earned
    }

    func change(_ change: Change, seen: Int, appModel: AppModel) { enqueue(.change(change), seen: seen, appModel: appModel) }

    func letGo(miss: UUID) { misses.removeAll { $0.id == miss } }

    func write(_ spot: Piece.Spot, _ words: String, for conflict: UUID? = nil, seen: Int, appModel: AppModel) {
        lays(conflict, true)
        enqueue(.write(spot, words, for: conflict), seen: seen, appModel: appModel)
    }

    func letGo(_ conflict: UUID?) { conflicts.removeAll { $0.id == conflict } }

    func lays(_ conflict: UUID?, _ isBeingLaid: Bool) {
        if let index = conflicts.firstIndex(where: { $0.id == conflict }) { conflicts[index].isBeingLaid = isBeingLaid }
    }

    func stands(_ spot: Piece.Spot, _ words: String, for conflict: UUID?) {
        guard let index = conflicts.firstIndex(where: { $0.id == conflict }) else { return conflicts.append(Conflict(spot: spot, words: words)) }
        conflicts[index].spot = spot
        conflicts[index].isBeingLaid = false
    }

    func saveAgain(_ appModel: AppModel) {
        refusal = nil
        lay(appModel)
    }

    func putBack() {
        waiting = []
        attempt = nil
        refusal = nil
        refusedOn = nil
        onNewer = false
        for index in conflicts.indices { conflicts[index].isBeingLaid = false }
    }

    func readAgain(_ appModel: AppModel) {
        guard !isReading else { return }
        isReading = true
        MakePieceWords.shared.said[reference] = nil
        Task {
            do {
                try await appModel.checkedFaceAct(.refresh(.panel("make"))).checkedAcknowledgement()
                asked += 1
                refusedOn = nil
            } catch { MakePieceWords.shared.said[reference] = error.localizedDescription }
            isReading = false
            lay(appModel)
        }
    }

    private func enqueue(_ pending: Pending, seen: Int, appModel: AppModel) {
        if seen != newer { onNewer = true }
        waiting.append(pending)
        refusal = nil
        lay(appModel)
    }

    private static func land(_ pending: Pending, on document: inout Piece) -> Landing {
        switch pending {
        case .change(let change): return change.apply(&document) ? .changed : change.stands(document) ? .there : .gone
        case .write(let spot, let words, _):
            if let now = document.place(spot) { return document.write(now, words) ? .changed : .there }
            return document.holds(spot, words) ? .there : .moved
        }
    }

    private func lay(_ appModel: AppModel) {
        guard !isSaving, refusal == nil, let base = latest, base.version != refusedOn else { return }
        refusedOn = nil
        if let attempt { return save(attempt, appModel) }
        guard !waiting.isEmpty else { return }
        var document = base.document
        var kept: [Pending] = []
        for pending in waiting {
            switch Self.land(pending, on: &document) {
            case .changed: kept.append(pending)
            case .there: if case .write(_, _, let conflict) = pending { letGo(conflict) }
            case .gone: if case .change(let change) = pending { misses.append(Miss(words: change.words + " isn't kept: it is not on the newest version any more.")) }
            case .moved: if case .write(let spot, let words, let conflict) = pending { stands(spot, words, for: conflict) }
            }
        }
        let told = onNewer
        waiting = []
        onNewer = false
        guard !kept.isEmpty else { return }
        save(Attempt(base: base.version, document: document, edits: kept, told: told), appModel)
    }

    private func save(_ sent: Attempt, _ appModel: AppModel) {
        attempt = sent
        isSaving = true
        let newest = latest?.version
        MakePieceWords.shared.said[reference] = nil
        saving = Task {
            do {
                let saved = try await MakePieceSave.save(appModel, reference: reference, version: sent.base, edit: sent.id,
                                                         content: await MakePieceSave.text(of: sent.document))
                laid.insert(saved.version)
                earned = saved.version
                attempt = nil
                for case .write(_, _, let conflict?) in sent.edits { letGo(conflict) }
                if MakePieces.number(saved.version) > MakePieces.number(latest?.version ?? "0") {
                    latest = MakeArrival(document: sent.document, version: saved.version)
                }
                let words = sent.told ? "This \(Piece.noun) changed while you were changing it, so your change is saved on top of the newer version."
                    : saved.words
                if let words { MakePieceWords.shared.said[reference] = words }
            } catch let failure as WireFailure where failure.effects == .none {
                attempt = nil
                waiting = sent.edits + waiting
                let superseded = failure.code == "version_superseded"
                onNewer = superseded || sent.told
                if latest?.version == sent.base {
                    if superseded { refusedOn = sent.base } else { refusal = failure.localizedDescription }
                }
            } catch { if latest?.version == newest { refusal = error.localizedDescription } }
            isSaving = false
            saving = nil
            WorkPaneState.shared.selectedMakeVersions[reference] = nil
            lay(appModel)
        }
    }
}

@MainActor @Observable final class MakePieceWords {
    static let shared = MakePieceWords()
    var said: [String: String] = [:]
}

private enum MakePieceSave {
    @concurrent static func text(of piece: some MakePiece) async -> String { piece.text }

    @MainActor static func save(_ appModel: AppModel, reference: String, version: String, edit: UUID, content: String) async throws
        -> (words: String?, version: String) {
        let reply = try await appModel.client.act(.deskCommand(.init(command: "save_piece", handle: reference, arguments: [
            "version": .string(version), "content": .string(content)], operation: edit)))
        guard case .object(let fields) = try reply.checkedCommit().value, case .string(let laid)? = fields["version"] else {
            throw WireFailure(code: "piece_save_unconfirmed", message: "I can't confirm the change was saved.", cause: nil, effects: .unknown)
        }
        return (fields["words"]?.stringValue, laid)
    }
}
