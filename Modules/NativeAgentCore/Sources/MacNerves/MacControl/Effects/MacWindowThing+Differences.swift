import AppKit
import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `MacWindowThing+Differences.swift` | `MacWindowThing.differs`, `verdict`, `MacThingWatch`: the one judge of whether an act moved its thing: the names of what differs, how each is said in the user's terms (`said`: a window that came or went by its title and whose it was, the sheet that is up and on which window, unsaved changes, what a field reads now, what is selected, and of a field not known to hold no secret only that it changed, never its text, its length or how much of it is selected; apart from it what moved only inside the window), which differences prove the act and which are only observed (the clipboard, the focus, caret or value in it, a title or shape nobody asked of the window), and a window opened behind, which proves nothing; an app that came forward proves the act only when the user's presses can be heard and there was none since the reading before, and is only seen when they cannot; the watch reads the shape of the window whose title button was hit and reads the thing at each notification until the first difference, or for a gesture that selects text until the selection reaches as far as that gesture does, and its last reading comes once the app has gone quiet or patience ends |

extension MacWindowThing {
    private static let proofs: Set<String> = ["running", "file", "edited", "window", "sheets", "popovers", "bold"]
    private static let shape: Set<String> = ["title", "frame", "minimized", "full_screen"]
    private static let inside: Set<String> = ["focus", "selected", "caret", "value", "clipboard"]

    func cameForward(since before: MacWindowThing, pid: Int32) -> Front? {
        guard running, mover != .person, let front = front.value, front.pid != pid, let was = before.front.value, was.pid != front.pid else { return nil }
        return front
    }

    private func frontClause(_ front: Front) -> String { front.name + (mover == .act ? MacChromeAnswer.cameForward : " is in front now") }

    func differs(from before: MacWindowThing, pid: Int32) -> [String] {
        var changed: [String] = []
        func compare<Value>(_ name: String, _ was: MacFact<Value>, _ now: MacFact<Value>) {
            if now.differs(from: was) { changed.append(name) }
        }
        if running != before.running { changed.append("running") }
        guard running, before.running else { return changed + (clipboard == before.clipboard ? [] : ["clipboard"]) }
        if cameForward(since: before, pid: pid) != nil { changed.append("front") }
        compare("file", before.file, file)
        compare("selected", before.selected, selected)
        compare("windows", before.windows, windows)
        compare("documents", before.documents, documents)
        compare("edited", before.edited, edited)
        compare("window", before.window, window)
        compare("sheets", before.sheets, sheets)
        compare("popovers", before.popovers, popovers)
        compare("title", before.title, title)
        if let was = before.frame.value, let now = frame.value, !MacAXWindowIdentity.rectsMatch(was, now) { changed.append("frame") }
        compare("minimized", before.minimized, minimized)
        compare("full_screen", before.fullScreen, fullScreen)
        compare("focus", before.focus, focus)
        if keptFocus(since: before) {
            compare("caret", before.caret, caret)
            compare("value", before.value, value)
            if caret == before.caret { compare("bold", before.bold, bold) }
        }
        if clipboard != before.clipboard { changed.append("clipboard") }
        return changed
    }

    private func keptFocus(since before: MacWindowThing) -> Bool { focus != .unread && focus == before.focus }

    private func movedSelection(since before: MacWindowThing) -> Bool {
        keptFocus(since: before) && caret.differs(from: before.caret) && (selected.value ?? 0) > 0
    }

    func isStillSelecting(_ asked: SelectionReach?, since before: MacWindowThing, pid: Int32) -> Bool {
        guard let asked, let reach = reach.value, reach.rawValue < asked.rawValue else { return false }
        return differs(from: before, pid: pid).allSatisfy(Self.inside.contains)
    }

