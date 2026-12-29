import Foundation
import Synchronization
// Blueprint: | `PartFaceSnapshot.swift` | Wire snapshot, its source changes and the drawing with keyed levers merged once |

public struct PartFaceSnapshot: FaceValue {
    public enum Status: String, Codable, Sendable { case ready, unavailable, failed }
    public let part: String
    public let version: String?
    public var sourceEpoch: UInt64
    public let status: Status
    public let face: PartFace?
    public let error: PartCallError?
    public let owed: Bool
    public let levers: [PartFace.Section]?
    public let keyLevers: [PartFace.Section]?
    public let presentingTurn: String?
    public let leaving: Bool?
    public let glass: GlassLook?
    public let host: ViewHost?
    public let line: ViewLine?
    public var pageRevision: String?
    public var readingSources: [String: [String]] = [:]
    private enum CodingKeys: String, CodingKey {
        case part, version, sourceEpoch, status, face, error, owed, levers, keyLevers, presentingTurn, leaving, glass, host, line, pageRevision
    }
    public init(part: String, version: String?, sourceEpoch: UInt64, status: Status, face: PartFace?, error: PartCallError?, owed: Bool,
                levers: [PartFace.Section]? = nil, keyLevers: [PartFace.Section]? = nil, pageRevision: String? = nil,
                presentingTurn: String? = nil, leaving: Bool? = nil, glass: GlassLook? = nil,
                host: ViewHost? = nil, line: ViewLine? = nil) {
        self.part = part; self.version = version; self.sourceEpoch = sourceEpoch
        self.status = status; self.face = face; self.error = error; self.owed = owed; self.levers = levers; self.keyLevers = keyLevers
        self.pageRevision = pageRevision
        self.presentingTurn = presentingTurn
        self.leaving = leaving
        self.glass = glass
        self.host = host
        self.line = line
    }

    public func sources(in sections: [PartFace.Section]) -> [String] {
        guard !readingSources.isEmpty else { return [] }
        let keys = sections.flatMap { section -> [String] in
            if let block = section.block {
                return block.text?.isEmpty == false || block.alt?.isEmpty == false || block.chart != nil || block.canvas != nil ? [block.key] : []
            }
            return section.folded == true ? [] : section.allRows.map(\.id)
        }
        return Array(Set(keys.flatMap { readingSources[$0] ?? [] })).sorted()
    }

    public func changes(since held: PartFaceSnapshot?) -> String {
        guard let held else { return part + ":new" }
        var names: [String] = []
        if held.status != status { names.append("status") }
        if held.face != face {
            let before = held.face?.allRows ?? [], now = face?.allRows ?? []
            let earlier = Dictionary(before.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            let moved = now.filter { earlier[$0.id] != $0 }.count + max(0, before.count - now.count)
            names.append("face(\(moved)/\(now.count))")
        }
        if held.levers != levers { names.append("levers") }
        if held.keyLevers != keyLevers { names.append("keyLevers") }
        if held.owed != owed { names.append("owed") }
        if held.error != error { names.append("error") }
        if held.readingSources != readingSources { names.append("sources") }
        if held.presentingTurn != presentingTurn { names.append("turn") }
        if held.glass != glass { names.append("glass") }
        if held.leaving != leaving { names.append("leaving") }
        if held.host != host { names.append("host") }
        if held.line != line { names.append("line") }
        if held.version != version { names.append("version") }
        if held.sourceEpoch != sourceEpoch { names.append("epoch") }
        return part + ":" + (names.isEmpty ? "revision" : names.joined(separator: ","))
    }

    private let once = FaceOnce()
    public var drawnFace: PartFace? { once.face(riding) }

    private func riding() -> PartFace? {
        guard status == .ready, let face else { return nil }
        let stemRows = (keyLevers ?? []).flatMap(\.allRows)
        guard !stemRows.isEmpty else { return face }
        let riding = Dictionary(stemRows.map { ($0.id, $0.actions ?? []) }, uniquingKeysWith: +)
        let leading = Dictionary(stemRows.compactMap { row in row.open.map { (row.id, $0) } }, uniquingKeysWith: { first, _ in first })
        let subjects = Dictionary(stemRows.map { ($0.id, $0.title) }, uniquingKeysWith: { first, _ in first })
        let drawn = Set(face.allRows.map(\.id))
        func ridingRow(_ row: PartFace.Row) -> PartFace.Row {
            var result = row
            result.rows = row.rows.map { $0.map(ridingRow) }
            result.open = row.open ?? leading[row.id]
            guard let levers = riding[row.id], !levers.isEmpty else { return result }
            let named = subjects[row.id].flatMap { $0 == row.title ? nil : $0 }
            result.actions = (row.actions ?? []) + levers.map { lever in
                named.map { PartFace.Action(id: lever.id, label: lever.label + " \u{201C}" + $0 + "\u{201D}", role: lever.role,
                    doors: lever.doors, call: lever.call, open: lever.open, unavailable: lever.unavailable, aside: lever.aside, confirm: lever.confirm) } ?? lever
            }
            return result
        }
        var sections = face.sections.map { section in
            var drawn = section
            drawn.rows = section.rows.map(ridingRow)
            return drawn
        }
        sections += (keyLevers ?? []).compactMap { section in
            func missingRows(_ rows: [PartFace.Row]) -> [PartFace.Row] {
                rows.flatMap { row in
                    if !drawn.contains(row.id) { return [row] }
                    return missingRows(row.rows ?? [])
                }
            }
            let missing = missingRows(section.rows)
            guard !missing.isEmpty else { return nil }
            var drawn = section
            drawn.id = "stem:" + section.id
            drawn.rows = missing
            drawn.folded = true
            drawn.footer = nil
            return drawn
        }
        var drawnFace = face
        drawnFace.sections = sections
        return drawnFace
    }
}

private final class FaceOnce: Sendable, Equatable {
    private let made = Mutex<PartFace??>(nil)

    func face(_ make: () -> PartFace?) -> PartFace? {
        if let made = made.withLock({ $0 }) { return made }
        let face = make()
        made.withLock { $0 = .some(face) }
        return face
    }

    static func == (lhs: FaceOnce, rhs: FaceOnce) -> Bool { true }
}
