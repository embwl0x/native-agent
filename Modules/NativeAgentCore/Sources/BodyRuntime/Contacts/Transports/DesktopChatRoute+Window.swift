import AppKit
import ApplicationServices
import CoreFoundation
import Foundation
import SenseCore
import MacNerves
import NativeAgentCore
import PersistenceCore
import NativeAgentShared
// Blueprint: | `DesktopChatRoute+Window.swift` | Active AX window, thread, composer, input and reply observation; typing and Return go to the chat window from its seat. |

extension DesktopChatRoute {
    @concurrent func drive(turn: NativeAgentCore.Turn, mac: MacOperationContext, _ message: String, thread: String?, first: String?,
        lane: DesktopLane.Ticket) async throws -> String? {
        guard SystemMacAXElementSource().isTrusted() else { throw Blocker.permission }
        let opened = try await inChatWindow(turn: turn, mac: mac) {
            try await showWindow(turn: turn, mac: mac)
            return try await openThread(turn: turn, mac: mac, thread, first: first)
        }
        let reopen = opened.reopen
        let chat = opened.chat
        lastChat = chat
        let key = TextNormalization.collapseWhitespace(message)
        func sent() throws -> Int {
            try turns(mac: mac, walk(mac: mac, window(mac: mac)))
                .filter { $0.user && TextNormalization.collapseWhitespace($0.text) == key }.count
        }
        func ownsChat() throws -> Bool {
            let all = try turns(mac: mac, walk(mac: mac, window(mac: mac)))
            return thread == nil ? all.isEmpty : opensWith(all, first)
        }
        var rows: Int?
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first else { throw Blocker.offline }
        let before = try await MacSeat.typing(app: app.pid, window: window(mac: mac), turn: turn, context: mac) { mac in
            try await inChatWindow(turn: turn, mac: mac) {
                try await typeAndSubmit(turn: turn, mac: mac, message, chat: chat ?? untitled, reopen: reopen, ownsChat: ownsChat,
                    count: { rows = try logRows(mac: mac, walk(mac: mac, window(mac: mac))).count; return try sent() }, lane: lane)
            }
        }
        var shown: String?
        do {
            try await until("the message to appear in \(appName)'s chat", mac: mac) {
                let tree = try walk(mac: mac, window(mac: mac))
                let mine = try turns(mac: mac, tree).filter(\.user)
                let same = mine.indices.filter { TextNormalization.collapseWhitespace(mine[$0].text) == key }
                guard same.count > before, let place = same.last, opensWith(mine, first) else { return false }
                progress.sentRow = AgentConversationSentRow(text: message, place: place + 1)
                shown = try openTitle(mac: mac, tree)
                return true
            }
        } catch let failure as MacAccessibilityReader.NativeReadFailure { throw failure }
        catch { throw Unconfirmed(rows: rows) }
        if thread == nil, shown == nil || shown == untitled {
            let naming = "\(appName) to name the new chat"
            do {
                try await until(naming, mac: mac) {
                    let tree = try walk(mac: mac, window(mac: mac))
                    shown = try openTitle(mac: mac, tree)
                    guard try opensWith(turns(mac: mac, tree), first) else { throw Blocker.moved }
                    return shown != nil && shown != untitled
                }
            } catch let failure as AX.Failure where failure.step == naming {}
        }
        return shown.flatMap { $0 == untitled ? nil : $0 } ?? chat
    }

    private func inChatWindow<T>(turn: Turn, mac: MacOperationContext, work: () async throws -> T) async rethrows -> T {
        let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first
        let url = app?.bundleURL ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
        let held = try await MacBodyNerve.holding(pid: app?.pid, bundleURL: url, turn: turn, context: mac,
            background: true, expect: .elementOrSurface, observed: progress.observe, work: work)
        return held.value
    }

