import AppKit
import ApplicationServices
import CoreGraphics
import Darwin
import Foundation
import NativeAgentCore
import Synchronization
// Blueprint: | `MacSeat.swift` | `MacSeat`: one window of an app, known by its number, held for the act, the batch or the watch; taking it gets that window or throws with nothing left changed. It moves to another window only when the hand clicks that window, or when the agent's own step opened or closed one with no input from the user since. A window that no longer stands (`MacLiveWindows`) is answered to nobody and holds no keys. A pointer event goes to the app's window at the point, or to the panel service's twin of it; a key goes only while the app's key window is this one or a sheet on it. What it changes is recorded before it is written, and leaving puts it back |

package final class MacSeat: Sendable {
    struct Receiver: Sendable, Equatable {
        let pid: pid_t
        let window: Int
        let origin: CGPoint
        let keyable: Int?
    }

    struct Unavailable: Error, LocalizedError, Sendable {
        let detail: String
        var errorDescription: String? { detail }
    }

    struct Moved: Sendable {
        let window: MacAXNativeElementIdentity
        let from: CGPoint
        let landed: CGPoint?
    }

    private struct Window: Sendable {
        let number: Int
        let element: MacAXNativeElementIdentity?
    }

    private struct State {
        var window: Window
        var known: Set<Int>
        var savedAs: URL?
        var acted = false
        var emitting = false
        var earlier: Int?
        var person: pid_t?
        var lastEvent: TimeInterval
        var lastBehind: TimeInterval
        var press: Receiver?
        var pressNumber = Int64(ProcessInfo.processInfo.systemUptime * 100)
        var keyboard: pid_t?
        var keys: [UInt16: pid_t] = [:]
        var moved: [Moved] = []
        var left = false
    }

    let pid: pid_t
    let named: Bool
    let behind: Bool
    let live: MacLiveWindows
    private let pinned: Bool
    private let process: [UInt32]
    private let holdsKeyboard: Bool
    private let menus: MacOpenMenus?
    private let windows: MacWindowHolder?
    private let menusBefore: Set<Int>
    private let state: Mutex<State>

    private typealias ProcessForPID = @convention(c) (pid_t, UnsafeMutablePointer<UInt32>) -> Int32
    private typealias PostRecord = @convention(c) (UnsafePointer<UInt32>, UnsafePointer<UInt8>) -> Int32
    private typealias SetWindowLocation = @convention(c) (CGEvent, CGPoint) -> Void
    private typealias ResponsiblePID = @convention(c) (pid_t) -> pid_t
    private typealias WindowNumber = @convention(c) (AXUIElement, UnsafeMutablePointer<CGWindowID>) -> AXError
    private static let processForPID = unsafe dlsym(UnsafeMutableRawPointer(bitPattern: -2), "GetProcessForPID")
        .map { unsafe unsafeBitCast($0, to: ProcessForPID.self) }
    private static let postRecord = unsafe dlsym(UnsafeMutableRawPointer(bitPattern: -2), "SLPSPostEventRecordTo")
        .map { unsafe unsafeBitCast($0, to: PostRecord.self) }
    private static let setWindowLocation = unsafe dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGEventSetWindowLocation")
        .map { unsafe unsafeBitCast($0, to: SetWindowLocation.self) }
    private static let responsiblePID = unsafe dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_get_pid_responsible_for_pid")
        .map { unsafe unsafeBitCast($0, to: ResponsiblePID.self) }
    private static let windowNumber = unsafe dlsym(UnsafeMutableRawPointer(bitPattern: -2), "_AXUIElementGetWindow")
        .map { unsafe unsafeBitCast($0, to: WindowNumber.self) }

    static func take(pid: pid_t, window: MacAXNativeElementIdentity? = nil, named: Bool, looking: Bool, pinned: Bool = false,
                     turn: Turn, context: MacOperationContext) throws -> MacSeat {
        if let refusal = MacAppActGate.refusal(pid: pid, looking: looking, context: context) { throw refusal }
        var process: [UInt32] = [0, 0]
        guard unsafe postRecord != nil, setWindowLocation != nil, responsiblePID != nil, unsafe windowNumber != nil, let processForPID = unsafe processForPID else {
            throw Unavailable(detail: "This macOS no longer has the calls the hand reaches a window with, so it cannot act in an app's window here. Nothing was sent.")
        }
        guard unsafe processForPID(pid, &process) == 0 else {
            throw Unavailable(detail: "macOS gives the app with process \(pid) no window connection, so the hand cannot reach it. Nothing was sent.")
        }
        if let window, !context.liveWindows.stands(window, until: context.readsUntil) {
            throw Unavailable(detail: "The window asked for has closed. Nothing was sent.")
        }
        let element = window ?? Self.focusedWindow(of: pid, live: context.liveWindows)
        let number = element.flatMap(Self.number)
        guard window == nil || number != nil else {
            throw Unavailable(detail: "macOS gives the window asked for no number, so the hand cannot tell it from the app's other windows. Nothing was sent.")
        }
        let shown = windows(of: pid)
        let held = number ?? shown.first { $0.layer == 0 }?.number ?? 0
        let fresh = try turn.macWindows?.take(held) == true
        turn.macMenus?.settle()
        let seat = MacSeat(pid: pid, named: named, pinned: pinned, process: process, menus: turn.macMenus, windows: turn.macWindows, live: context.liveWindows,
            window: Window(number: held, element: number == nil ? nil : element),
            known: Set(shown.map(\.number)))
        guard seat.activate() else {
            seat.putBack()
            _ = seat.focus(false)
            if fresh { turn.macWindows?.leave(held) }
            throw Unavailable(detail: "macOS did not let the hand take that window, so it was left as it was. Nothing was sent.")
        }
        return seat
    }

    private init(pid: pid_t, named: Bool, pinned: Bool, process: [UInt32], menus: MacOpenMenus?, windows: MacWindowHolder?, live: MacLiveWindows, window: Window, known: Set<Int>) {
        let now = ProcessInfo.processInfo.systemUptime
        let front = NSWorkspace.shared.frontmostApplication?.pid
        self.pid = pid
        self.named = named
        self.pinned = pinned
        self.process = process
        self.menus = menus
        self.windows = windows
        self.live = live
        menusBefore = MacSeat.menus(of: pid)
        holdsKeyboard = front != pid && MacKeyFront.app()?.pid == pid
        behind = front != pid && !holdsKeyboard
        state = Mutex(State(window: window, known: known, person: front, lastEvent: now, lastBehind: now))
    }

    static func holding<Value>(pid: pid_t, window: MacAXNativeElementIdentity?, named: Bool, looking: Bool, turn: Turn, context: MacOperationContext,
                               isolation: isolated (any Actor)? = #isolation,
                               _ act: (MacOperationContext) async -> Value) async throws -> (value: Value, undrawn: String?) {
        let seat = try take(pid: pid, window: window, named: named, looking: looking, pinned: context.actWindow != nil, turn: turn, context: context)
        let undrawn = seat.showPage()
        let value = await act(context.with(\.seat, seat))
        await settle { await seat.leave(context: context.settling()) }
        return (value, undrawn)
    }

    package static func typing<Value>(app pid: pid_t, window: AXUIElement, turn: Turn, context: MacOperationContext, isolation: isolated (any Actor)? = #isolation,
                                      _ work: (MacOperationContext) async throws -> Value) async throws -> Value {
        let held = try await holding(pid: pid, window: .init(element: window), named: true, looking: false, turn: turn, context: context) { context -> Result<Value, any Error> in
            do { return .success(try await context.keyed { try await work(context) }) } catch { return .failure(error) }
        }
        return try held.value.get()
    }

    var inFront: Bool { holdsKeyboard || NSWorkspace.shared.frontmostApplication?.pid == pid }
    var window: Int { read().window.number }
    var element: MacAXNativeElementIdentity? { read().window.element }

    var savedAs: URL? {
        get { state.withLock { $0.savedAs } }
        set { state.withLock { $0.savedAs = newValue } }
    }

    var holdsKeys: Bool {
        let (window, key) = read()
        return window.number > 0 ? key != nil : key == nil && !Self.windows(of: pid).contains { $0.layer == 0 }
    }

    var slid: MacAXFrame? {
        state.withLock { $0.moved.last?.window }.flatMap(Self.frame).map { MacAXFrame($0) }
    }

    func answer(_ element: AXUIElement, _ attribute: String, until: Date?) -> AXUIElement?? {
        guard [kAXFocusedWindowAttribute, kAXFocusedUIElementAttribute].contains(attribute),
              CFEqual(element, AXUIElementCreateApplication(pid)) else { return nil }
        let (window, key) = read(until: until)
        guard key == nil, let own = window.element, live.stands(own, until: until) else { return nil }
        return .some(attribute == kAXFocusedWindowAttribute ? own.element : nil)
    }

    func emitting(_ on: Bool) {
        if on { _ = read() }
        state.withLock { $0.emitting = on }
    }

    private func read(until: Date? = nil) -> (window: Window, key: Int?) {
        let held = state.withLock { $0 }
        guard let focused = Self.focusedWindow(of: pid, live: live, until: until), let number = Self.number(focused) else { return (held.window, nil) }
        if number == held.window.number || held.window.number == 0 && !held.acted { return (held.window, number) }
        func closed() -> Bool {
            if let element = held.window.element { return !live.stands(element, until: until) }
            let shown = Set(Self.windows(of: pid).map(\.number))
            return held.known.contains(held.window.number) && !shown.contains(held.window.number) && shown.contains(number)
        }
        if !pinned, held.acted, !held.emitting, !held.known.contains(number) || closed(),
           !(inFront && MacPersonInput.pressed(since: held.lastEvent, settle: 0) != nil) {
            let window = Window(number: number, element: focused)
            if holds(number) {
                move(to: window)
                return (window, number)
            }
        }
        return (held.window, Self.isSheet(focused, on: held.window.element) ? number : nil)
    }

    private func holds(_ number: Int) -> Bool {
        do { try windows?.take(number); return true } catch { return false }
    }

    private func move(to window: Window) {
        state.withLock {
            $0.window = window
            $0.known.insert(window.number)
            $0.keyboard = nil
        }
    }

    func admitsInput(context: MacOperationContext) -> Bool {
        guard let driver = context.driver, driver.allowsInput(context: context) else { return false }
        return MacAppActGate.admit(MacAppActGate.refusal(pid: pid, looking: context.looking, context: context), context: context)
            && !driver.yieldsToPerson(context: context)
    }

    fileprivate func keyed<Value>(context: MacOperationContext, isolation: isolated (any Actor)? = #isolation, _ work: () async throws -> Value) async rethrows -> Value {
        if !holdsKeys, admitsInput(context: context), makeKey(window) {
            let signals = MacWaitSignals(effects: defaultMacAXEffectObserverSource(), activation: defaultMacAppActivationObserverSource(), pid: pid)
            _ = await macSettle("seat_key_window", signals: signals, patience: 0.5) { holdsKeys }
            signals.stop()
        }
        defer { if !behind, state.withLock({ $0.keys.isEmpty }) { putBack() } }
        return try await work()
    }

    func renew() throws {
        guard !state.withLock({ $0.left }) else { throw Unavailable(detail: "The hand has already left this window. Nothing was sent.") }
        try windows?.take(window)
        guard inFront || activate() else {
            throw Unavailable(detail: "macOS did not let the hand take that window again. Nothing was sent.")
        }
    }

    private func activate() -> Bool { !behind || focus(true) && makeKey(window) }

    func personPressed(since began: TimeInterval) -> String? {
        guard inFront else {
            let now = ProcessInfo.processInfo.systemUptime
            state.withLock { $0.lastBehind = now }
            return nil
        }
        guard behind else { return MacPersonInput.pressed(since: began) }
        return MacPersonInput.pressed(since: state.withLock { $0.lastBehind }, settle: 0)
    }

    func notePosted() {
        let front = NSWorkspace.shared.frontmostApplication?.pid
        let (since, known) = state.withLock { ($0.lastEvent, $0.person) }
        let switched = front != known && front != pid && MacPersonInput.pressed(since: since, settle: 0) != nil
        let now = ProcessInfo.processInfo.systemUptime
        state.withLock {
            if switched { $0.person = front }
            $0.lastEvent = now
            $0.acted = true
        }
    }

    func aim(_ event: MacMouseEvent) -> (receiver: Receiver, number: Int64)? {
        let (press, number) = state.withLock { ($0.press, $0.pressNumber) }
        if event.phase == .drag || event.phase == .up, let press { return (press, number) }
        return receiver(at: CGPoint(x: event.x, y: event.y)).map { ($0, event.phase == .down ? number + 1 : number) }
    }

    func press(_ receiver: Receiver, at point: CGPoint) -> Bool {
        if let keyable = receiver.keyable {
            if pinned, keyable != window {
                guard let sheet = Self.window(numbered: keyable, of: pid, live: live), Self.isSheet(sheet, on: element) else { return false }
            }
            guard pinned || keyable == window || holds(keyable) else { return false }
            guard Self.focusedWindow(of: pid, live: live).flatMap(Self.number) == keyable || makeKey(keyable) else { return false }
            if !pinned, keyable != window {
                move(to: Window(number: keyable, element: MacAXExecutionLane.sync {
                    Self.hitElement(pid: pid, at: point).flatMap(Self.window(of:)).flatMap { Self.number($0) == keyable ? $0 : nil }
                }))
            }
        }
        state.withLock { $0.press = receiver; $0.pressNumber += 1; $0.keyboard = nil }
        return true
    }

    func address(_ event: CGEvent, to receiver: Receiver) {
        guard let place = Self.setWindowLocation, let field = CGEventField(rawValue: 51) else { return }
        event.setIntegerValueField(field, value: Int64(receiver.window))
        place(event, CGPoint(x: event.location.x - receiver.origin.x, y: event.location.y - receiver.origin.y))
    }

    func keyReceiver(_ event: MacKeyEvent) -> pid_t? {
        if !event.down, let held = state.withLock({ $0.keys.removeValue(forKey: event.keyCode) }) { return held }
        guard !event.down || holdsKeys else { return nil }
        let receiver = keyboard
        state.withLock {
            if event.down { $0.keys[event.keyCode] = receiver }
            if event.unicodeText == nil { $0.keyboard = nil }
        }
        return receiver
    }

    private var keyboard: pid_t {
        if let known = state.withLock({ $0.keyboard }) { return known }
        let receiver = read().key.flatMap { key in Self.windows(of: pid).first { $0.number == key } }.flatMap(twin)?.ownerPID ?? pid
        state.withLock { $0.keyboard = receiver }
        return receiver
    }

    var typesSecretly: Bool {
        Set([pid, keyboard]).contains { receiver in
            MacAXExecutionLane.sync {
                let app = AXUIElementCreateApplication(receiver)
                AXUIElementSetMessagingTimeout(app, 1)
                guard let field = Self.element(app, kAXFocusedUIElementAttribute) else { return false }
                return Self.text(field, kAXRoleAttribute) == "AXSecureTextField" || Self.text(field, kAXSubroleAttribute) == "AXSecureTextField"
            }
        }
    }

    func top(at point: CGPoint) -> MacVisualWindowRecord? {
        var services: [pid_t: Bool] = [:]
        func holds(_ window: MacVisualWindowRecord) -> Bool {
            window.alpha > 0.05 && window.frame.rect.contains(point)
        }
        let own = SystemMacVisualObstructionProbe.windows().filter { window in
            guard holds(window) else { return false }
            if window.ownerPID == pid { return true }
            let service = services[window.ownerPID] ?? serves(window.ownerPID)
            services[window.ownerPID] = service
            return service
        }
        var top = own.first { $0.layer >= 0 } ?? own.first
        if let above = top, above.layer > 0, let hit = hitWindow(at: point), hit != above.number,
           let under = own.first(where: { $0.number == hit }) { top = under }
        let seated = window
        if top == nil, seated > 0 {
            top = SystemMacVisualObstructionProbe.windows(including: CGWindowID(seated)).first(where: holds)
        }
        return top
    }

    func leavesToTheSystem(_ point: CGPoint) -> Bool {
        SystemMacVisualObstructionProbe.onSystemChrome(x: point.x, y: point.y) && (!named || top(at: point) == nil)
    }

    func receiver(at point: CGPoint) -> Receiver? {
        guard let top = top(at: point) else { return nil }
        let hit = twin(of: top) ?? top
        return Receiver(pid: hit.ownerPID, window: hit.number, origin: top.frame.rect.origin, keyable: top.layer == 0 && top.ownerPID == pid ? top.number : nil)
    }

    func shows(at point: CGPoint) -> Bool {
        guard let top = SystemMacVisualObstructionProbe.topmost(in: SystemMacVisualObstructionProbe.windows(own: true), x: point.x, y: point.y)
        else { return false }
        return top.ownerPID == pid || serves(top.ownerPID)
    }

    static func isPage(pid: pid_t, at point: CGPoint) -> Bool {
        MacAXExecutionLane.sync {
            var hit = hitElement(pid: pid, at: point)
            for _ in 0..<64 {
                guard let node = hit, let role = text(node, kAXRoleAttribute), role != kAXWindowRole else { return false }
                if role == "AXWebArea" { return true }
                hit = element(node, kAXParentAttribute)
            }
            return false
        }
    }

    func note(moved: Moved) { state.withLock { $0.moved.append(moved) } }

    func leave(context: MacOperationContext) async {
        guard !state.withLock({ state in defer { state.left = true }; return state.left }) else { return }
        let held = state.withLock { $0 }
        Self.putBack(held.moved)
        putBack()
        let menuStays = menus?.hold(Self.menus(of: pid).subtracting(menusBefore), of: self) == true
        guard behind else { return }
        if !menuStays { deactivate() }
        guard let person = held.person, person != pid, MacPersonInput.pressed(since: held.lastEvent, settle: 0) == nil else { return }
        let front = NSWorkspace.shared.frontmostApplication?.pid
        if front != person { await Self.bringBack(person, context: context) }
        else if front != pid { raise(person) }
    }

    func deactivate() { if behind, !inFront { _ = focus(false) } }

    static func putBack(_ moves: [Moved]) {
        for moved in moves.reversed() {
            let now = position(of: moved.window)
            if now == nil || moved.landed == nil || now == moved.landed { _ = place(moved.window, at: moved.from) }
        }
    }

    private func putBack() {
        let key = read().key
        guard let earlier = state.withLock({ state in defer { state.earlier = nil }; return state.earlier }),
              key != nil || Self.focusedWindow(of: pid, live: live).flatMap(Self.number) == earlier else { return }
        _ = sendKey(earlier)
    }

    private static func bringBack(_ person: pid_t, context: MacOperationContext) async {
        guard let app = NSRunningApplication(processIdentifier: person), !app.isTerminated else { return }
        let windowed = SystemMacVisualObstructionProbe.windows(own: true).contains { $0.ownerPID == person && $0.layer == 0 }
        _ = await MacBodyNerve.holding(pid: person, context: context.with(\.seat, nil), expect: .activateOrRaise, restorationRequested: { _ in true }) {
            await requestFront(person, windowed: windowed && !PersonOnlyWindows.isOwnProcess(person))
        }
    }

    @MainActor private static func requestFront(_ person: pid_t, windowed: Bool) {
        guard let app = NSRunningApplication(processIdentifier: person) else { return }
        PersonOnlyWindows.noteAgentMotor()
        guard windowed, let url = app.bundleURL else {
            app.activate()
            return
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        configuration.addsToRecentItems = false
        NSWorkspace.shared.openApplication(at: url, configuration: configuration, completionHandler: nil)
    }

    private func raise(_ person: pid_t) {
        guard let theirs = Self.focusedWindow(of: person, live: live), let number = Self.number(theirs) else { return }
        let windows = SystemMacVisualObstructionProbe.windows(own: true)
        guard let index = windows.firstIndex(where: { $0.number == number }),
              windows[..<index].contains(where: { $0.ownerPID == pid && $0.layer == 0 && $0.frame.rect.intersects(windows[index].frame.rect) })
        else { return }
        PersonOnlyWindows.noteAgentMotor()
        _ = MacAXExecutionLane.sync { AXUIElementPerformAction(theirs.element, kAXRaiseAction as CFString) }
    }

    private func serves(_ owner: pid_t) -> Bool {
        guard owner != pid, !PersonOnlyWindows.isOwnProcess(owner), Self.responsiblePID?(owner) == pid else { return false }
        return NSRunningApplication(processIdentifier: owner)?.activationPolicy != .regular
    }

    private func twin(of window: MacVisualWindowRecord) -> MacVisualWindowRecord? {
        guard window.ownerPID == pid else { return nil }
        return SystemMacVisualObstructionProbe.windows(everywhere: true).first {
            $0.ownerPID != pid && MacAXWindowIdentity.rectsMatch($0.frame, window.frame) && serves($0.ownerPID)
        }
    }

    static func windows(of pid: pid_t) -> [MacVisualWindowRecord] {
        SystemMacVisualObstructionProbe.windows().filter { $0.ownerPID == pid && $0.alpha > 0.05 }
    }

    static func window(numbered number: Int, of pid: pid_t, live: MacLiveWindows) -> MacAXNativeElementIdentity? {
        MacAXExecutionLane.sync {
            let app = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(app, 1)
            var raw: CFTypeRef?
            guard unsafe AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &raw) == .success else { return nil }
            return (raw as? [AXUIElement])?.lazy.map(MacAXNativeElementIdentity.init(element:)).first { Self.number($0) == number && live.stands($0) }
        }
    }

    static func menus(of pid: pid_t) -> Set<Int> {
        let level = Int(CGWindowLevelForKey(.popUpMenuWindow))
        return Set(windows(of: pid).lazy.filter { $0.layer == level }.map(\.number))
    }

    static func closeMenu(_ number: Int, of pid: pid_t) {
        guard let frame = windows(of: pid).first(where: { $0.number == number })?.frame.rect else { return }
        MacAXExecutionLane.sync {
            var node = hitElement(pid: pid, at: CGPoint(x: frame.midX, y: frame.midY)), menu: AXUIElement?
            for _ in 0..<64 {
                guard let element = node, let role = text(element, kAXRoleAttribute), role != kAXWindowRole else { break }
                if role == kAXMenuRole { menu = element }
                node = Self.element(element, kAXParentAttribute)
            }
            guard let menu else { return }
            PersonOnlyWindows.noteAgentMotor()
            _ = AXUIElementPerformAction(menu, kAXCancelAction as CFString)
        }
    }

    private static func isSheet(_ window: MacAXNativeElementIdentity, on owner: MacAXNativeElementIdentity?) -> Bool {
        MacAXExecutionLane.sync {
            text(window.element, kAXRoleAttribute) == kAXSheetRole
                && element(window.element, kAXParentAttribute).map(MacAXNativeElementIdentity.init(element:)) == owner
        }
    }

    private static func window(of node: AXUIElement) -> MacAXNativeElementIdentity? {
        let holds = [kAXWindowRole, kAXSheetRole].contains(text(node, kAXRoleAttribute))
        return (holds ? node : element(node, kAXWindowAttribute)).map(MacAXNativeElementIdentity.init(element:))
    }

    private static func hitElement(pid: pid_t, at point: CGPoint) -> AXUIElement? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 1)
        var hit: AXUIElement?
        guard unsafe AXUIElementCopyElementAtPosition(app, Float(point.x), Float(point.y), &hit) == .success else { return nil }
        return hit
    }

    private func hitWindow(at point: CGPoint) -> Int? {
        MacAXExecutionLane.sync { Self.hitElement(pid: pid, at: point).flatMap { Self.number(.init(element: $0)) } }
    }

    static func number(_ window: MacAXNativeElementIdentity) -> Int? {
        MacAXExecutionLane.sync { number(of: window.element) }
    }

    static func number(of window: AXUIElement) -> Int? {
        var number: CGWindowID = 0
        guard let read = unsafe windowNumber, unsafe read(window, &number) == .success, number != 0 else { return nil }
        return Int(number)
    }

    static func focusedWindow(of pid: pid_t, live: MacLiveWindows, until: Date? = nil) -> MacAXNativeElementIdentity? {
        MacAXExecutionLane.sync {
            let app = MacAXNativeElementIdentity(element: AXUIElementCreateApplication(pid))
            guard let raw = MacLiveWindows.read(app, kAXFocusedWindowAttribute, until: until).value, CFGetTypeID(raw) == AXUIElementGetTypeID() else { return nil }
            let focused = MacAXNativeElementIdentity(element: raw as! AXUIElement)
            return live.stands(focused, until: until) ? focused : nil
        }
    }

    private static func element(_ owner: AXUIElement, _ attribute: String) -> AXUIElement? {
        var raw: CFTypeRef?
        guard unsafe AXUIElementCopyAttributeValue(owner, attribute as CFString, &raw) == .success,
              let raw, CFGetTypeID(raw) == AXUIElementGetTypeID() else { return nil }
        return (raw as! AXUIElement)
    }

    private static func text(_ element: AXUIElement, _ attribute: String) -> String? {
        var raw: CFTypeRef?
        guard unsafe AXUIElementCopyAttributeValue(element, attribute as CFString, &raw) == .success else { return nil }
        return raw as? String
    }

    static func position(of window: MacAXNativeElementIdentity) -> CGPoint? {
        MacAXExecutionLane.sync {
            var raw: CFTypeRef?
            var point = CGPoint.zero
            guard unsafe AXUIElementCopyAttributeValue(window.element, kAXPositionAttribute as CFString, &raw) == .success,
                  let raw, CFGetTypeID(raw) == AXValueGetTypeID(),
                  unsafe AXValueGetValue(raw as! AXValue, .cgPoint, &point) else { return nil }
            return point
        }
    }

    static func frame(of window: MacAXNativeElementIdentity) -> CGRect? {
        MacAXExecutionLane.sync {
            var raw: CFTypeRef?
            var size = CGSize.zero
            guard let origin = position(of: window),
                  unsafe AXUIElementCopyAttributeValue(window.element, kAXSizeAttribute as CFString, &raw) == .success,
                  let raw, CFGetTypeID(raw) == AXValueGetTypeID(),
                  unsafe AXValueGetValue(raw as! AXValue, .cgSize, &size) else { return nil }
            return CGRect(origin: origin, size: size)
        }
    }

    static func resizes(_ window: MacAXNativeElementIdentity) -> Bool {
        MacAXExecutionLane.sync {
            var settable = DarwinBoolean(false)
            return unsafe AXUIElementIsAttributeSettable(window.element, kAXSizeAttribute as CFString, &settable) == .success && settable.boolValue
        }
    }

    static func size(_ window: MacAXNativeElementIdentity, to size: CGSize) -> AXError {
        MacAXExecutionLane.sync {
            var target = size
            guard let value = unsafe AXValueCreate(.cgSize, &target) else { return .failure }
            PersonOnlyWindows.noteAgentMotor()
            return AXUIElementSetAttributeValue(window.element, kAXSizeAttribute as CFString, value)
        }
    }

    static func place(_ window: MacAXNativeElementIdentity, at point: CGPoint) -> AXError {
        MacAXExecutionLane.sync {
            var target = point
            guard let value = unsafe AXValueCreate(.cgPoint, &target) else { return .failure }
            PersonOnlyWindows.noteAgentMotor()
            return AXUIElementSetAttributeValue(window.element, kAXPositionAttribute as CFString, value)
        }
    }

    private func focus(_ on: Bool) -> Bool {
        send(window) { record in
            record[0x08] = 0x0d
            record[0x8a] = on ? 1 : 2
        }
    }

    private func makeKey(_ number: Int) -> Bool {
        if let now = Self.focusedWindow(of: pid, live: live).flatMap(Self.number), now != number {
            state.withLock { if $0.earlier == nil { $0.earlier = now } }
        }
        return number == 0 || sendKey(number)
    }

    private func sendKey(_ number: Int) -> Bool {
        [UInt8(1), 2].allSatisfy { kind in
            send(number) { record in
                record[0x08] = kind
                record[0x3a] = 0x10
                for index in 0x20..<0x30 { record[index] = 0xff }
            }
        }
    }

    private func send(_ number: Int, _ fill: (inout [UInt8]) -> Void) -> Bool {
        guard let post = unsafe Self.postRecord else { return false }
        var record = [UInt8](repeating: 0, count: 0xf8)
        record[0x04] = 0xf8
        for index in 0..<4 { record[0x3c + index] = UInt8(truncatingIfNeeded: number >> (8 * index)) }
        fill(&record)
        return unsafe post(process, record) == 0
    }
}

extension MacOperationContext {
    func keyed<Value>(_ needed: Bool = true, isolation: isolated (any Actor)? = #isolation, _ work: () async throws -> Value) async rethrows -> Value {
        guard needed, let seat else { return try await work() }
        return try await seat.keyed(context: self, work)
    }
}
