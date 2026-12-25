import Foundation
import NativeAgentCore
import PersistenceCore
import DeskCore
import ApplicationServices
import CoreGraphics
import AppKit
import Carbon

// Blueprint: | `MacInputEvents.swift` | One route per event: an act on an app's window is posted to that app through its seat, and only what the system itself receives goes out on the screen; per-event driver, target Write and person checks; the agent's pointer travels its reach first where the window shows, and on the screen route posts moves only inside the window it lands in; a scroll to a window is one pixel gesture of the lines asked; reading and held-input release remain available; a stopped gesture lets its held button go where it was pressed, so a stopped drag drops nothing; an arrow or function key carries the Fn and keypad flags a keyboard sends, so system shortcuts such as Mission Control answer |

public protocol MacEventSink: Sendable {
    var isAvailable: Bool { get }
    var secureKeyboardEntryActive: Bool { get }
    func post(key: MacKeyEvent, turn: Turn, context: MacOperationContext) -> Bool
    func post(mouse: MacMouseEvent, turn: Turn, context: MacOperationContext) -> Bool
    func post(travel point: CGPoint, modifiers: MacKeyModifiers, turn: Turn, context: MacOperationContext) -> Bool
    func post(scroll: MacScrollEvent, turn: Turn, context: MacOperationContext) -> Bool
}

public extension MacEventSink {
    var secureKeyboardEntryActive: Bool { false }

    func send(key: MacKeyEvent, turn: Turn, context: MacOperationContext) async throws -> Bool {
        if key.down, context.seat == nil { try await requirePersonKeyboardFree() }
        guard !key.down || context.driver?.allowsInput(context: context) == true else { return false }
        return post(key: key, turn: turn, context: context)
    }

    func send(mouse: MacMouseEvent, turn: Turn, context: MacOperationContext) async throws {
        try await send(mouse: mouse, turn: turn, context: context, validate: { true })
    }

    internal func send(mouse: MacMouseEvent, turn: Turn, context: MacOperationContext,
                       validate: () -> Bool) async throws {
        let target = CGPoint(x: mouse.x, y: mouse.y)
        if let seat = context.seat { return try await send(mouse: mouse, at: target, to: seat, turn: turn, context: context, validate: validate) }
        if mouse.phase == .move || mouse.phase == .down {
            guard let start = AgentPointerHold.reachStart(session: context.session) else {
                throw PersonOnlyWindows.MotorFailure(detail: "The pointer position is unavailable; no event was posted.")
            }
            let reach = MacHandRepertoire.reach(from: start, to: target)
            if !reach.points.isEmpty {
                let windows = SystemMacVisualObstructionProbe.windows()
                let landing = SystemMacVisualObstructionProbe.topmost(in: windows, x: target.x, y: target.y).flatMap {
                    PersonOnlyWindows.isOwnProcess($0.ownerPID)
                        || MacAppActGate.pointRefusal(x: target.x, y: target.y, context: context) != nil ? nil : $0.number
                }
                let path = mouse.phase == .down ? reach.points[...] : reach.points.dropLast()
                try await travel(path, every: reach.interval, to: target) { index, point in
                    let arrives = mouse.phase == .down && index == path.count - 1 && landing != nil
                        && SystemMacVisualObstructionProbe.topmost(in: windows, x: point.x, y: point.y)?.number == landing
                    return arrives ? post(travel: point, modifiers: mouse.modifiers, turn: turn, context: context)
                        : pass(over: point, context: context)
                }
                if mouse.phase == .move { try await Task.sleep(for: reach.interval) }
            }
        }
        try await PersonOnlyWindows.withAgentPointer(at: target, driver: turn.windowDriver) { connections in
            try await MacInputRouting.post(connections: connections) {
                validate() && self.post(mouse: mouse, turn: turn, context: context)
            }
        }
    }