    @concurrent func openThread(turn: NativeAgentCore.Turn, mac: MacOperationContext, _ thread: String?, first: String?) async throws -> (
        reopen: Bool, chat: String?) {
        let open = try openTitle(mac: mac, walk(mac: mac, window(mac: mac)))
        if let thread, open == thread {
            guard try opensWith(turns(mac: mac, walk(mac: mac, window(mac: mac))), first) else { throw Blocker.thread }
            return (false, thread)
        }
        let openIsOwned = try thread != nil && opensWith(turns(mac: mac, walk(mac: mac, window(mac: mac))), first)
        try await showSideChats(turn: turn, mac: mac)
        if let thread {
            let saved = try sideChatEntries(mac: mac, named: thread).count
            if saved == 1 { return (true, thread) }
            guard let open, open != untitled, openIsOwned, try sideChatEntries(mac: mac, named: open).count == 1 else {
                if saved == 0, try sideChatsPanel(mac: mac, walk(mac: mac, window(mac: mac))) != nil { throw Blocker.missing }
                throw Blocker.thread
            }
            return (true, open)
        } else {
            let new = try buttons(mac: mac) { MacAXAttributeRead.text($0, kAXTitleAttribute, context: mac) == ui.newChat }
            if new.isEmpty { throw Mismatch(key: "newChat", wanted: ui.newChat) }
            guard new.count == 1, let newChat = new.first, try SystemMacAXActSource().performNative(newChat, action: kAXPressAction, turn: turn,
                context: mac).get().reachedTheApp else { throw Blocker.thread }
            try await until("a new chat to open in \(appName)", mac: mac) { try openTitle(mac: mac, walk(mac: mac, window(mac: mac))) == untitled && turns(
                mac: mac, walk(mac: mac, window(mac: mac))).isEmpty }
            return (false, nil)
        }
    }

    @concurrent func showSideChats(turn: NativeAgentCore.Turn, mac: MacOperationContext) async throws {
        if let back = try buttons(mac: mac, { MacAXAttributeRead.text($0, kAXTitleAttribute, context: mac) == ui.backToMain }).first {
            guard try SystemMacAXActSource().performNative(back, action: kAXPressAction, turn: turn,
                context: mac).get().reachedTheApp else { throw Blocker.thread }
            try await until("\(appName) to leave the open chat", mac: mac) { try headerTitle(mac: mac, walk(mac: mac, window(mac: mac))) == nil }
        }
        if try sideChatsPanel(mac: mac, walk(mac: mac, window(mac: mac))) == nil {
            guard let open = try buttons(mac: mac, { MacAXAttributeRead.text($0, kAXTitleAttribute, context: mac).hasPrefix(ui.chatsButton) })
                .first else { throw Mismatch(
                key: "chatsButton", wanted: ui.chatsButton) }
            guard try SystemMacAXActSource().performNative(open, action: kAXPressAction, turn: turn,
                context: mac).get().reachedTheApp else { throw Blocker.window }
            try await until("\(appName)'s side-chat list to open", mac: mac) { try sideChatsPanel(mac: mac, walk(mac: mac,
                window(mac: mac))) != nil }
        }
    }

