import AppKit
import NativeAgentShared
import SwiftUI

// Blueprint: | `TranscriptFind.swift` | `TranscriptFind`: what one chat window is looking for, one search at a time as one value (the words, the body's newest answer for them, the place it is at, the jump it still owes, what stopped it): new words replace all of it and end what the old ones had coming; the first jump goes to the newest place when the answer comes and is given up when the user moves by themselves; a conversation that changes underneath only changes the count, asked for again a few times a second at most; a place counts as visited once the transcript stands there, and closing, by Escape too (`FaceEscapes`), leaves the user at the last one visited or takes them back when there was none |

@MainActor @Observable
final class TranscriptFind: FaceEscapeHolder {
    enum Step { case older, newer }

    private struct Search {
        var typed = ""
        var sought: FindWords?
        var answer: TranscriptFindAnswer?
        var spot: TranscriptFindSpot?
        var owes: Jump?
        var issue: String?

        init(_ typed: String = "", spot: TranscriptFindSpot? = nil, owes: Jump? = nil, issue: String? = nil) {
            (self.typed, self.spot, self.owes, self.issue) = (typed, spot, owes, issue)
            sought = FindWords(typed)
        }
    }

    private struct Jump {
        var from: TranscriptFindSpot?
        var step = Step.older
    }

    private struct Home { let place: TranscriptPlace? }

    private(set) var isOpen = false
    private(set) var focusAsked = 0
    private var search = Search()
    @ObservationIgnored weak var controller: TranscriptDocumentController? {
        didSet { if isOpen, controller !== oldValue { controller?.makeFindRoom(TranscriptFindStrip.room) } }
    }
    @ObservationIgnored var hasKeys = false
    @ObservationIgnored private let reads = LatestRead()
    @ObservationIgnored private var asking: Task<Void, Never>?
    @ObservationIgnored private var askedAt: ContinuousClock.Instant?
    @ObservationIgnored private var owesRefresh = false
    @ObservationIgnored private var home: Home?
    @ObservationIgnored private var visited: (typed: String, spot: TranscriptFindSpot)?
    @ObservationIgnored private weak var typist: NSResponder?

    var words: String { search.typed }
    var found: FindWords? { search.issue == nil ? search.sought : nil }
    var spot: TranscriptFindSpot? { search.spot }
    var issue: String? { search.issue }
    var canStep: Bool { search.sought != nil && search.answer.map { $0.total > 0 } != false }
    var isLooking: Bool { found != nil && search.answer == nil }

    var line: String? {
        if let issue { return issue }
        guard found != nil, !isLooking, let answer = search.answer else { return nil }
        guard answer.total > 0 else { return "Nothing found" }
        guard let place = spot.flatMap(answer.place(of:)) else { return "\(answer.total.formatted()) found" }
        return "\((place + 1).formatted()) of \(answer.total.formatted())"
    }

    func open() {
        guard let controller else { return }
        begin(on: controller)
        focusAsked += 1
        if search.answer == nil { ask() }
    }

    func look(for typed: String) {
        guard typed != words else { return }
        seek(Search(typed, owes: Jump()))
    }

    func step(_ step: Step) {
        guard let controller else { return }
        guard search.sought != nil else { return open() }
        begin(on: controller)
        let from = spot ?? resumed
        if let answer = search.answer {
            guard answer.total > 0 else { return }
            return go(Jump(from: from, step: step), in: answer)
        }
        search.issue = nil
        controller.chooseDestination(findingSpot: true)
        search.owes = Jump(from: from, step: step)
        ask()
    }

    func useSelection() {
        guard let controller else { return }
        guard let text = NSApp.keyWindow?.firstResponder as? NSTextView, text.selectedRange().length > 0 else { return open() }
        let picked = (text.string as NSString).substring(with: text.selectedRange())
            .split(whereSeparator: { $0.isNewline || $0 == "\u{2028}" })
            .map { $0.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty }
        guard let picked, let sought = FindWords(picked) else { return open() }
        begin(on: controller)
        let spot = text === controller.textView ? controller.findSpot(at: text.selectedRange().location, for: sought) : nil
        if let spot {
            home = nil
            visited = (picked, spot)
        }
        seek(Search(picked, spot: spot))
    }

