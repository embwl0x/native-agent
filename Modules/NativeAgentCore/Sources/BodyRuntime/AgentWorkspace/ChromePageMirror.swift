import Foundation
import Synchronization
import MacNerves
// Blueprint: | `ChromePageMirror.swift` | Retain mirrored Chrome tabs, whether a tab is still open only to be read (`openToRead`, `claimToClose`: any use of it in between keeps it), and resolve rows by number, name, role and nearby words |

public enum ChromePageMirror {
    public struct Place: Sendable, Equatable {
        public let frame: Int64, document: String
        public let origin: String?, path: String?, key: String?, name: String, section: String
        public init(frame: Int64, document: String, origin: String?, path: String?, key: String?, name: String, section: String) {
            self.frame = frame; self.document = document; self.origin = origin; self.path = path; self.key = key; self.name = name; self.section = section
        }
        var form: String { "\(frame)\u{0}\(document)\u{0}\(path ?? "")" }
    }

    public struct Row: Sendable, Equatable {
        public let node: String, role: String, label: String
        public let number: String?
        let renderedNumber: String?
        public let acts: Set<String>
        public let actionBlock: ActionBlock?
        public let names: [String]
        public let nearby: String?, accountContext: String?
        public let element: String?
        public let place: Place?
        public init(node: String, role: String, label: String, acts: Set<String>, number: String? = nil, renderedNumber: String? = nil,
                    actionBlock: ActionBlock? = nil, names: [String] = [], nearby: String? = nil, accountContext: String? = nil,
                    element: String? = nil, place: Place? = nil) {
            self.node = node; self.role = role; self.label = label; self.acts = acts; self.number = number
            self.renderedNumber = renderedNumber ?? number
            self.actionBlock = actionBlock; self.names = names; self.nearby = nearby; self.accountContext = accountContext
            self.element = element; self.place = place
        }
        var identity: String? { element.map { (place?.document ?? "") + "/" + $0 } }
    }

    public struct ActionBlock: Sendable, Equatable {
        public let code: String, reason: String
        public init(code: String, reason: String) { self.code = code; self.reason = reason }
    }

    public struct Page: Sendable {
        public let tab: Int64
        public let title: String, url: String, snapshotID: String, text: String
        public let rows: [Row]
        let scope: String?, document: String?, sequence: Int64?
        public let at: Date
        public init(tab: Int64, title: String, url: String, snapshotID: String, text: String, rows: [Row],
                    scope: String? = nil, document: String? = nil, sequence: Int64? = nil, at: Date = Date()) {
            self.tab = tab; self.title = title; self.url = url; self.snapshotID = snapshotID
            self.text = text; self.rows = rows; self.at = at
            self.scope = scope; self.document = document; self.sequence = sequence
        }
    }

    private struct State {
        var pages: [String: [Int64: Page]] = [:]
        var closed: Set<Int64> = []
        var openedToRead: [Int64: UUID] = [:]
    }
    private static let state = Mutex(State())

    public static func publish(_ page: Page, dataRoot: URL, session: String?) {
        let who = dataRoot.standardizedFileURL.path + "\u{0}" + (session ?? "")
        state.withLock { state in
            state.pages[who, default: [:]][page.tab] = page
            if let saved = state.pages[who], saved.count > 16,
               let oldest = saved.values.min(by: { $0.at < $1.at }) {
                state.pages[who]?[oldest.tab] = nil
            }
            if state.pages.count > 64, let oldest = state.pages.keys.filter({ $0 != who }).min(by: {
                (state.pages[$0]?.values.map(\.at).max() ?? .distantPast) < (state.pages[$1]?.values.map(\.at).max() ?? .distantPast)
            }) { state.pages[oldest] = nil }
        }
    }

    public static func page(tab: Int64?, dataRoot: URL, session: String?) -> Page? {
        let who = dataRoot.standardizedFileURL.path + "\u{0}" + (session ?? "")
        guard let id = tab ?? ChromeConversationTabs.of(dataRoot).current(session) else { return nil }
        return state.withLock { $0.pages[who]?[id] }
    }

    public static func forget(tab: Int64, snapshotID: String? = nil) {
        state.withLock { state in
            for who in Array(state.pages.keys) where snapshotID == nil || state.pages[who]?[tab]?.snapshotID == snapshotID {
                state.pages[who]?[tab] = nil
            }
        }
    }

    public static func tabClosed(_ id: Int64) {
        forget(tab: id)
        state.withLock { state in if state.closed.count > 256 { state.closed = [] }; state.closed.insert(id); state.openedToRead[id] = nil }
    }
    public static func openToRead(_ id: Int64) -> UUID {
        let reading = UUID()
        state.withLock { state in state.openedToRead[id] = reading }
        return reading
    }
    public static func reading(_ id: Int64) -> UUID? { state.withLock { state in state.openedToRead[id] } }
    public static func claimToClose(_ id: Int64, _ reading: UUID) -> Bool {
        state.withLock { state in
            guard state.openedToRead[id] == reading else { return false }
            state.openedToRead[id] = nil
            return true
        }
    }
    public static func usedBeyondReading(_ id: Int64) { state.withLock { state in state.openedToRead[id] = nil } }
    public static func isClosed(_ id: Int64) -> Bool { state.withLock { state in state.closed.contains(id) } }
    public static func tabLive(_ id: Int64) { state.withLock { state in _ = state.closed.remove(id) } }