    @concurrent func typeAndSubmit(turn: NativeAgentCore.Turn, mac: MacOperationContext, _ message: String, chat: String, reopen: Bool,
        ownsChat: () throws -> Bool, count: () throws -> Int, lane: DesktopLane.Ticket) async throws -> Int {
        let source = SystemMacAXActSource()
        let sink = CGEventSink()
        func focus(_ node: AXUIElement) throws {
            guard try source.setNativeAttribute(node, attribute: kAXFocusedAttribute, value: kCFBooleanTrue, turn: turn, context: mac).get().reachedTheApp
            else { throw Blocker.typing }
        }
        func returnKey(submitting: Bool) throws {
            for down in [true, false] {
                guard mac.driver?.allowsAction(context: mac) == true else { throw Blocker.heldOff }
                guard sink.post(key: MacKeyEvent(keyCode: 36, down: down), turn: turn, context: mac) else {
                    throw Blocker.typing
                }
                if submitting { pressedReturn = true }
            }
        }
        if reopen {
            let entries = try sideChatEntries(mac: mac, named: chat)
            guard entries.count == 1, let entry = entries.first else { throw Blocker.thread }
            try focus(entry)
            try returnKey(submitting: false)
            try await until("the chat \u{201C}\(chat)\u{201D} to load", mac: mac) {
                try openTitle(mac: mac, walk(mac: mac, window(mac: mac))) == chat && !turns(mac: mac,
                walk(mac: mac, window(mac: mac))).isEmpty }
        }
        let tree = try walk(mac: mac, window(mac: mac))
        guard try openTitle(mac: mac, tree) == chat, try ownsChat() else { throw Blocker.thread }
        let before = try count()
        let card = try composer(mac: mac, tree).node
        let box = try composerInput(mac: mac, tree)
        guard try AX.composerValue(mac: mac, box).isEmpty else {
            throw AX.Failure(detail: "The selected chat already holds a draft, left untouched. Finish or clear it before sending.")
        }
        try focus(box)
        try await until("the message box to take focus", mac: mac) {
            guard try ownsChat() else { throw Blocker.thread }
            return try MacAXAttributeRead.checkedBool(box, kAXFocusedAttribute, context: mac) == true
        }
        guard try source.setNativeAttribute(box, attribute: kAXValueAttribute, value: message as CFString, turn: turn, context: mac).get().reachedTheApp
        else { throw Blocker.typing }
        progress.draftWritten = true
        let step = "\(appName)'s message box to take the text"
        do {
            try await until(step, mac: mac) {
                guard try ownsChat(), try openTitle(mac: mac, walk(mac: mac, window(mac: mac))) == chat else { throw Blocker.thread }
                return TextNormalization.collapseWhitespace(try AX.composerValue(mac: mac, box)) == TextNormalization.collapseWhitespace(message)
            }
        } catch let failure as AX.Failure where failure.step == step {
            throw AX.Failure(detail: """
                \(appName)'s message box did not confirm the Accessibility draft. Submission stopped.
                """)
        }
        guard try openTitle(mac: mac, walk(mac: mac, window(mac: mac))) == chat, try ownsChat(),
              MacAXAttributeRead.parent(box, context: mac).map({ CFEqual($0, card) }) == true,
              TextNormalization.collapseWhitespace(try AX.composerValue(mac: mac, box)) == TextNormalization.collapseWhitespace(message),
              try MacAXAttributeRead.checkedBool(box, kAXFocusedAttribute, context: mac) == true else {
            throw AX.Failure(detail: "The exact composer did not confirm the full message. Submission stopped; inspect the retained draft before another send.")
        }
        try lane.beginKeys()
        defer { lane.endKeys() }
        try returnKey(submitting: true)
        return before
    }


    @concurrent static func outgoingOccurrences(mac: MacOperationContext, _ message: String, bundle: String, label: String) async throws -> Int? {
        let recipes = try await Task.detached {
            try AgentRecipeStore.requireAvailable()
            return AgentRecipeStore.recipes
        }.value
        guard NSWorkspace.shared.frontmostApplication?.bundleIdentifier == bundle,
              let recipe = recipes.first(where: { $0.host.bundleIDs.contains(bundle) && $0.host.desktopChat != nil }),
              let ui = recipe.host.desktopChat else { return nil }
        let route = Self(recipe: recipe, bundleID: bundle, ui: ui, live: nil)
        let read = try await route.passiveRead(mac: mac)
        guard read.title == label else { return nil }
        let key = TextNormalization.collapseWhitespace(message)
        return read.turns.filter { $0.user && TextNormalization.collapseWhitespace($0.text) == key }.count
    }

    struct ChatRow: Sendable { let user: Bool; let text: String }

    struct Read: Sendable { let turns: [ChatRow]; let title: String?; let generating: Bool }

    func prepareRenderer(mac: MacOperationContext) async throws {
        guard let pid = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first?.pid else { return }
        try await SystemMacAXElementSource.prepareRenderer(pid: pid, context: mac)
    }

