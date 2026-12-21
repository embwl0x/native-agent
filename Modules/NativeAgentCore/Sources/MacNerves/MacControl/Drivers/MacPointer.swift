import Foundation
import Synchronization
import NativeAgentCore
import PersistenceCore
import DeskCore
import ApplicationServices
import CoreGraphics
import AppKit
import Carbon

// Blueprint: | `MacPointer.swift` | `MacMouseEvent`, `MacScrollEvent`, `AgentPointerHold`: where the hand last was; input-owned pointer holds restore the user's cursor; a hover keeps the cursor at its point through its dwell |

public enum MacMouseButton: String, Sendable, Equatable {
    case left
    case right
}

public enum MacMousePhase: String, Sendable, Equatable {
    case move
    case down
    case up
    case drag
}

public struct MacMouseEvent: Sendable, Equatable {
    public let phase: MacMousePhase
    public let button: MacMouseButton
    public let x: Double
    public let y: Double
    public let clickCount: Int
    public let modifiers: MacKeyModifiers

    public init(phase: MacMousePhase, button: MacMouseButton, x: Double, y: Double, clickCount: Int = 1, modifiers: MacKeyModifiers = []) {
        self.phase = phase
        self.button = button
        self.x = x
        self.y = y
        self.clickCount = clickCount
        self.modifiers = modifiers
    }
}

public enum MacScrollUnit: String, Sendable, Equatable {
    case line
    case pixel
}

public struct MacScrollEvent: Sendable, Equatable {
    public static let maxLines = 1_000_000
    public let deltaX: Int32
    public let deltaY: Int32
    public let unit: MacScrollUnit
    public let modifiers: MacKeyModifiers

    public init(deltaX: Int32, deltaY: Int32, unit: MacScrollUnit, modifiers: MacKeyModifiers = []) {
        self.deltaX = deltaX
        self.deltaY = deltaY
        self.unit = unit
        self.modifiers = modifiers
    }
}


enum AgentPointerHold {
    private struct State {
        var held = false
        var personPoint = CGPoint.zero
        var agentPoint: CGPoint?
        var shownPoint: CGPoint?
        var agentSession: String?
        var buttonsDown: Set<MacMouseButton> = []
        var dwelling = false
    }
    private static let state = Mutex(State())

    static var lastAgentPoint: CGPoint? { state.withLock { $0.agentPoint } }

    static func reachStart(session: String?) -> CGPoint? {
        let known = state.withLock { state -> CGPoint? in
            if let point = state.shownPoint ?? state.agentPoint, state.agentSession == session { return point }
            return state.held ? state.personPoint : nil
        }
        return known ?? CGEvent(source: nil)?.location
    }

    static func passed(over point: CGPoint, session: String?) {
        state.withLock { $0.shownPoint = point; $0.agentSession = session }
        PersonOnlyWindows.noteAgentPointer(at: point, pressed: false)
    }

    @discardableResult
    static func begin(warpTo point: CGPoint?) -> CGPoint? {
        state.withLock {
            if $0.held { return $0.agentPoint }
            guard let current = CGEvent(source: nil)?.location else { return nil }
            $0.held = true
            $0.personPoint = current
            CGAssociateMouseAndMouseCursorPosition(0)
            if let point { CGWarpMouseCursorPosition(point) }
            return point ?? current
        }
    }

    static func posted(phase: MacMousePhase?, button: MacMouseButton? = nil, at point: CGPoint, emitted: Bool, session: String? = nil) {
        state.withLock {
            if emitted { $0.agentPoint = point; $0.shownPoint = point; $0.agentSession = session }
            if emitted, let button, phase == .down { $0.buttonsDown.insert(button) }
            if let button, phase == .up { $0.buttonsDown.remove(button) }
            guard $0.held, $0.buttonsDown.isEmpty, !$0.dwelling else { return }
            $0.held = false
            CGWarpMouseCursorPosition($0.personPoint)
            CGAssociateMouseAndMouseCursorPosition(1)
        }
        if emitted { PersonOnlyWindows.noteAgentPointer(at: point, pressed: phase == .down) }
    }

    static func dwell(_ on: Bool) {
        state.withLock {
            $0.dwelling = on
            guard !on, $0.held, $0.buttonsDown.isEmpty else { return }
            $0.held = false
            CGWarpMouseCursorPosition($0.personPoint)
            CGAssociateMouseAndMouseCursorPosition(1)
        }
    }
}