    public enum Match: Equatable {
        case row(Row), none, ambiguous([Row]), near([Row])
        public var row: Row? { if case .row(let row) = self { row } else { nil } }
    }

    public static func find(_ target: String, wants: Set<String>, in page: Page, role: String? = nil, nearby: String? = nil) -> Match {
        let (exact, near) = matches(target, wants: wants, in: page, seen: page, role: role, nearby: nearby)
        if let only = exact.first { return exact.count == 1 ? .row(only) : .ambiguous(exact) }
        return near.isEmpty ? .none : .near(near)
    }

    static func matches(_ target: String, wants: Set<String>, in page: Page, seen: Page, admitsDisabled: Bool = false,
                        role: String? = nil, nearby: String? = nil) -> (exact: [Row], near: [Row]) {
        func accepts(_ row: Row) -> Bool {
            wants.isEmpty || !wants.isDisjoint(with: row.acts) || (admitsDisabled && row.role == "button" && row.actionBlock?.code == "node_disabled")
        }
        let raw = target.trimmingCharacters(in: .whitespacesAndNewlines)
        if !raw.isEmpty, raw.allSatisfy(\.isNumber) {
            guard let shown = seen.rows.first(where: { $0.number == raw && accepts($0) }) else { return ([], []) }
            return seen.snapshotID == page.snapshotID ? ([shown], []) : (again(shown, from: seen, in: page).filter(accepts), [])
        }
        let wanted = norm(raw)
        guard !wanted.isEmpty else { return ([], []) }
        let able = page.rows.filter(accepts)
        let exact = able.filter { row in ([row.label] + row.names).contains { norm($0) == wanted } }
        let qualified = exact.filter { row in
            if let role, row.role.lowercased() != role { return false }
            if let nearby, row.nearby?.lowercased().contains(nearby) != true { return false }
            return true
        }
        if !qualified.isEmpty { return (qualified, []) }
        if !exact.isEmpty { return ([], exact) }
        let words = Set(wanted.split(separator: " "))
        let close = able.filter { row in
            ([row.label] + row.names).contains {
                let label = norm($0)
                return label.contains(wanted) || !words.isDisjoint(with: label.split(separator: " "))
            }
        }
        return ([], close)
    }

    static func again(_ old: Row, from read: Page, in page: Page) -> [Row] {
        if let element = old.element, let place = old.place,
           let same = page.rows.first(where: { $0.element == element && $0.place?.document == place.document }) {
            return same.place?.key == place.key && same.place?.section == place.section && title(same) == title(old) ? [same] : []
        }
        guard let wanted = title(old), address(read.url) == address(page.url), old.place?.origin != "null" else { return [] }
        return page.rows.filter {
            $0.role == old.role && title($0) == wanted && $0.place?.frame == old.place?.frame && $0.place?.origin == old.place?.origin
                && $0.place?.key == old.place?.key && $0.place?.section == old.place?.section
        }
    }

    private static func title(_ row: Row) -> String? {
        guard !row.acts.isDisjoint(with: ["fill", "clear", "select", "set_checked"]) else { return norm(row.label) }
        return row.names.count == 2 && row.names[0] == row.names[1] ? nil : row.names.first.map(norm)
    }

    private static func address(_ url: String) -> String { String(url.prefix { $0 != "?" && $0 != "#" }) }

    static func together(_ candidates: [[Row]], submits: Bool) -> [Row]? {
        guard candidates.allSatisfy({ !$0.isEmpty }) else { return nil }
        if candidates.allSatisfy({ $0.count == 1 }) { return candidates.map { $0[0] } }
        func chosen(_ group: (Row) -> String) -> [Row]? {
            let whole = Set(candidates.joined().map(group)).compactMap { key -> [Row]? in
                let rows = candidates.enumerated().compactMap { index, rows -> Row? in
                    let inside = rows.filter { group($0) == key }
                    if inside.count == 1 { return inside[0] }
                    return inside.isEmpty && submits && index == candidates.count - 1 && rows.count == 1 ? rows[0] : nil
                }
                return rows.count == candidates.count ? rows : nil
            }
            return whole.count == 1 ? whole[0] : nil
        }
        if let form = chosen({ $0.place?.form ?? "" }) { return form }
        guard Set(candidates.dropLast(submits ? 1 : 0).joined().map { $0.place?.form ?? "" }).count <= 1 else { return nil }
        return chosen { ($0.place?.form ?? "") + "\u{0}" + ($0.place?.section ?? "") }
    }

    public static func named(_ rows: [Row]) -> String {
        rows.prefix(6).map { row -> String in
            var place: [String] = []
            if let nearby = row.nearby, !nearby.isEmpty { place.append(String(nearby.prefix(100))) }
            if let form = row.place?.name, !form.isEmpty { place.append("form \"\(form.prefix(40))\"") }
            if let section = row.place?.section, !section.isEmpty, section != row.place?.name, row.nearby?.contains(section) != true { place.append("under \"\(section.prefix(40))\"") }
            let number = row.number.map { "row " + $0 + " " } ?? ""
            let name = number + row.role + " \"" + String(row.label.prefix(60)) + "\""
            return place.isEmpty ? name : name + " (" + place.joined(separator: ", ") + ")"
        }.joined(separator: ", ") + (rows.count > 6 ? " and \(rows.count - 6) more" : "")
    }

    public static func norm(_ text: String) -> String {
        text.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
            .trimmingCharacters(in: CharacterSet(charactersIn: " :*"))
    }
}