    private func send(mouse: MacMouseEvent, at target: CGPoint, to seat: MacSeat, turn: Turn, context: MacOperationContext,
                      validate: () -> Bool) async throws {
        if mouse.phase == .down, seat.receiver(at: target) == nil {
            throw PersonOnlyWindows.MotorFailure(
                detail: "The app this act is for has no window at (\(Int(mouse.x)), \(Int(mouse.y))), so nothing was sent there.")
        }
        let shown = seat.shows(at: target)
        if shown, mouse.phase == .move || mouse.phase == .down, let start = AgentPointerHold.reachStart(session: context.session) {
            let reach = MacHandRepertoire.reach(from: start, to: target)
            try await travel(reach.points[...], every: reach.interval, to: target) { _, point in pass(over: point, context: context) }
        }
        try Task.checkCancellation()
        guard validate(), post(mouse: mouse, turn: turn, context: context) else {
            throw PersonOnlyWindows.MotorFailure(detail: "Input emission was refused; no event was posted.")
        }
        if shown { AgentPointerHold.passed(over: target, session: context.session, pressed: mouse.phase == .down) }
    }

    private func travel(_ points: ArraySlice<CGPoint>, every interval: Duration, to target: CGPoint, _ step: (Int, CGPoint) -> Bool) async throws {
        for (index, point) in points.enumerated() {
            try await Task.sleep(for: interval)
            guard step(index, point) else {
                throw PersonOnlyWindows.MotorFailure(detail: "Input emission was refused; the pointer stopped on its way to (\(Int(target.x)), \(Int(target.y))).")
            }
        }
    }

    private func pass(over point: CGPoint, context: MacOperationContext) -> Bool {
        guard let driver = context.driver, driver.allowsInput(context: context), !driver.yieldsToPerson(context: context) else { return false }
        AgentPointerHold.passed(over: point, session: context.session)
        return true
    }

    func send(scroll: MacScrollEvent, turn: Turn, context: MacOperationContext) async throws {
        try await send(scroll: scroll, turn: turn, context: context, validate: { true })
    }

    internal func send(scroll: MacScrollEvent, turn: Turn, context: MacOperationContext,
                       validate: () -> Bool) async throws {
        if let seat = context.seat {
            let point = CGPoint(x: scroll.x, y: scroll.y)
            try Task.checkCancellation()
            guard seat.receiver(at: point) != nil else {
                throw PersonOnlyWindows.MotorFailure(
                    detail: "The app this act is for has no window at (\(Int(scroll.x)), \(Int(scroll.y))), so nothing was sent there.")
            }
            guard validate(), post(scroll: scroll, turn: turn, context: context) else {
                throw PersonOnlyWindows.MotorFailure(detail: "Input emission was refused; no event was posted.")
            }
            if seat.shows(at: point) { AgentPointerHold.passed(over: point, session: context.session) }
            return
        }
        try await PersonOnlyWindows.withAgentPointer(at: CGPoint(x: scroll.x, y: scroll.y), driver: turn.windowDriver) { connections in
            try await MacInputRouting.post(connections: connections) {
                validate() && self.post(scroll: scroll, turn: turn, context: context)
            }
        }
    }
}

func requirePersonKeyboardFree() async throws {
    try await PersonOnlyWindows.requireKeyboardFree()
    try Task.checkCancellation()
}

struct DriverCheckedMacEventSink: MacEventSink {
    let base: any MacEventSink
    var isAvailable: Bool { base.isAvailable }
    var secureKeyboardEntryActive: Bool { base.secureKeyboardEntryActive }

    func post(key event: MacKeyEvent, turn: Turn, context: MacOperationContext) -> Bool {
        guard let binding = context.driver, binding.allowsInput(context: context),
              base.post(key: event, turn: turn, context: context) else { return false }
        binding.notePostedEvent(turn: turn)
        let key = "key:\(event.keyCode)"
        if event.down {
            binding.held(key, context: context, release: { [base, context = context.with(\.driver, nil)] in
                base.post(key: MacKeyEvent(keyCode: event.keyCode, down: false), turn: turn, context: context)
            })
        } else { binding.held(key, context: context, release: nil) }
        return true
    }

