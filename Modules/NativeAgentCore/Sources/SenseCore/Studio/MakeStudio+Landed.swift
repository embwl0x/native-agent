import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import Synchronization
// Blueprint: | `MakeStudio+Landed.swift` | Why a piece exists, what was done with each of its versions (attached to a reply, copied, saved out, opened by the user, used to make another, picked over a newer one), kept as facts beside the piece with no score, and the few earlier pieces nearest to a new one with how each landed |

extension MakeStudio {
    public struct Reason: Codable, Sendable, Equatable {
        public var words: String?
        public var item: String?
        public var conversation: String?
        public var day: String?

        public init(words: String? = nil, item: String? = nil, conversation: String? = nil, day: String? = nil) {
            self.words = words; self.item = item; self.conversation = conversation; self.day = day
        }

        func laid(over stood: Reason?) -> Reason? {
            guard let stood else { return self == Reason() ? nil : self }
            guard words != nil || item != nil || day != nil else { return stood }
            return Reason(words: words, item: item, conversation: stood.conversation ?? conversation, day: day)
        }

        var purpose: PiecePurpose { PiecePurpose(words: words, deskItem: item, sessionID: conversation, day: day) }
    }

    public enum Act: String, Codable, Sendable, CaseIterable {
        case attached, copied, savedOut = "saved_out", opened, madeFrom = "made_from", picked

        fileprivate func said(_ times: Int) -> String {
            let often = times == 1 ? "" : times == 2 ? " twice" : " \(times) times"
            switch self {
            case .attached: return "attached to a reply" + often
            case .copied: return "copied" + often
            case .savedOut: return "saved out" + often
            case .opened: return "opened by the user" + often
            case .madeFrom: return "used to make another piece" + often
            case .picked: return "picked over a newer version" + often
            }
        }
    }

    struct Landing: Codable, Sendable, Equatable {
        var version: Int
        var act: Act
        var times: Int
        var last: String
    }

    private func landingsFile(_ ref: String) -> URL { folder(ref).appendingPathComponent("landed.json") }

    func landings(_ ref: String) throws -> [Landing] {
        let data: Data
        do { data = try Data(contentsOf: landingsFile(ref)) } catch CocoaError.fileReadNoSuchFile { return [] }
        return try JSONDecoder().decode([Landing].self, from: data)
    }

    public func landed(_ ref: String, version: Int, _ act: Act) {
        guard ref != Self.tableRef, Self.isRef(ref) else { return }
        do {
            try CredentialFileLock.withLock(root) {
                guard var meta = try readMeta(ref), meta.made(version) != nil else { return }
                if act != .opened, act != .madeFrom { try stand(version, in: &meta) }
                guard let newest = meta.versions.last else { return }
                var rows = try landings(ref)
                let picks = version < newest.n && act != .opened && act != .madeFrom
                let done: [Act] = picks ? [act, .picked] : [act]
                let now = NativeTimestampFormat.sixDigitUTCOffset(Date())
                for each in done {
                    if let index = rows.firstIndex(where: { $0.version == version && $0.act == each }) {
                        rows[index].times += 1
                        rows[index].last = now
                    } else { rows.append(Landing(version: version, act: each, times: 1, last: now)) }
                }
                try DurableFiles.writeDataAtomicDurable(JSONEncoder().encode(rows), to: landingsFile(ref))
            }
        } catch { nativeLog("Make landing: %@", error.localizedDescription) }
    }

    package func landedWords(_ meta: Meta) -> String {
        landedWords(meta, rows: try? landings(meta.ref))
    }

    func landedWords(_ meta: Meta, rows: [Landing]?) -> String {
        guard let rows else { return "what became of it could not be read" }
        let hands = meta.versions.count { $0.personEditOf != nil }
        let said = Act.allCases.compactMap { act -> String? in
            let times = rows.reduce(0) { $1.act == act ? $0 + $1.times : $0 }
            return times == 0 ? nil : act.said(times)
        } + (hands == 0 ? [] : ["changed by the user's own hand" + (hands == 1 ? "" : " \(hands) times")])
        return said.isEmpty ? "nothing is recorded of what became of it" : said.joined(separator: "; ")
    }

    package func nearest(to words: String, type: String?, except ref: String?) -> [StudioPiece] {
        func tokens(_ text: String) -> Set<String> {
            Set(text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
                .split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init).filter { $0.count > 3 })
        }
        let asked = tokens(words), kind = type.map { Self.kindWord(type: $0) }
        guard !asked.isEmpty, let refs = try? shelfRefs() else { return [] }
        var near: [(shared: Int, same: Bool, created: String, meta: Meta)] = []
        for other in refs where other != Self.tableRef && other != ref {
            guard let meta = try? readMeta(other), let newest = meta.versions.last else { continue }
            var said: [String] = [name(meta)]
            if let why = meta.reason?.words { said.append(why) }
            for version in meta.versions.suffix(5) { said += [version.prompt, version.filename].compactMap { $0 } }
            let theirs = tokens(said.joined(separator: " ")), shared = asked.intersection(theirs).count
            guard shared * 2 > min(asked.count, theirs.count) else { continue }
            near.append((shared, kind == Self.kindWord(type: Self.fileType(url(other, newest))), newest.created, meta))
        }
        near.sort { $0.shared != $1.shared ? $0.shared > $1.shared : $0.same != $1.same ? $0.same : $0.created > $1.created }
        return near.prefix(3).map { found in
            var row = StudioPiece(ref: found.meta.ref, version: found.meta.versions.last?.n)
            row.name = name(found.meta)
            row.created = found.created
            row.versionCount = found.meta.versions.count
            row.for = found.meta.reason?.purpose
            row.landed = landedWords(found.meta)
            return row
        }
    }
}