    func verdict(since before: MacWindowThing, pid: Int32, askedOfWindow: Bool, selecting: SelectionReach?) -> MacActClosedLoop.ActClassification? {
        let differing = differs(from: before, pid: pid)
        guard !differing.isEmpty else { return nil }
        let fewer = zip([before.windows.value, before.documents.value], [windows.value, documents.value])
            .contains { was, now in was.flatMap { was in now.map { $0 < was } } == true }
        let proven = fewer || selecting != nil && movedSelection(since: before) || differing.contains {
            switch $0 {
            case "front": mover == .act
            case "selected": keptFocus(since: before)
            default: Self.proofs.contains($0) || askedOfWindow && Self.shape.contains($0)
            }
        }
        if !proven, let was = before.windows.value, let now = windows.value, now > was {
            return .init(status: "acted_unobserved", reason: "opened_behind", note: MacActClosedLoop.openedBehindNote)
        }
        let said = self.said(since: before, pid: pid, differing: differing)
        let note = (said.told + said.within).joined(separator: " ")
        return .init(status: "acted", note: note.isEmpty ? nil : note,
                     observedOnly: !proven, isUnattributed: !proven)
    }

    private static func sentence(_ clause: String) -> String { clause.prefix(1).uppercased() + String(clause.dropFirst()) + "." }

    private static func quoted(_ title: String?) -> String? {
        guard let title = MacActClosedLoop.receiptText(title)?.split(whereSeparator: \.isNewline).joined(separator: " "), !title.isEmpty else { return nil }
        return "\"\(title)\""
    }

    private static func listed(_ windows: [Int: String]) -> String {
        windows.sorted { $0.key < $1.key }.map { quoted($0.value) ?? "a window with no title" }.joined(separator: ", ")
    }

    private func windowClauses(since before: MacWindowThing, pid: Int32, differing: [String]) -> [String] {
        guard differing.contains(where: ["windows", "documents", "window"].contains) else { return [] }
        guard let was = before.open.value, let now = open.value else {
            guard let was = before.windows.value, let now = windows.value, was != now else { return [] }
            return ["\(name ?? "the app") has \(now) window\(now == 1 ? "" : "s") now, it had \(was)"]
        }
        let closed = was.filter { now[$0.key] == nil }
        let opened = now.filter { was[$0.key] == nil }
        var said = Dictionary(grouping: closed) { MacOwnWindows.shared.whose($0.key) }.sorted { $0.key < $1.key }.map { whose, windows in
            Self.listed(Dictionary(uniqueKeysWithValues: windows.map { ($0.key, $0.value) })) + (windows.count == 1 ? " is" : " are") + " closed (\(whose))"
        }
        if !opened.isEmpty { said.append(Self.listed(opened) + (opened.count == 1 ? " is" : " are") + " open now") }
        return said
    }

    private func sheetClause(since before: MacWindowThing) -> String? {
        func named(_ sheet: Sheet) -> String { (MacActClosedLoop.receiptText(sheet.name).map { $0 + " " } ?? "") + "sheet" }
        if let up = sheet.value { return "the \(named(up)) is up" + (Self.quoted(up.owner).map { " on \($0)" } ?? "") }
        return sheet == .absent ? before.sheet.value.map { "the \(named($0)) is gone" } : nil
    }

    private func documentClause(_ window: String, _ differing: [String]) -> String? {
        if differing.contains("file"), let path = MacActClosedLoop.receiptText(file.value) {
            return "\(window) is the file \(path)" + (edited.value == true ? ", with unsaved changes" : "")
        }
        guard differing.contains("edited"), let edited = edited.value else { return nil }
        return window + (edited ? " has unsaved changes" : " has no unsaved changes")
    }

    private func selectionClause() -> String {
        let count = selected.value ?? 0
        guard count > 0 else { return "nothing is selected now" }
        guard caret.value == nil || holdsNoSecret else { return "text in it is selected" }
        let kind = caret.value == nil ? "item" : "character"
        return "\(count) \(kind)\(count == 1 ? " is" : "s are") selected"
    }

    private func fieldClause() -> String {
        if let text { return text.isEmpty ? "the field is empty now" : "the field reads \"\(text)\" now" }
        return length.map { "the text is \($0) characters long now" } ?? "the focused control's value changed"
    }