    func passiveRead(mac: MacOperationContext) async throws -> Read {
        try await prepareRenderer(mac: mac)
        return try await MacAccessibilityReader.read(context: mac) { mac in
            let tree = try walk(mac: mac, window(mac: mac))
            let title = try openTitle(mac: mac, tree)
            let box = try composer(mac: mac, tree)
            let controls = try tree + MacAccessibilityReader.attachments(in: box.node, context: mac)
            let answering = box.title.hasSuffix(" " + ui.stop) || controls.contains { button in
                MacAXAttributeRead.text(button, kAXRoleAttribute, context: mac) == kAXButtonRole
                    && [kAXTitleAttribute, kAXDescriptionAttribute].contains { MacAXAttributeRead.text(button, $0, context: mac).hasPrefix(ui.stop) }
            }
            let read = try Read(turns: turns(mac: mac, tree), title: title, generating: answering)
            guard try openTitle(mac: mac, walk(mac: mac, window(mac: mac))) == title else {
                throw MacAccessibilityReader.NativeReadFailure(detail: "\(appName)'s open chat changed during the read.", changed: true)
            }
            return read
        }
    }

    nonisolated func windows(mac: MacOperationContext) throws -> [AXUIElement] {
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first else { throw Blocker.offline }
        return try SystemMacAXElementSource().nativeWindows(pid: app.pid, context: mac)
    }

