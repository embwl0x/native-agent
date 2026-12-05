import Foundation
import Synchronization
// Blueprint: | `ChromePageMirror.swift` | Retain mirrored Chrome tabs and resolve exact page rows |

public enum ChromePageMirror {
    public struct Option: Sendable, Equatable {
        public let label: String, value: String
        public init(label: String, value: String) { self.label = label; self.value = value }
    }

    public struct Row: Sendable, Equatable {
        public let node: String, role: String, label: String
        public let number: String?
        public let acts: Set<String>
        public let options: [Option]
        public let actionBlock: ActionBlock?
        public init(node: String, role: String, label: String, acts: Set<String>, options: [Option], number: String? = nil,
                    actionBlock: ActionBlock? = nil) {
            self.node = node; self.role = role; self.label = label; self.acts = acts; self.options = options; self.number = number
            self.actionBlock = actionBlock
        }
    }

    public struct ActionBlock: Sendable, Equatable {
        public let code: String, reason: String
        public init(code: String, reason: String) { self.code = code; self.reason = reason }
    }

    public struct Page: Sendable {
        public let tab: Int64
        public let title: String, url: String, snapshotID: String, text: String
        public let rows: [Row]
        public let at: Date
        public init(tab: Int64, title: String, url: String, snapshotID: String, text: String, rows: [Row], at: Date = Date()) {
            self.tab = tab; self.title = title; self.url = url; self.snapshotID = snapshotID
            self.text = text; self.rows = rows; self.at = at
        }
    }

    private struct State {
        var pages: [String: [Int64: Page]] = [:]
        var current: [String: Int64] = [:]
        var closed: Set<Int64> = []
    }
    private static let state = Mutex(State())

    public static func publish(_ page: Page, dataRoot: URL, session: String?) {
        let who = dataRoot.standardizedFileURL.path + "\u{0}" + (session ?? "")
        state.withLock { state in
            state.pages[who, default: [:]][page.tab] = page
            state.current[who] = page.tab
            if let saved = state.pages[who], saved.count > 16,
               let oldest = saved.values.min(by: { $0.at < $1.at }) {
                state.pages[who]?[oldest.tab] = nil
            }
            if state.pages.count > 64, let oldest = state.pages.keys.filter({ $0 != who }).min(by: {
                (state.pages[$0]?.values.map(\.at).max() ?? .distantPast) < (state.pages[$1]?.values.map(\.at).max() ?? .distantPast)
            }) { state.pages[oldest] = nil; state.current[oldest] = nil }
        }
    }

    public static func page(tab: Int64?, dataRoot: URL, session: String?) -> Page? {
        let who = dataRoot.standardizedFileURL.path + "\u{0}" + (session ?? "")
        return state.withLock { state in
            guard let id = tab ?? state.current[who] else { return nil }
            return state.pages[who]?[id]
        }
    }

    public static func forget(tab: Int64) {
        state.withLock { state in
            for who in Array(state.pages.keys) { state.pages[who]?[tab] = nil }
            state.current = state.current.filter { $0.value != tab }
        }
    }

    public static func tabClosed(_ id: Int64) {
        forget(tab: id)
        state.withLock { state in if state.closed.count > 256 { state.closed = [] }; state.closed.insert(id) }
    }
    public static func isClosed(_ id: Int64) -> Bool { state.withLock { state in state.closed.contains(id) } }
    public static func tabLive(_ id: Int64) { state.withLock { state in _ = state.closed.remove(id) } }

    public enum Match: Equatable {
        case row(Row), none, ambiguous([Row])
        public var row: Row? { if case .row(let row) = self { row } else { nil } }
    }

    public static func find(_ target: String, wants: Set<String>, in page: Page, seen: Page? = nil) -> Match {
        func one(_ rows: [Row]) -> Match? { rows.count == 1 ? .row(rows[0]) : rows.count > 1 ? .ambiguous(rows) : nil }
        func accepts(_ row: Row) -> Bool { wants.isEmpty || !wants.isDisjoint(with: row.acts) }
        let raw = target.trimmingCharacters(in: .whitespacesAndNewlines)
        if !raw.isEmpty, raw.allSatisfy(\.isNumber) {
            guard let seen, seen.snapshotID != page.snapshotID else {
                return page.rows.first { $0.number == raw && accepts($0) }.map(Match.row) ?? .none
            }
            guard let at = seen.rows.firstIndex(where: { $0.number == raw && accepts($0) }) else { return .none }
            let old = seen.rows[at]
            func label(_ rows: [Row], _ i: Int) -> String? { rows.indices.contains(i) ? norm(rows[i].label) : nil }
            let same = page.rows.indices.filter { accepts(page.rows[$0]) && page.rows[$0].role == old.role && norm(page.rows[$0]
                .label) == norm(old.label) }
            if same.count < 2 { return one(same.map { page.rows[$0] }) ?? .none }
            let beside = same.filter { label(page.rows, $0 - 1) == label(seen.rows, at - 1) && label(page.rows, $0 + 1) == label(seen.rows, at + 1) }
            return beside.count == 1 ? .row(page.rows[beside[0]]) : .ambiguous(same.map { page.rows[$0] })
        }
        let wanted = norm(raw)
        guard !wanted.isEmpty else { return .none }
        let able = page.rows.filter(accepts)
        if let exact = one(able.filter { norm($0.label) == wanted }) { return exact }
        if let loose = one(able.filter { norm($0.label).hasPrefix(wanted) || (wanted.count > 1 && norm($0.label).contains(wanted)) }) { return loose }
        return .none
    }

    public static func named(_ rows: [Row]) -> String {
        rows.prefix(6).map { ($0.number.map { "row " + $0 + " " } ?? "") + "\"" + $0.label.prefix(40) + "\"" }
            .joined(separator: ", ") + (rows.count > 6 ? " and \(rows.count - 6) more" : "")
    }

    public static func norm(_ text: String) -> String {
        text.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
            .trimmingCharacters(in: CharacterSet(charactersIn: " :*"))
    }
}