    func close() {
        guard isOpen else { return }
        if hasKeys, let window = controller?.textView.window { window.makeFirstResponder(typist ?? controller?.textView) }
        let back = home
        shut()
        if let back { controller?.stand(again: back.place) }
    }

    func closes() -> Bool {
        guard isOpen, !hasKeys || (controller?.textView.window?.firstResponder as? NSTextView)?.hasMarkedText() != true else { return false }
        close()
        return true
    }

    func end() {
        shut()
        visited = nil
    }

    func readerMoved() {
        home = nil
        if search.owes != nil { search.owes = nil }
        if controller?.forgetFindReveal() == true { search.spot = resumed }
    }

    func refresh() {
        guard isOpen, search.sought != nil else { return }
        owesRefresh = true
        ask(again: true)
    }

    func landed(on spot: TranscriptFindSpot, saying passage: String) {
        guard spot == search.spot else { return }
        home = nil
        visited = (words, spot)
        guard let line, let part = search.answer?.part(of: spot) else { return }
        Self.say("\(line), \(part.spoken). \(passage)")
    }

    private var resumed: TranscriptFindSpot? { visited.flatMap { $0.typed == words ? $0.spot : nil } }

    private func begin(on controller: TranscriptDocumentController) {
        guard !isOpen else { return }
        if controller.following { home = Home(place: nil) } else { home = controller.topPlace().map { Home(place: $0) } }
        typist = Self.owner(of: controller.textView.window?.firstResponder)
        isOpen = true
        controller.makeFindRoom(TranscriptFindStrip.room)
        controller.handle?.above.land()
    }

    private func shut() {
        stopAsking()
        home = nil
        typist = nil
        guard isOpen || search.answer != nil else { return }
        isOpen = false
        search = Search(words)
        controller?.dropFind()
    }

    private func seek(_ next: Search) {
        stopAsking()
        if next.owes != nil { controller?.chooseDestination(findingSpot: true) }
        search = next
        controller?.forgetFind()
        ask()
    }

    private func stopAsking() {
        asking?.cancel()
        asking = nil
        owesRefresh = false
    }

    private func ask(again: Bool = false) {
        guard asking == nil, let controller, search.sought != nil else { return }
        asking = Task { [weak self] in await self?.read(from: controller, again: again) }
    }

    private func read(from controller: TranscriptDocumentController, again: Bool) async {
        var waits = again
        do {
            repeat {
                if waits, let askedAt { try await Task.sleep(until: askedAt + .milliseconds(350), clock: .continuous) }
                askedAt = ContinuousClock.now
                owesRefresh = false
                let typed = words, held = search.answer
                _ = try await reads.read({ try await controller.findPlaces(typed, held: held) }, publish: { take($0) })
                guard !Task.isCancelled else { return }
                waits = true
            } while owesRefresh
        } catch {
            guard !Task.isCancelled else { return }
            search = Search(words, issue: error.localizedDescription)
            controller.forgetFind()
        }
        guard !Task.isCancelled else { return }
        asking = nil
    }

    private func take(_ next: TranscriptFindAnswer) {
        if search.issue != nil { search.issue = nil }
        if search.answer != next { search.answer = next }
        if let owed = search.owes {
            search.owes = nil
            guard next.total == 0 else { return go(owed, in: next) }
            Self.say("Nothing found")
        }
        if let spot, next.place(of: spot) == nil {
            controller?.forgetFindReveal()
            search.spot = nil
        }
        controller?.markFound()
    }

    private func go(_ jump: Jump, in answer: TranscriptFindAnswer) {
        let place = switch (jump.from.flatMap(answer.place(of:)), jump.step) {
        case (nil, .older): 0
        case (nil, .newer): answer.total - 1
        case (let place?, .older): (place + 1) % answer.total
        case (let place?, .newer): (place + answer.total - 1) % answer.total
        }
        guard let next = answer.spot(place), let controller else { return }
        search.owes = nil
        search.spot = next
        controller.show(next)
        controller.markFound()
    }

    static func owner(of responder: NSResponder?) -> NSResponder? {
        guard let text = responder as? NSText, text.isFieldEditor else { return responder }
        return text.delegate as? NSResponder
    }

    private static func say(_ words: String) { AccessibilityNotification.Announcement(words).post() }
}
