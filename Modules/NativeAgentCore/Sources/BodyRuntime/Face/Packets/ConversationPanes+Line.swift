import Foundation
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `ConversationPanes+Line.swift` | The line a view rests as (`line`): the words and tone its face gives, or its first figure; the end of the turn whose record it reads and a subject that is gone, both done; and a needed read that failed or went stale saying so in place of any value. Attention or failed is news until the user has read it or sent it back (`heard`): read, it is news again once the view has been read calm; sent back, that tone is never news again in that showing until the user opens it. A line that turns done ends a view the agent shows for its work: in its conversation at once, in the card once it is read, on the desktop unless the user took it out |

extension ConversationPanes {
    struct Heard: Codable, Sendable, Equatable {
        var tone: PartFace.Tone
        var byHand: Bool
    }

    static func line(_ pane: Pane, _ face: PartFace, at now: Date) -> ViewLine {
        if pane.failure != nil { return ViewLine(unavailable: "I can’t draw this now") }
        if pane.subject != nil, pane.results[Subject.name]?.gone == true {
            return ViewLine(words: "It is no longer there", tone: .done, news: false)
        }
        let answer = pane.stood?.answer
        for (name, read) in pane.reads.sorted(by: { $0.key < $1.key }) {
            if let answer, !answer.unknown.contains(name), answer.facts[name] == nil { continue }
            guard let outcome = pane.results[name], outcome.error != nil || outcome.stale(every: read.every, at: now) else { continue }
            guard let good = outcome.good else { return ViewLine(unavailable: "No answer yet") }
            let day = Calendar.current.isDate(good, inSameDayAs: now)
            return ViewLine(unavailable: "No answer since " + good.formatted(date: day ? .omitted : .abbreviated, time: .shortened))
        }
        let drawn = pane.results[Subject.name]?.drawn
        let result = [face.line, face.leadingFigure, drawn?.line].compactMap { $0 }.first { !$0.isEmpty } ?? ""
        let words = PartFace.plain(result)
        let tone = face.tone ?? drawn?.tone ?? .plain
        if let answer {
            if answer.stands { return ViewLine(words: words, tone: .done, news: false) }
            if tone == .done { return ViewLine(words: words, tone: .live, news: false) }
        }
        switch tone {
        case .attention, .failed, .done:
            return ViewLine(words: words, tone: tone, news: tone != .done && pane.heard?.tone != tone)
        case .plain, .quiet, .live:
            return ViewLine(words: words, tone: answer == nil && recordEnded(pane) ? .done : tone, news: false)
        }
    }

    static func lineWords(_ pane: Pane, _ face: PartFace) -> String {
        let line = line(pane, face, at: Date())
        let preview = line.words.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        let words = TextClipping.ellipsized(preview, ViewLine.limit)
        return "Its line now" + (words.isEmpty ? " says nothing (give the face a line)" : ": \u{201C}\(words)\u{201D}") + ", tone \(line.tone.rawValue)."
    }

    private static func recordEnded(_ pane: Pane) -> Bool {
        pane.reads.contains { name, read in
            TurnRecord.names(read.action) && pane.results[name]?.value?.objectValue?["state"] == .string("ended")
        }
    }

    func heard(_ view: ShownView, in session: String, line: ViewLine, sentBack: PartFace.Tone? = nil) async {
        guard let pane = current(session, view.pane), pane.showing.id == view.showing else { return }
        await heard(pane.showing, line: line, sentBack: sentBack)
    }

    func heard(_ showing: Showing, line: ViewLine, sentBack: PartFace.Tone?) async {
        guard var pane = holding(showing), pane.showing.state.live,
              pane.showing.state.host == .card, line.unavailable != true, pane.line == line else { return }
        guard pane.drawnFrom != nil else {
            held[pane.key]?.told = (line, sentBack)
            return
        }
        guard let face = try? shown(pane), Self.line(pane, face, at: Date()) == line else { return }
        if line.tone == .done {
            guard pane.until == .done else { return }
            await end(pane.showing)
            return
        }
        let tone = sentBack ?? line.tone, byHand = sentBack != nil
        if tone == .attention || tone == .failed { pane.heard = Heard(tone: tone, byHand: byHand) }
        else if let heard = pane.heard, byHand || !heard.byHand, line.calm { pane.heard = nil }
        else { return }
        held[pane.key] = pane
        remember(pane)
        await publish(pane.showing)
    }

    func turned(_ showing: Showing) async {
        guard let pane = holding(showing), pane.line?.tone == .done, pane.until == .done, pane.showing.state.live else { return }
        switch pane.showing.state.host {
        case nil: await finish(pane.showing, leaves: false)
        case .card?: return
        case .desktop?, .work?: if !pane.taken { await finish(pane.showing, leaves: true) }
        }
    }
}
