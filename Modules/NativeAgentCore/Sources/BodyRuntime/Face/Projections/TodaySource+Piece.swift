import DeskCore
import Foundation
import MindCore
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `TodaySource+Piece.swift` | A finished Make choice on work the user continued, its exact read, the one completion matter and its place in What changed |

extension TodaySource {
    struct Piece: Sendable, Equatable {
        let matter: Matter
        let key: String
        let at: Date
        let session: String
        let noticePrefix: String

        func represents(_ note: Experience) -> Bool {
            guard note.id.hasPrefix(noticePrefix) else { return false }
            if note.id == matter.id || note.id == noticePrefix + "explicit" { return true }
            guard note.face?.from == "desk", note.face?.row?.tone != .done,
                  let updated = DeskClock.parseISO(String(note.id.dropFirst(noticePrefix.count))) else { return false }
            return updated < at
        }

        static func finished(_ item: DeskItem, root: URL, matching keys: Set<String>? = nil) async throws -> Self? {
            guard item.status == .done, let closed = item.closedAt, let at = DeskClock.parseISO(closed),
                  let turn = item.pursuit?.closedBy, case .made(let ref, let number)? = item.choice else { return nil }
            let owner = ForPerson.at(root), id = item.noticePrefix + closed
            let link = PageFaceKey.madeLink(ref, version: number)
            let key = KnownWord.piecePrefix + SHA256Hex.of(utf8: id + "/" + link)
            if let keys, !keys.contains(key) { return nil }
            let saved = try await owner.matter(id)
            var origin = saved?.evidence.first { $0.source == "continued" }?.id
            if origin == nil { origin = try await item.continuationExchange(in: root) }
            guard let exchange = origin else { return nil }
            let target = DeskThing.made(ref, version: number)
            let matching = saved?.evidence.contains(.init(source: "piece", id: link)) == true
            let seen = item.round.flatMap { round in round.at <= closed ? round.seen.first { $0.shows(target) } : nil }
            var read = item.pursuit?.finished?.readAct ?? seen?.readAct
            if matching { read = read ?? saved?.evidence.first { $0.source == "read" }?.id }
            var unreadable = false
            if read == nil, !matching, saved.map(ForPerson.isUnknown) != false {
                do { read = try await MemoryManagerAct.retainedRead(target, item: item, excluding: nil, dataRoot: root)?.readAct }
                catch {
                    unreadable = true
                    nativeLog("[today] I couldn’t read the acts behind a finished piece: %@", error.localizedDescription)
                }
            }
            var evidence: [Experience.Ref] = [.init(source: "desk", id: item.handle), .init(source: "continued", id: exchange),
                .init(source: "closed", id: turn), .init(source: "piece", id: link)]
            if let read { evidence.append(.init(source: "read", id: read)) }
            let studio = MakeStudio(dataRoot: root)
            let named = (try? studio.readMeta(ref)).map { TodayWords.line(studio.name($0), limit: 70) + " is finished" }
            let title = TodayWords.withoutIDs(named ?? TodayWords.line(item.plainTitle, limit: 90))
            let detail: String
            if read != nil || seen != nil { detail = "I checked version \(number)." }
            else if unreadable { detail = "I chose version \(number). I couldn’t tell whether I checked it." }
            else { detail = "I chose version \(number). I have no record of checking it." }
            let matter = Matter(id: id, form: .done, from: ForPerson.finishedPiece, title: title, summary: detail, open: link, evidence: evidence)
            if saved == nil, !unreadable, (item.notify.level == .quiet && item.parent == nil) || item.notify.isExplicitOnly {
                try await owner.file(matter, doors: [], notice: .inbox)
            }
            return Self(matter: matter, key: key, at: at, session: String(exchange.prefix { $0 != "/" }), noticePrefix: item.noticePrefix)
        }
    }

    mutating func pieceRows(_ choices: [Piece], engine: NativeAgentEngine) async -> [JSONValue] {
        guard !choices.isEmpty else { return [] }
        let root = engine.dataRoot
        let owner = ForPerson.at(root)
        let selected = await engine.desk.faceItem
        let current = ConversationAnchor.currentSessionId(dataRoot: root)
        var rows: [JSONValue] = []
        for piece in choices {
            let matter = piece.matter
            let existing: Experience?
            do { existing = try await owner.matter(matter.id) }
            catch {
                unavailable.append("I couldn’t tell whether you saw “" + matter.title + "”. " + error.localizedDescription)
                continue
            }
            if let existing {
                guard ForPerson.isUnknown(existing) else { continue }
                if matter.evidence.contains(where: { $0.source == "read" && !existing.evidence.contains($0) }) {
                    do { try await owner.file(matter, doors: [], notice: .inbox) }
                    catch { unavailable.append("I couldn’t save my check of “" + matter.title + "”. " + error.localizedDescription) }
                }
            }
            guard let link = matter.open, let made = PageAddress.versionedPiece(link) else { continue }
            let place = Self.madePlace(made.ref, version: made.version, dataRoot: root, detail: matter.summary)
            if let open = place.open { keys[piece.key] = .object(["open": .string(open)]) }
            let onDesk = selected.map { matter.evidence.contains(.init(source: "desk", id: $0)) } == true
            let priority: Int64 = onDesk ? 3 : piece.session == current ? 2 : 1
            pieces.append(piece)
            rows.append(.object(["key": .string(piece.key), "source": .string(matter.from), "title": .string(matter.title),
                "detail": .string(place.title), "at": .double(piece.at.timeIntervalSince1970), "failed": .bool(false),
                "priority": .int(priority)]))
        }
        return rows
    }
}