    func said(since before: MacWindowThing, pid: Int32, differing: [String]) -> (told: [String], within: [String]) {
        guard running else { return (differing.contains("running") ? [Self.sentence((name ?? "the app") + " is no longer running")] : [], []) }
        var told: [String] = []
        if let front = cameForward(since: before, pid: pid) { told.append(frontClause(front)) }
        let windows = windowClauses(since: before, pid: pid, differing: differing)
        told += windows
        if sheet.value != nil || windows.isEmpty, let sheet = sheetClause(since: before) { told.append(sheet) }
        let isSameWindow = !differing.contains("window") || windows.isEmpty && (sheet.value != nil || before.sheet.value != nil)
        let current = window.value.flatMap { MacSeat.number($0) }.flatMap { open.value?[$0] }
        let named = Self.quoted(sheet.value?.owner ?? current)
        if !isSameWindow {
            if window == .absent, windows.isEmpty { told.append("\(name ?? "the app") has no window in front now") }
            else if windows.isEmpty, window != .absent { told.append((named ?? "another window") + " is in front in \(name ?? "the app") now") }
            if differing.contains("edited"), edited.value == true { told.append((named ?? "it") + " has unsaved changes") }
        } else if let document = documentClause(named ?? "the window", differing) { told.append(document) }
        if differing.contains("popovers") {
            let opened = popovers.value?.contains { before.popovers.value?.contains($0) == false } == true
            told.append(opened ? "a popover is open" : "the popover is closed")
        }
        if differing.contains("minimized") { told.append(minimized.value == true ? "the window is minimized now" : "the window is back from being minimized") }
        if differing.contains("full_screen") { told.append(fullScreen.value == true ? "the window is in full screen" : "the window left full screen") }
        if differing.contains("title"), !differing.contains(where: ["file", "edited"].contains), let title = Self.quoted(title.value) { told.append("the window's title is \(title) now") }
        if differing.contains("frame"), let was = before.frame.value, let now = frame.value { told.append(Self.moved(was, to: now)) }
        if differing.contains("value") { told.append(fieldClause()) }
        if differing.contains("selected") { told.append(selectionClause()) }
        if differing.contains("bold") { told.append(bold.value == true ? "the selected text is bold now" : "the selected text is no longer bold") }
        if differing.contains("clipboard") { told.append("the clipboard changed") }
        var within: [String] = []
        if differing.contains("focus") {
            within.append(focus == .absent ? "nothing in the window has the keyboard now"
                : text.map { $0.isEmpty ? "the keyboard is in an empty field" : "the keyboard is in a field that reads \"\($0)\"" } ?? "the keyboard is on another control now")
        }
        if differing.contains("caret"), !differing.contains("selected") { within.append("the insertion point moved") }
        return (told.map(Self.sentence), within.map(Self.sentence))
    }

    private static func moved(_ was: MacAXFrame, to now: MacAXFrame) -> String {
        let tolerance = MacAXWindowIdentity.rectTolerance
        let place = "(\(Int(now.x)), \(Int(now.y)))"
        return abs(was.w - now.w) <= tolerance && abs(was.h - now.h) <= tolerance
            ? "the window moved to \(place)" : "the window is now \(Int(now.w))×\(Int(now.h)) at \(place)"
    }
}

struct MacThingWatch: Sendable {
    static let quiet: TimeInterval = 0.25
    let pid: Int32
    let before: MacWindowThing
    let askedOfWindow: Bool
    let titleWindow: MacAXNativeElementIdentity?
    let selecting: MacWindowThing.SelectionReach?

    init?(pid: Int32?, askedOfWindow: Bool, titleWindow: MacAXNativeElementIdentity? = nil,
          selecting: MacWindowThing.SelectionReach? = nil, context: MacOperationContext) {
        guard let pid, let before = MacWindowThing.read(pid: pid, shapeOf: titleWindow, context: context) else { return nil }
        self.titleWindow = titleWindow
        self.pid = pid
        self.before = before
        self.askedOfWindow = askedOfWindow
        self.selecting = selecting
    }

    func answer(context: MacOperationContext) -> (verdict: MacActClosedLoop.ActClassification, ends: Bool)? {
        guard let now = MacWindowThing.read(pid: pid, since: before, shapeOf: titleWindow, context: context),
              let verdict = now.verdict(since: before, pid: pid, askedOfWindow: askedOfWindow, selecting: selecting) else { return nil }
        return (verdict, verdict.status == "acted" && !now.isStillSelecting(selecting, since: before, pid: pid))
    }
}
