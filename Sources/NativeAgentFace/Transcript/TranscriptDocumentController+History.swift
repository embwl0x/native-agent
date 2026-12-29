import AppKit
import NativeAgentShared
import Observation
// Blueprint: | `TranscriptDocumentController+History.swift` | Pending history commands and their waiting line, settled by the document or an answer from the conversation |

@MainActor @Observable
final class TranscriptHistory {
    typealias Action = @MainActor () -> Void
    enum Destination {
        case start(caret: Bool, Action)
        case whole(Action)
        case latest(String?)
        case row(Int)
        case reveal(TranscriptReveal)
        case place(TranscriptPlace)
        case unread
    }
    struct Selection {
        let moves: Bool
        let select: @MainActor () -> Bool
        var copy: Action?
    }

    @ObservationIgnored var openingActions: [Action] = []
    @ObservationIgnored var openingCopy: Action?
    var destination: Destination?
    var selection: Selection?

    var asksForMore: Bool {
        switch destination {
        case .start, .whole, .row: true
        default: selection != nil
        }
    }
    var waiting: Bool {
        if case .reveal = destination { return true }
        return asksForMore
    }
}

extension TranscriptDocumentController {
    var pendingReveal: TranscriptReveal? {
        get { if case .reveal(let asked) = model.history.destination { return asked }; return nil }
        set {
            if self.pendingReveal != newValue { model.history.destination = newValue.map(TranscriptHistory.Destination.reveal) }
        }
    }

    var pendingPlace: TranscriptPlace? {
        get { if case .place(let place) = model.history.destination { return place }; return nil }
        set { model.history.destination = newValue.map(TranscriptHistory.Destination.place) }
    }

    var unreadRow: Int? {
        get { if case .row(let row) = model.history.destination { return row }; return nil }
        set { model.history.destination = newValue.map(TranscriptHistory.Destination.row) }
    }

    func chooseDestination(findingSpot: Bool = false) {
        if !findingSpot { readerTookOver() }
        if model.history.selection?.moves == true { cancelSelection() }
        if model.history.destination != nil { model.history.destination = nil }
        if handle?.pendingReveal?.session == sessionID { handle?.pendingReveal = nil }
        openedLine = nil
    }

    func withStart(caret: Bool = false, _ action: @escaping TranscriptHistory.Action) {
        chooseDestination()
        if isDrawnWhole, !missesStart { action(); return }
        model.history.destination = .start(caret: caret, action)
        held?.reach(.row(0))
    }

    func selectWhole(moves: Bool, _ select: @escaping @MainActor () -> Bool) {
        chooseDestination()
        cancelSelection()
        if completeDocument { _ = select(); return }
        model.history.selection = .init(moves: moves, select: select)
        reachAll()
    }

    func cancelSelection() {
        if case .start(true, _) = model.history.destination { model.history.destination = nil }
        model.history.openingCopy = nil
        if model.history.selection != nil { model.history.selection = nil }
    }

    var asksForMore: Bool { model.history.asksForMore }

    func settleHistory(_ step: TranscriptPressStep) {
        guard step.issue == nil else { return cancelHistoryCommands() }
        let history = model.history
        if pageRows != nil || completeDocument {
            let copy = history.openingCopy
            history.openingCopy = nil
            if let copy, isExposed { copy() }
            let actions = history.openingActions
            history.openingActions.removeAll()
            for action in actions { action() }
        }
        switch history.destination {
        case .start(_, let action) where isDrawnWhole && !missesStart:
            history.destination = nil
            action()
        case .whole(let action) where completeDocument:
            history.destination = nil
            action()
        case .latest(let message) where !pendingOpen && (pageRows != nil || completeDocument):
            history.destination = nil
            standAtNewest(on: message)
        default: break
        }
        if completeDocument, let selection = history.selection {
            history.selection = nil
            if isExposed, selection.select() { selection.copy?() }
        }
        if !completeDocument, history.selection != nil { reachAll() }
        else if case .whole = history.destination { reachAll() }
        else if shown.blocks.isEmpty || !following && !historyHeightOwed { fillNear() }
    }

    func cancelHistoryCommands() {
        model.history.openingActions.removeAll()
        model.history.destination = nil
        cancelSelection()
        handle?.above.stay()
    }

    func forgetReveal() {
        if pendingReveal != nil { pendingReveal = nil }
    }

    func endGone(_ row: Int) {
        if unreadRow == row {
            unreadRow = nil
            showScroller()
        }
        guard row == 0, case .start = model.history.destination else { return }
        model.history.destination = nil
        showToast("The beginning of this conversation couldn’t be read.")
    }

    func revealMissing() {
        if let asked = pendingReveal, asked.readAnswer { Aloud.answers.dismiss(asked.message, in: sessionID) }
        forgetReveal()
        handle?.above.stay()
        showToast("That message is no longer in this conversation.")
    }

    func revealIfAsked() {
        guard let asked = pendingReveal else { return }
        if let turn = asked.answerTurn, let said = held?.notice?.said, turn == said.id, said.message != asked.message {
            landReveal(asked)
        } else if !pendingOpen, knowsMessage(asked.message) { landReveal(asked) } else { reachHistory() }
    }

    func reachHistory() {
        guard let asked = pendingReveal, !pendingOpen || completeDocument, print != nil, let held, !knowsMessage(asked.message) else { return }
        guard held.live?.id != asked.message else { return }
        guard !held.holds(asked.message) else {
            if isDrawnWhole { revealMissing() }
            return
        }
        guard held.gone != .message(asked.message) else { return revealMissing() }
        held.reach(.message(asked.message))
    }
}
