import Foundation
import NativeAgentShared
// Blueprint: | `HeldPrint.swift` | `HeldPrint`: one page's print of what is held of a conversation: its rows given to the press as they change, words added to the row being written on their own, its layout and its end told in order, and what is next after the version the page shows; Shotgun is given the last ten said and what waits on the user |

@MainActor
final class HeldPrint {
    let id: UUID
    private let held: HeldConversation
    private let presentation: String
    private let openingParagraphs: Int
    private let openingAt: String?
    private let press: TranscriptPress<HeldRow>
    private let opened: Task<Void, Never>
    private var laid: Task<Void, Never>?
    private var giving: Task<Void, Never>?
    private var owed = false
    private var given: (rows: Int, live: HeldRow?)?

    init(_ held: HeldConversation, presentation: String, openingParagraphs: Int, openingAt: String? = nil, geometry: TranscriptReaderGeometry,
         press: TranscriptPress<HeldRow>) {
        (id, self.held, self.presentation, self.press) = (geometry.reader, held, presentation, press)
        (self.openingParagraphs, self.openingAt) = (openingParagraphs, openingAt)
        opened = Task { await press.openReader(geometry, render: TranscriptRenderer.prepare) }
    }

    var next: @Sendable (Int) async -> TranscriptPressStep? {
        { [id, press, opened] version in
            await opened.value
            return await press.next(reader: id, after: version)
        }
    }

    func give() {
        owed = true
        guard giving == nil else { return }
        giving = Task { [weak self] in
            while !Task.isCancelled, let self, self.owed {
                self.owed = false
                await self.giveHeld()
            }
            self?.giving = nil
        }
    }

    func resize(_ geometry: TranscriptReaderGeometry) {
        let before = laid ?? opened, press = press
        laid = Task {
            await before.value
            await press.resize(geometry)
        }
    }

    func revealed(row: String) {
        Task { [id, press] in await press.revealed(reader: id, rowID: row) }
    }

    func close() {
        giving?.cancel()
        Task { [id, press, giving, laid = laid ?? opened] in
            await giving?.value
            await laid.value
            await press.remove(reader: id)
            if MemoryPressureSense.isShort { await press.forgetSessions(except: []) }
        }
    }

    private func giveHeld() async {
        guard held.isHeld else { return }
        await opened.value
        let rows = held.rowsStamp, live = held.live
        if let given, given.rows == rows, given.live == live { return }
        if let given, given.rows == rows, let was = given.live, let live, was.grows(into: live),
           await press.live(reader: id, rowID: live.id, text: live.content) {
            self.given?.live = live
            return
        }
        guard !Task.isCancelled else { return }
        let input = await Self.input(held.session, presentation: presentation, stretches: held.said, above: held.above, live: live,
                                     openingParagraphs: openingParagraphs, openingAt: openingAt, page: rows)
        guard !Task.isCancelled else { return }
        given = (rows, live)
        await press.update(reader: id, input: input)
    }

    @concurrent private static func input(_ session: String, presentation: String, stretches: [HeldStretch], above: [TranscriptQuietLine], live: HeldRow?,
                                          openingParagraphs: Int, openingAt: String?, page: Int) async -> TranscriptPressInput<HeldRow> {
        let brief = presentation == "shotgun" ? stretches.last.map { [HeldStretch(apart: 0, rows: latest($0.rows, live: live))] } ?? [] : nil
        return TranscriptPressInput(session: session, presentation: presentation, stretches: brief ?? stretches, above: brief == nil ? above : [],
                                    live: live, openingParagraphs: openingParagraphs, openingAt: openingAt, pageRows: page)
    }

    private nonisolated static func latest(_ rows: [HeldRow], live: HeldRow?) -> [HeldRow] {
        let said = rows.reversed().lazy.filter { ($0.role == "user" || $0.role == "assistant") && $0.id != live?.id }
        let shown = Set(said.prefix(live == nil ? 10 : 9).map(\.id))
        return rows.filter { shown.contains($0.id) || $0.id == live?.id || $0.waitsOnUser || $0.standsAlone }
    }
}

extension HeldRow {
    func grows(into next: HeldRow) -> Bool {
        guard id == next.id, content != next.content else { return false }
        var grown = self
        grown.record.content = next.record.content
        return grown == next
    }

    var waitsOnUser: Bool {
        record.face?.asks == true || things.contains { thing in
            thing.kind == "card" && thing.card?.allRows.contains { $0.tone == .attention || thing.secureCard != nil && $0.tone == .failed } == true
        }
    }
}