    nonisolated func showing(mac: MacOperationContext) throws -> String? {
        let all = try windows(mac: mac)
        if all.isEmpty { return "no window" + (NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first?.isHidden == true
            ? " (it is hidden)" : "") }
        let seen = try all.compactMap { window -> String? in
            let tree = try walk(mac: mac, window)
            let words = tree.filter { MacAXAttributeRead.text($0, kAXRoleAttribute, context: mac) == kAXStaticTextRole }
                .map { MacAXAttributeRead.text($0, kAXValueAttribute, context: mac).trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            let title = MacAXAttributeRead.text(window, kAXTitleAttribute, context: mac)
            let text = MacAXAttributeRead.text(window, kAXSubroleAttribute, context: mac) == "AXDialog" || title.isEmpty
                ? words.prefix(2).joined(separator: ": ") : "a window titled \u{201C}\(title)\u{201D}"
            return text.isEmpty ? nil : (text.hasPrefix("a window") ? text : "\u{201C}" + String(text.prefix(200)) + "\u{201D}")
        }
        return seen.isEmpty ? nil : seen.joined(separator: " and ")
    }

    nonisolated func hasLog(mac: MacOperationContext, _ window: AXUIElement) throws -> Bool { try walk(mac: mac, window).contains { MacAXAttributeRead.text($0,
        kAXTitleAttribute, context: mac) == ui.log } }

    nonisolated func window(mac: MacOperationContext) throws -> AXUIElement {
        let all = try windows(mac: mac)
        if all.count == 1, let window = all.first { return window }
        guard let chat = try all.first(where: { try hasLog(mac: mac, $0) }) else { throw all.isEmpty ? Blocker.window as any Error : Mismatch(key: "log",
            wanted: ui.log) }
        return chat
    }

    @concurrent func showWindow(turn: NativeAgentCore.Turn, mac: MacOperationContext) async throws {
        let existing = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty ? [] : try windows(mac: mac)
        for window in existing where MacAXAttributeRead.copyRaw(window, kAXMinimizedAttribute, context: mac) as? Bool == true {
            guard try SystemMacAXActSource().setNativeAttribute(window, attribute: kAXMinimizedAttribute, value: kCFBooleanFalse, turn: turn, context: mac).get(
                ).reachedTheApp else { throw Blocker.window }
        }
        guard try !existing.contains(where: { try hasLog(mac: mac, $0) }) else { return }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { throw Blocker.offline }
        do { try await DesktopRouteObservation.openApplication(url, context: mac) }
        catch is OperationWaitBudget.Exceeded {
            throw AX.Failure(detail: "Waited \(Int(DesktopRouteObservation.stepPatience)) seconds for macOS to open \(appName), and it did not happen.",
                step: "macOS to open \(appName)")
        }
        try await until("\(appName)'s chat window to open", mac: mac) { try windows(mac: mac).contains(where: { try hasLog(mac: mac, $0) }) }
    }

    nonisolated func walk(mac: MacOperationContext, _ root: AXUIElement) throws -> [AXUIElement] {
        try MacAccessibilityReader.withReadBudget(context: mac) { mac in
            let content = try ui.contentRole.map { try MacAccessibilityReader.contentRegion(in: root, role: $0, context: mac) } ?? root
            return try MacAccessibilityReader.elements(in: content, searching: "the desktop chat controls", context: mac) {
                MacAXAttributeRead.text($0, kAXTitleAttribute, context: mac) != self.ui.log
            }
        }
    }

    nonisolated func buttons(mac: MacOperationContext, _ match: (AXUIElement) -> Bool) throws -> [AXUIElement] {
        try walk(mac: mac, window(mac: mac)).filter { MacAXAttributeRead.text($0, kAXRoleAttribute, context: mac) == kAXButtonRole && match($0) }
    }

    nonisolated func composer(mac: MacOperationContext, _ tree: [AXUIElement]) throws -> (title: String, node: AXUIElement) {
        let boxes = tree.filter { MacAXAttributeRead.text($0, kAXRoleAttribute, context: mac) == kAXButtonRole && MacAXAttributeRead.text($0, kAXTitleAttribute,
            context: mac)
            .contains(ui.composerCore) }
        guard let box = boxes.first else { throw Mismatch(key: "composerCore", wanted: ui.composerCore) }
        if boxes.count > 1 {
            let subtree = try MacAccessibilityReader.elements(in: box, searching: "the selected chat's composer", context: mac)
            guard boxes.dropFirst().allSatisfy({ match in subtree.contains { CFEqual($0, match) } }) else { throw Blocker.window }
        }
        return (MacAXAttributeRead.text(box, kAXTitleAttribute, context: mac), box)
    }

    private static var unidentifiedComposer: AX.Failure {
        AX.Failure(detail: "The exact composer's readable text field could not be identified. Its draft was left untouched; nothing was typed.")
    }

    func checkedComposer(mac: MacOperationContext, _ tree: [AXUIElement]) throws {
        _ = try AX.composerValue(mac: mac, composerInput(mac: mac, tree))
    }

    private func composerInput(mac: MacOperationContext, _ tree: [AXUIElement]) throws -> AXUIElement {
        try MacAccessibilityReader.withReadBudget(context: mac) { mac in
            try composerInput(in: composer(mac: mac, tree).node, mac: mac)
        }
    }

    private func parts(of composer: AXUIElement, mac: MacOperationContext) throws -> [AXUIElement] {
        let shown = try MacAccessibilityReader.elements(in: composer, searching: "the selected chat's composer", context: mac)
        return try shown + MacAccessibilityReader.attachments(in: composer, context: mac).filter { part in !shown.contains { CFEqual($0, part) } }
    }

    private func composerInput(in group: AXUIElement, mac: MacOperationContext) throws -> AXUIElement {
        let elements = try parts(of: group, mac: mac)
        let boxes = elements.filter {
            let role = MacAXAttributeRead.text($0, kAXRoleAttribute, context: mac)
            guard role != kAXStaticTextRole, !MacActClosedLoop.isSecureField(role: role),
                  MacAXAttributeRead.text($0, kAXSubroleAttribute, context: mac) != kAXSearchFieldSubrole else { return false }
            return MacActClosedLoop.canType(role: role) || MacAXAttributeRead.copyRaw($0, "AXEditable", context: mac) as? Bool == true
                || MacAXAttributeRead.copyRaw($0, kAXSelectedTextRangeAttribute, context: mac) != nil
                || MacAXAttributeRead.isSettable($0, kAXValueAttribute, context: mac)
        }
        let outermost = boxes.filter { box in
            var node = CFEqual(box, group) ? nil : MacAXAttributeRead.copyElement(box, kAXParentAttribute, context: mac)
            while let current = node {
                if boxes.contains(where: { CFEqual($0, current) }) { return false }
                node = CFEqual(current, group) ? nil : MacAXAttributeRead.copyElement(current, kAXParentAttribute, context: mac)
            }
            return true
        }
        guard outermost.count == 1, let box = outermost.first else { throw Self.unidentifiedComposer }
        return box
    }

    nonisolated func openTitle(mac: MacOperationContext, _ tree: [AXUIElement]) throws -> String? {
        if let title = try headerTitle(mac: mac, tree) { return title }
        guard let panel = try sideChatsPanel(mac: mac, tree) else { return nil }
        return try MacAccessibilityReader.elements(in: panel, searching: "the current desktop chat", context: mac).first { MacAXAttributeRead.text($0,
            ui.current, context: mac) == ui.currentValue }
            .map { entryTitle(MacAXAttributeRead.text($0, kAXTitleAttribute, context: mac)) }
    }

    nonisolated func textValue(_ node: AXUIElement, mac: MacOperationContext) -> String {
        MacAXAttributeRead.copyRaw(node, kAXValueAttribute, context: mac) as? String ?? ""
    }

    nonisolated func entryTitle(_ label: String) -> String {
        var text = label.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasSuffix(ui.unreadSuffix) { return String(text.dropLast(ui.unreadSuffix.count)) }
        if text.hasSuffix(ui.actionsSuffix) {
            text = String(text.dropLast(ui.actionsSuffix.count))
            if let space = text.lastIndex(of: " ") { text = String(text[..<space]) }
        }
        return text
    }

    nonisolated func headerTitle(mac: MacOperationContext, _ tree: [AXUIElement]) throws -> String? {
        guard let back = tree.first(where: { MacAXAttributeRead.text($0, kAXRoleAttribute, context: mac) == kAXButtonRole && MacAXAttributeRead.text($0,
            kAXTitleAttribute, context: mac) == ui.backToMain }),
              let row = MacAXAttributeRead.parent(back, context: mac) else { return nil }
        let siblings = try MacAccessibilityReader.childElements(in: row, searching: "the desktop chat header", context: mac)
        guard let index = siblings.firstIndex(where: { CFEqual($0, back) }) else { return nil }
        return siblings[(index + 1)...].first { MacAXAttributeRead.text($0, kAXRoleAttribute, context: mac) == kAXStaticTextRole }
            .map { MacAXAttributeRead.text($0, kAXValueAttribute, context: mac) }
    }

    nonisolated func sideChatsPanel(mac: MacOperationContext, _ tree: [AXUIElement]) throws -> AXUIElement? {
        tree.first { MacAXAttributeRead.text($0, kAXSubroleAttribute, context: mac) == "AXLandmarkNavigation" && MacAXAttributeRead.text($0,
            kAXTitleAttribute, context: mac) == ui.chatsPanel }
    }

    func sideChatEntries(mac: MacOperationContext, named title: String) throws -> [AXUIElement] {
        try MacAccessibilityReader.withReadBudget(context: mac) { mac in
            guard let panel = try sideChatsPanel(mac: mac, walk(mac: mac, window(mac: mac))) else { return [] }
            let (source, snapshot) = try MacAccessibilityReader.nativeSnapshot(in: panel, searching: "the desktop chat entries", context: mac)
            var labelled: Set<[Int]> = [], entries: Set<[Int]> = [], found: [AXUIElement] = []
            for node in snapshot.nodes.reversed() {
                guard let element = node.element.flatMap(source.element) else { throw MacAccessibilityReader.NativeReadFailure(
                    detail: "The desktop chat entry could not be read.") }
                let matches = labelled.contains(node.path) || [kAXTitleAttribute, kAXDescriptionAttribute].contains {
                    entryTitle(MacAXAttributeRead.text(element, $0, context: mac)) == title
                } || entryTitle(textValue(element, mac: mac)) == title
                let entry = try matches && node.attributes.role != kAXTextFieldRole && MacAXAttributeRead.copyActions(element, context: mac).contains(
                    kAXPressAction)
                if entry && !entries.contains(node.path) { found.append(element) }
                if matches { labelled.insert(Array(node.path.dropLast())) }
                if entry || entries.contains(node.path) { entries.insert(Array(node.path.dropLast())) }
            }
            try Task.checkCancellation()
            _ = try MacAXAttributeRead.checkedText(panel, kAXRoleAttribute, context: mac)
            return found.reversed()
        }
    }

    nonisolated func turns(mac: MacOperationContext, _ tree: [AXUIElement]) throws -> [ChatRow] {
        try logRows(mac: mac, tree).compactMap { child in
            if MacAXAttributeRead.text(child, kAXRoleAttribute, context: mac) == kAXStaticTextRole {
                let value = MacAXAttributeRead.text(child, kAXValueAttribute, context: mac)
                if value.hasPrefix(ui.userPrefix) { return ChatRow(user: true, text: String(value.dropFirst(ui.userPrefix.count))) }
                if value.hasPrefix(ui.assistantPrefix) { return ChatRow(user: false, text: String(value.dropFirst(ui.assistantPrefix.count))) }
                return nil
            }
            let kids = try MacAccessibilityReader.childElements(in: child, searching: "the desktop message", context: mac)
            if let first = kids.first, textValue(first, mac: mac) == ui.userLabel {
                return ChatRow(user: true, text: try kids.dropFirst().flatMap { try texts(mac: mac, $0) }.joined(separator: "\n"))
            }
            guard try MacAccessibilityReader.elements(in: child, searching: "the desktop assistant message", context: mac).contains(where: { MacAXAttributeRead
                .text(
                $0, kAXTitleAttribute, context: mac) == ui.assistantMarker }) else { return nil }
            let body = try texts(mac: mac, child)
            return body.isEmpty ? nil : ChatRow(user: false, text: body.joined(separator: "\n"))
        }
    }

    nonisolated func logRows(mac: MacOperationContext, _ tree: [AXUIElement]) throws -> [AXUIElement] {
        guard let log = tree.first(where: { MacAXAttributeRead.text($0, kAXTitleAttribute, context: mac) == ui.log }) else { throw Mismatch(key: "log",
            wanted: ui.log) }
        return try MacAccessibilityReader.childElements(in: log, searching: "the desktop transcript rows", context: mac)
    }

    nonisolated func texts(mac: MacOperationContext, _ node: AXUIElement) throws -> [String] {
        try MacAccessibilityReader.elements(in: node, searching: "the desktop reply text", context: mac)
            .filter { MacAXAttributeRead.text($0, kAXRoleAttribute, context: mac) == kAXStaticTextRole }
            .map { MacAXAttributeRead.text($0, kAXValueAttribute, context: mac) }
            .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    func opensWith(_ turns: [ChatRow], _ first: String?) -> Bool {
        guard let first, let opener = turns.first(where: \.user) else { return false }
        return TextNormalization.collapseWhitespace(opener.text) == TextNormalization.collapseWhitespace(first)
    }

    func until(_ step: String, mac: MacOperationContext, _ ready: () throws -> Bool) async throws {
        let events = try await DesktopRouteObservation(bundleID: bundleID, context: mac)
        defer { events.stop() }
        var waitingPublished = false
        repeat {
            try Task.checkCancellation()
            if try ready() { return }
            if let live, !waitingPublished {
                await AgentConversationLiveHub.shared.note(live, "Waiting on \(appName)'s desktop controls; cancel to stop waiting.")
                waitingPublished = true
            }
            do { try await events.next() }
            catch is DesktopRouteObservation.Expired {
                let front = NSWorkspace.shared.frontmostApplication
                let saw: String
                if front?.bundleIdentifier != bundleID {
                    saw = "\(front?.localizedName ?? "Another app") was in front, not \(appName)."
                } else if let chat = try? openTitle(mac: mac, walk(mac: mac, window(mac: mac))) {
                    saw = "\(appName) showed the chat \u{201C}\(chat)\u{201D}."
                } else { saw = "\(appName) showed no open chat title." }
                throw DesktopComposer.Failure(detail: "Waited \(Int(DesktopRouteObservation.stepPatience)) seconds for \(step), and it did not "
                    + "happen. " + saw, step: step)
            }
        } while true
    }
}