    func post(mouse event: MacMouseEvent, turn: Turn, context: MacOperationContext) -> Bool {
        guard let binding = context.driver else { return false }
        let key = "mouse:\(event.button)"
        if event.phase == .up {
            guard binding.postHeldRelease(key, context: context, posting: { [base] in base.post(mouse: event, turn: turn, context: context) }) else {
                AgentPointerHold.posted(phase: .up, button: event.button, at: .zero, emitted: false)
                return false
            }
            binding.notePostedEvent(turn: turn)
            return true
        }
        guard binding.allowsInput(context: context), base.post(mouse: event, turn: turn, context: context) else { return false }
        binding.notePostedEvent(turn: turn)
        if event.phase == .down {
            binding.held(key, context: context, release: { [base, context = context.with(\.driver, nil)] in
                base.post(mouse: MacMouseEvent(phase: .up, button: event.button, x: event.x, y: event.y), turn: turn, context: context)
            })
        }
        return true
    }

    func post(travel point: CGPoint, modifiers: MacKeyModifiers, turn: Turn, context: MacOperationContext) -> Bool {
        guard let binding = context.driver, binding.allowsEmission(context: context),
              base.post(travel: point, modifiers: modifiers, turn: turn, context: context) else { return false }
        binding.noteTravelEvent()
        return true
    }

    func post(scroll event: MacScrollEvent, turn: Turn, context: MacOperationContext) -> Bool {
        guard let binding = context.driver, binding.allowsInput(context: context),
              base.post(scroll: event, turn: turn, context: context) else { return false }
        binding.notePostedEvent(turn: turn)
        return true
    }

}


public struct CGEventSink: MacEventSink {
    public init() {}

    public var isAvailable: Bool { true }

    public var secureKeyboardEntryActive: Bool { MacSecureEventInput.isEnabled() }

    private func source() -> CGEventSource? {
        CGEventSource(stateID: .hidSystemState)
    }

    static func hardwareFlags(_ keyCode: UInt16) -> CGEventFlags {
        switch keyCode {
        case 123...126: [.maskSecondaryFn, .maskNumericPad]
        case 64, 79, 80, 90, 96...101, 103, 105...107, 109, 111, 113...122: .maskSecondaryFn
        default: []
        }
    }

    private func flags(_ modifiers: MacKeyModifiers) -> CGEventFlags {
        var out: CGEventFlags = []
        if modifiers.contains(.command) { out.insert(.maskCommand) }
        if modifiers.contains(.shift) { out.insert(.maskShift) }
        if modifiers.contains(.option) { out.insert(.maskAlternate) }
        if modifiers.contains(.control) { out.insert(.maskControl) }
        if modifiers.contains(.function) { out.insert(.maskSecondaryFn) }
        return out
    }

    public func post(key event: MacKeyEvent, turn: Turn, context: MacOperationContext) -> Bool {
        guard let cg = keyEvent(event) else { return false }
        if let seat = context.seat { return deliver(cg, of: seat, release: !event.down, context: context) { seat.keyReceiver(event) } }
        return emitNative(cg, release: !event.down, context: context)
    }

    private func deliver(_ event: CGEvent, of seat: MacSeat, release: Bool, context: MacOperationContext, to receiver: () -> pid_t?) -> Bool {
        guard release || seat.admitsInput(context: context), let pid = receiver(), pid > 0, !PersonOnlyWindows.isOwnProcess(pid) else { return false }
        MacPersonInput.notePosted(addressed: true)
        event.postToPid(pid)
        seat.notePosted()
        context.driver?.noteDelivered(to: seat.pid)
        return true
    }

