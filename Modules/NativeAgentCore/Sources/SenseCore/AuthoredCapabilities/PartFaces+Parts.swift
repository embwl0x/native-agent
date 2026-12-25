import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `PartFaces+Parts.swift` | A standing page read by its parts (`PagePart`: one owner's sections, its place among them, and what changes it): every part is read, fails, retries and is read again alone, what is read shows at once, a part still being read or failed holds its place by its own row (Try again on it), and an act on a row reads again only the part that row stands in (when a part is read: `PartFaces+Looks`); a part whose source changed (`changed`) gives the section holding its opened rows a new revision, so an open item is read again and a closed one is not |

extension PartFaces {
    public struct PagePart: Sendable {
        public let id: String
        public let name: String
        public let home: PartFace.Section
        let also: [PartFace.Section]
        public let paths: [URL]
        public let notifications: [Notification.Name]
        let signalled: Bool
        let renew: (@Sendable () async -> Void)?
        let read: @Sendable () async throws -> [PartFace.Section]

        public init(_ id: String, _ name: String, in section: String, _ title: String?, also: [PartFace.Section] = [],
                    paths: [URL] = [], notifications: [Notification.Name] = [], signalled: Bool = true,
                    renew: (@Sendable () async -> Void)? = nil, read: @escaping @Sendable () async throws -> [PartFace.Section]) {
            self.id = id; self.name = name; home = .init(id: section, title: title, style: .list, rows: [])
            self.also = also; self.paths = paths; self.notifications = notifications; self.signalled = signalled; self.renew = renew; self.read = read
        }

        func standing(_ row: PartFace.Row) -> [PartFace.Section] {
            var section = home
            section.rows = [row]
            return [section]
        }
    }

    public struct StillReading: Error { public init() {} }

    struct PartedPage {
        let title: String
        let line: String?
        let parts: [PagePart]
        let gates: [String: LatestRead]
        var readings: [String: [PartFace.Section]] = [:]
        var changes: [String: String] = [:]

        func face() -> PartFace {
            var sections = parts.flatMap { [$0.home] + $0.also }.reduce(into: [PartFace.Section]()) { homes, home in
                if !homes.contains(where: { $0.id == home.id }) { homes.append(home) }
            }
            for part in parts {
                let read = readings[part.id] ?? part.standing(.init(id: part.id, title: part.name, tone: .quiet, running: true))
                for var section in read where !section.rows.isEmpty || section.block != nil {
                    if section.allRows.contains(where: { $0.expands == true }) { section.revision = changes[part.id] }
                    guard let place = sections.firstIndex(where: { $0.id == section.id }) else { sections.append(section); continue }
                    sections[place].rows += section.rows
                    if let folded = section.folded { sections[place].folded = folded }
                    if let block = section.block { sections[place].block = block }
                    let revisions = [sections[place].revision, section.revision].compactMap { $0 }
                    sections[place].revision = revisions.isEmpty ? nil : revisions.joined(separator: " ")
                    let footers = [sections[place].footer, section.footer].compactMap { $0 }
                    sections[place].footer = footers.isEmpty ? nil : footers.joined(separator: "\n")
                }
            }
            return .standing(title: title, line: line, sections: sections.filter { !$0.rows.isEmpty || $0.block != nil })
        }

        func part(holding row: String) -> String? {
            parts.first { part in readings[part.id]?.contains { $0.allRows.contains { $0.id == row } } == true }?.id
        }
    }

    nonisolated static let readAgain = "page.read_again"

    public nonisolated static func tryAgain(_ part: String, beside: Bool = false) -> PartFace.Action {
        .init(id: "read-again", label: "Try again", role: beside ? nil : .primary, call: .init(readAgain, ["part": .string(part)]), aside: beside ? true : nil)
    }

    public func register(page id: String, title: String, line: String? = nil, parts: [PagePart]) {
        parted[id] = PartedPage(title: title, line: line, parts: parts,
                                gates: Dictionary(uniqueKeysWithValues: parts.map { ($0.id, LatestRead()) }))
        unsignalled.formUnion(parts.filter { !$0.signalled }.map { Unit(page: id, part: $0.id) })
        claimStem(id)
    }

    func again(page id: String, part: String) async -> PartFaceSnapshot? {
        await parted[id]?.parts.first { $0.id == part }?.renew?()
        return await refresh(page: id, part: part)
    }

    func refresh(page id: String, holding row: String) async -> PartFaceSnapshot? {
        await refresh(page: id, part: parted[id]?.part(holding: row))
    }

    func read(part name: String, page id: String) async -> Bool {
        guard let gate = parted[id]?.gates[name], let part = parted[id]?.parts.first(where: { $0.id == name }) else { return false }
        do {
            return try await gate.read({ try await Self.sections(of: part) }, publish: { reading in
                parted[id]?.readings[part.id] = reading.sections
                show(id)
            }).ready
        } catch { return false }
    }

    @concurrent nonisolated private static func sections(of part: PagePart) async throws -> (sections: [PartFace.Section], ready: Bool) {
        do { return (try await part.read(), true) }
        catch is CancellationError { throw CancellationError() }
        catch let unread as StillReading { throw unread }
        catch {
            return (part.standing(.init(id: part.id, title: part.name, detail: "I couldn't read this. " + error.localizedDescription, tone: .failed,
                actions: [tryAgain(part.id)])), false)
        }
    }

    func show(_ id: String) {
        guard let face = parted[id]?.face() else { return }
        let epoch = UInt64(Date().timeIntervalSince1970 * 1000)
        gate(id).write {
            publish(.init(part: id, version: "native", sourceEpoch: epoch, status: .ready, face: face, error: nil, owed: false), page: id,
                    source: Source(part: id, epoch: epoch, input: .null, unavailable: nil, owed: false, native: true))
        }
    }
}
