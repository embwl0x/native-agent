import DeskCore
import Foundation
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `TodaySource+Own.swift` | My day opens the version chosen, the outputs named by the work, or the exchange that left a finding. Each missing piece speaks for itself. |

extension TodaySource {
    static func ownDate(_ item: DeskItem) -> Date? {
        guard item.isPursuit else { return nil }
        return (item.status.isTerminal ? item.closedAt : item.round?.left?.at).flatMap(DeskClock.parseISO)
    }

    mutating func own(_ item: DeskItem, dataRoot: URL, including: (Date) -> Bool) -> JSONValue? {
        guard let at = Self.ownDate(item), including(at) else { return nil }
        let left = item.round?.left
        let key = "own:" + item.handle
        var rows: [JSONValue] = [], name: String?
        let results = item.results
        for (index, result) in results.enumerated() {
            let id = results.count == 1 ? key : key + "/" + String(index)
            let place = Self.place(result, item: item, dataRoot: dataRoot)
            if let open = place.open { keys[id] = .object(["open": .string(open)]) }
            let title = TodayWords.line(place.title, limit: 100)
            if name == nil { name = title }
            if results.count > 1 { rows.append(.object(["key": .string(id), "title": .string(title)])) }
        }
        if results.isEmpty {
            guard let left, left.kind != .made else { return nil }
            if let answer = left.answer { keys[key] = .object(["open": .string("message:" + item.resultExchange(answer))]) }
            else if WorkConversation.isOpen(item.handle, dataRoot: dataRoot) { keys[key] = .object(["open": .string("chat:" + item.workSession)]) }
        }
        let missing = results.count == 1 && keys[key] == nil
        let chosen: Bool
        if case .made? = item.choice { chosen = true } else { chosen = false }
        let kind: DeskLeft.Kind = missing || chosen ? .made : left?.kind ?? .made
        let words = kind == .made ? (results.count > 1 ? "\(results.count) things" : name) : left?.words
        return .object(["key": .string(key), "kind": .string(kind.rawValue), "at": .double(at.timeIntervalSince1970),
            "words": .string(TodayWords.line(words ?? "", limit: 180)), "title": .string(TodayWords.line(item.plainTitle, limit: 120)),
            "missing": .bool(missing), "results": .array(rows)])
    }

    private static func place(_ result: DeskChoice, item: DeskItem, dataRoot: URL) -> (title: String, open: String?) {
        let ref: String, version: Int?
        switch result {
        case .made(let piece, let picked): (ref, version) = (piece, picked)
        case .words(let path) where path.hasPrefix("/"):
            return ((path as NSString).lastPathComponent, "page:work-file/" + item.fileResult(path))
        case .words(let link):
            if let piece = DeskThing.madeRef(link) { (ref, version) = (piece, nil) }
            else if case .page(_, item: let name?)? = FaceLink(link) { return (name, link) }
            else { return ("I can't open this result", nil) }
        }
        return madePlace(ref, version: version, dataRoot: dataRoot)
    }

    static func chosenRow(_ item: DeskItem, dataRoot: URL) -> PartFace.Row? {
        guard item.isPursuit, item.status == .done, case .made(let ref, let number)? = item.choice else { return nil }
        let place = madePlace(ref, version: number, dataRoot: dataRoot)
        let title = place.open == nil ? place.title : "I chose " + place.title
        return .init(id: "chosen", title: title, tone: place.open == nil ? .attention : .quiet, open: place.open)
    }

    static func madePlace(_ ref: String, version: Int?, dataRoot: URL, detail: String? = nil) -> (title: String, open: String?) {
        do {
            let studio = MakeStudio(dataRoot: dataRoot)
            guard let meta = try studio.readMeta(ref), let number = version ?? meta.versions.last?.n, let made = meta.made(number),
                  try VerifiedPath.entryMetadata(studio.checkedFile(ref, made)) != nil else {
                return (version.map { "I can’t find version \($0) in Make." } ?? "I can’t find this piece in Make.", nil)
            }
            let title = detail ?? ("“" + studio.name(meta) + "”" + (version.map { ", version \($0)" } ?? ""))
            return (title, PageFaceKey.madeLink(ref, version: number))
        } catch {
            return (version.map { "I couldn’t read version \($0) in Make." } ?? "I couldn’t read this piece in Make.", nil)
        }
    }
}