    private func keyEvent(_ event: MacKeyEvent) -> CGEvent? {
        guard let cg = CGEvent(
            keyboardEventSource: source(),
            virtualKey: CGKeyCode(event.keyCode),
            keyDown: event.down
        ) else { return nil }
        cg.setIntegerValueField(
            .eventSourceUserData,
            value: NativeAgentMacEventIdentity.sourceUserData
        )
        cg.flags = flags(event.modifiers).union(Self.hardwareFlags(event.keyCode))
        if let text = event.unicodeText {
            let units = Array(text.utf16)
            units.withUnsafeBufferPointer { buffer in
                guard let base = unsafe buffer.baseAddress else { return }
                unsafe cg.keyboardSetUnicodeString(stringLength: buffer.count, unicodeString: base)
            }
        }
        return cg
    }

    @discardableResult private func emitNative(_ event: CGEvent, release: Bool, travel: Bool = false, context: MacOperationContext) -> Bool {
        var receiver: pid_t?
        if !release {
            guard context.driver?.allowsEmission(context: context) == true else { return false }
            let refusal: MacAppActRefusal?
            switch event.type {
            case _ where travel: refusal = nil
            case .keyDown:
                receiver = MacKeyFront.app()?.pid
                refusal = MacAppActGate.frontRefusal(pid: receiver, context: context)
            case .leftMouseDown, .rightMouseDown, .otherMouseDown:
                receiver = MacAppActGate.pointPID(x: event.location.x, y: event.location.y)
                refusal = MacAppActGate.refusal(pid: receiver, looking: context.looking, context: context)
            case .mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged:
                refusal = MacAppActGate.pointRefusal(x: event.location.x, y: event.location.y, context: context)
            default: refusal = nil
            }
            guard MacAppActGate.admit(refusal, context: context) else { return false }
            if context.driver?.yieldsToPerson(context: context) == true { return false }
        } else if event.type == .leftMouseUp || event.type == .rightMouseUp || event.type == .otherMouseUp {
            receiver = MacAppActGate.pointPID(x: event.location.x, y: event.location.y)
        }
        MacPersonInput.notePosted(addressed: false)
        event.post(tap: .cghidEventTap)
        if let receiver { context.driver?.noteDelivered(to: receiver) }
        return true
    }

    public func post(mouse event: MacMouseEvent, turn: Turn, context: MacOperationContext) -> Bool {
        pointer(event, travel: false, context: context)
    }

    public func post(travel point: CGPoint, modifiers: MacKeyModifiers, turn: Turn, context: MacOperationContext) -> Bool {
        pointer(MacMouseEvent(phase: .move, button: .left, x: point.x, y: point.y, modifiers: modifiers), travel: true, context: context)
    }

    private func pointer(_ event: MacMouseEvent, travel: Bool, context: MacOperationContext) -> Bool {
        let point = CGPoint(x: event.x, y: event.y)
        guard let cg = mouseEvent(event) else { return false }
        if let seat = context.seat {
            guard let aim = seat.aim(event) else { return false }
            cg.setIntegerValueField(.mouseEventNumber, value: aim.number)
            seat.address(cg, to: aim.receiver)
            return deliver(cg, of: seat, release: event.phase == .up, context: context) {
                event.phase != .down || seat.press(aim.receiver, at: point) ? aim.receiver.pid : nil
            }
        }
        AgentPointerHold.begin(warpTo: nil)
        let posted = emitNative(cg, release: event.phase == .up, travel: travel, context: context)
        AgentPointerHold.posted(phase: event.phase, button: event.button, at: point, emitted: posted, session: context.session)
        return posted
    }

