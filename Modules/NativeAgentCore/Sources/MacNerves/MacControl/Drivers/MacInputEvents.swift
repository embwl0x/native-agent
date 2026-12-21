import Foundation
import NativeAgentCore
import PersistenceCore
import DeskCore
import ApplicationServices
import CoreGraphics
import AppKit
import Carbon

// Blueprint: | `MacInputEvents.swift` | Per-event driver, target Write and person checks; a pointer move or press travels its reach first, passing over other windows without an event and posting moves only inside the window it lands in; reading and held-input release remain available; a stopped gesture lets its held button go where it was pressed, so a stopped drag drops nothing; an arrow or function key carries the Fn and keypad flags a keyboard sends, so system shortcuts such as Mission Control answer |

public protocol MacEventSink: Sendable {
    var isAvailable: Bool { get }
    var secureKeyboardEntryActive: Bool { get }
    func post(key: MacKeyEvent, turn: Turn, context: MacOperationContext) -> Bool
    func post(mouse: MacMouseEvent, turn: Turn, context: MacOperationContext) -> Bool
    func post(travel point: CGPoint, modifiers: MacKeyModifiers, turn: Turn, context: MacOperationContext) -> Bool
    func post(scroll: MacScrollEvent, turn: Turn, context: MacOperationContext) -> Bool
    func post(key: MacKeyEvent, toPid pid: Int32, turn: Turn, context: MacOperationContext) -> Bool
}

public extension MacEventSink {
    var secureKeyboardEntryActive: Bool { false }
    func post(key: MacKeyEvent, toPid pid: Int32, turn: Turn, context: MacOperationContext) -> Bool { false }

    func send(key: MacKeyEvent, toPid pid: Int32? = nil, turn: Turn, context: MacOperationContext) async throws -> Bool {
        if let pid { return post(key: key, toPid: pid, turn: turn, context: context) }
        if key.down { try await requirePersonKeyboardFree() }
        guard !key.down || context.driver?.allowsEmission(context: context) == true else { return false }
        return post(key: key, turn: turn, context: context)
    }

    func send(mouse: MacMouseEvent, turn: Turn, context: MacOperationContext) async throws {
        try await send(mouse: mouse, turn: turn, context: context, validate: { true })
    }

    internal func send(mouse: MacMouseEvent, turn: Turn, context: MacOperationContext,
                       validate: () -> Bool) async throws {
        let target = CGPoint(x: mouse.x, y: mouse.y)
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
                for (index, point) in path.enumerated() {
                    try await Task.sleep(for: reach.interval)
                    let arrives = mouse.phase == .down && index == path.count - 1 && landing != nil
                        && SystemMacVisualObstructionProbe.topmost(in: windows, x: point.x, y: point.y)?.number == landing
                    guard arrives ? post(travel: point, modifiers: mouse.modifiers, turn: turn, context: context)
                        : pass(over: point, context: context) else {
                        throw PersonOnlyWindows.MotorFailure(detail: "Input emission was refused; the pointer stopped on its way to (\(Int(mouse.x)), \(Int(mouse.y))).")
                    }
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

    private func pass(over point: CGPoint, context: MacOperationContext) -> Bool {
        guard let driver = context.driver, driver.allowsEmission(context: context), !driver.yieldsToPerson(context: context) else { return false }
        AgentPointerHold.passed(over: point, session: context.session)
        return true
    }

    func send(scroll: MacScrollEvent, turn: Turn, context: MacOperationContext) async throws {
        try await send(scroll: scroll, turn: turn, context: context, validate: { true })
    }

    internal func send(scroll: MacScrollEvent, turn: Turn, context: MacOperationContext,
                       validate: () -> Bool) async throws {
        guard let point = AgentPointerHold.lastAgentPoint ?? SystemMacPointerPositionSource().currentPosition().map({ CGPoint(x: $0.x, y: $0.y) }) else {
            throw PersonOnlyWindows.MotorFailure(detail: "The pointer position is unavailable; no scroll was posted.")
        }
        try await PersonOnlyWindows.withAgentPointer(at: point, driver: turn.windowDriver) { connections in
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
        guard let binding = context.driver, binding.allowsEmission(context: context),
              !event.down || MacAppActGate.admit(MacAppActGate.frontRefusal(context: context), context: context),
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

    func post(key event: MacKeyEvent, toPid pid: Int32, turn: Turn, context: MacOperationContext) -> Bool {
        guard let binding = context.driver, binding.allowsAction(context: context),
              base.post(key: event, toPid: pid, turn: turn, context: context) else { return false }
        guard binding.appActRefusal == nil else { return false }
        binding.notePostedEvent(turn: turn)
        let key = "pid:\(pid):\(event.keyCode)"
        if event.down {
            binding.held(key, context: context, release: { [base, context = context.with(\.driver, nil)] in
                base.post(key: MacKeyEvent(keyCode: event.keyCode, down: false), toPid: pid, turn: turn, context: context)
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
        guard binding.allowsEmission(context: context), base.post(mouse: event, turn: turn, context: context) else { return false }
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
        guard let binding = context.driver, binding.allowsEmission(context: context),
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

    public func post(key event: MacKeyEvent, toPid pid: Int32, turn: Turn, context: MacOperationContext) -> Bool {
        guard pid > 0, !PersonOnlyWindows.isOwnProcess(pid), let cg = keyEvent(event) else { return false }
        guard !event.down || MacAppActGate.admit(MacAppActGate.refusal(pid: pid, looking: context.looking, context: context),
            context: context) else { return false }
        if event.down, context.driver?.yieldsToPerson(context: context) == true { return false }
        PersonOnlyWindows.noteAgentMotor()
        MacPersonInput.noteAgentPost(targeted: true)
        cg.postToPid(pid)
        context.driver?.noteDelivered(to: pid)
        return true
    }

    public func post(key event: MacKeyEvent, turn: Turn, context: MacOperationContext) -> Bool {
        guard let cg = keyEvent(event) else { return false }
        return emitNative(cg, release: !event.down, context: context)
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
                receiver = MacKeyFront.app()?.processIdentifier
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
        MacPersonInput.notePostedHIDEvent()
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
        let units: CGScrollEventUnit = event.unit == .pixel ? .pixel : .line
        let scrollPoint = AgentPointerHold.begin(warpTo: AgentPointerHold.lastAgentPoint)
        var posted = false
        defer { scrollPoint.map { AgentPointerHold.posted(phase: nil, at: $0, emitted: posted, session: context.session) } }
        guard let cg = CGEvent(
            scrollWheelEvent2Source: source(),
            units: units,
            wheelCount: 2,
            wheel1: event.deltaY,
            wheel2: event.deltaX,
            wheel3: 0
        ) else { return false }
        cg.setIntegerValueField(
            .eventSourceUserData,
            value: NativeAgentMacEventIdentity.sourceUserData
        )
        cg.flags.formUnion(flags(event.modifiers))
        posted = emitNative(cg, release: false, context: context)
        return posted
    }
}


public func defaultMacEventSink() -> any MacEventSink {
    return CGEventSink()
}