    private func mouseEvent(_ event: MacMouseEvent) -> CGEvent? {
        let point = CGPoint(x: event.x, y: event.y)
        let type: CGEventType
        let button: CGMouseButton
        switch (event.phase, event.button) {
        case (.move, _):          type = .mouseMoved;        button = .left
        case (.down, .left):      type = .leftMouseDown;     button = .left
        case (.up, .left):        type = .leftMouseUp;       button = .left
        case (.drag, .left):      type = .leftMouseDragged;  button = .left
        case (.down, .right):     type = .rightMouseDown;    button = .right
        case (.up, .right):       type = .rightMouseUp;      button = .right
        case (.drag, .right):     type = .rightMouseDragged; button = .right
        }
        guard let cg = CGEvent(
            mouseEventSource: source(),
            mouseType: type,
            mouseCursorPosition: point,
            mouseButton: button
        ) else { return nil }
        cg.setIntegerValueField(
            .eventSourceUserData,
            value: NativeAgentMacEventIdentity.sourceUserData
        )
        if event.phase != .move {
            cg.setIntegerValueField(.mouseEventClickState, value: Int64(max(1, event.clickCount)))
        }
        cg.flags.formUnion(flags(event.modifiers))
        return cg
    }

    public func post(scroll event: MacScrollEvent, turn: Turn, context: MacOperationContext) -> Bool {
        let point = CGPoint(x: event.x, y: event.y)
        if let seat = context.seat { return gesture(event, at: point, on: seat, context: context) }
        guard let cg = wheel(event.unit == .pixel ? .pixel : .line, dx: event.deltaX, dy: event.deltaY, modifiers: event.modifiers) else { return false }
        AgentPointerHold.begin(warpTo: point)
        let posted = emitNative(cg, release: false, context: context)
        AgentPointerHold.posted(phase: nil, at: point, emitted: posted, session: context.session)
        return posted
    }

    private func gesture(_ event: MacScrollEvent, at point: CGPoint, on seat: MacSeat, context: MacOperationContext) -> Bool {
        guard let receiver = seat.receiver(at: point) else { return false }
        let line: Double = event.unit == .pixel ? 1 : MacSeat.isPage(pid: seat.pid, at: point) ? Self.pageLine : source()?.pixelsPerLine ?? Self.viewLine
        let reach = (x: Double(event.deltaX) * line, y: Double(event.deltaY) * line)
        func send(_ phase: Int64, dx: Double = 0, dy: Double = 0) -> Bool {
            guard let cg = wheel(.pixel, dx: Int32(clamping: Int(dx)), dy: Int32(clamping: Int(dy)), modifiers: event.modifiers) else { return false }
            cg.location = point
            cg.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
            cg.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase)
            seat.address(cg, to: receiver)
            return deliver(cg, of: seat, release: phase == Self.scrollEnded, context: context) { receiver.pid }
        }
        guard send(Self.scrollBegan) else { return false }
        var sent = (x: 0.0, y: 0.0)
        for step in 1...Self.scrollSteps {
            let share = Double(step) / Double(Self.scrollSteps)
            let next = (x: (reach.x * share).rounded(), y: (reach.y * share).rounded())
            guard send(Self.scrollChanged, dx: next.x - sent.x, dy: next.y - sent.y) else { break }
            sent = next
        }
        return send(Self.scrollEnded) && sent == (reach.x.rounded(), reach.y.rounded())
    }

    static let pageLine = 40.0
    private static let viewLine = 10.0
    private static let scrollSteps = 6
    private static let scrollBegan: Int64 = 1
    private static let scrollChanged: Int64 = 2
    private static let scrollEnded: Int64 = 4

    private func wheel(_ units: CGScrollEventUnit, dx: Int32, dy: Int32, modifiers: MacKeyModifiers) -> CGEvent? {
        guard let cg = CGEvent(scrollWheelEvent2Source: source(), units: units, wheelCount: 2, wheel1: dy, wheel2: dx, wheel3: 0) else { return nil }
        cg.setIntegerValueField(.eventSourceUserData, value: NativeAgentMacEventIdentity.sourceUserData)
        cg.flags.formUnion(flags(modifiers))
        return cg
    }
}


public func defaultMacEventSink() -> any MacEventSink {
    return CGEventSink()
}
