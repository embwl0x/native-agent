import CoreGraphics
import Foundation
import NativeAgentCore
import PersistenceCore
import DeskCore
import ApplicationServices
import AppKit
import Carbon

// Blueprint: | `MacHandRepertoire.swift` | `MacHandRepertoire`: Bounded gestures, the pointer's minimum-jerk reach and drags, balanced holds and residual releases; a chord presses its modifier keys around its key, as a person does |


public enum MacHandStep: Sendable, Equatable {
    case mouse(MacMouseEvent)
    case key(MacKeyEvent)
    case scroll(MacScrollEvent)
    case wait(Duration)
}

extension MacHandStep {
    public var keyEvent: MacKeyEvent? {
        if case .key(let event) = self { return event }
        return nil
    }

    var pointerEvent: MacMouseEvent? {
        switch self {
        case .mouse(let event): event
        case .scroll(let event): MacMouseEvent(phase: .move, button: .left, x: event.x, y: event.y)
        case .key, .wait: nil
        }
    }
}


public enum MacHandRepertoire {


    public static let minimumDragSteps = 2
    public static let maximumDragSteps = 240
    public static let maximumPathPoints = 64
    public static let maximumWaitMilliseconds = 60_000

    public enum ModifierKeyCode {
        public static let command: UInt16 = 55
        public static let shift: UInt16 = 56
        public static let option: UInt16 = 58
        public static let control: UInt16 = 59
        public static let function: UInt16 = 63
    }

    public static func modifierKeyCodes(_ modifiers: MacKeyModifiers) -> [UInt16] {
        var codes: [UInt16] = []
        if modifiers.contains(.command) { codes.append(ModifierKeyCode.command) }
        if modifiers.contains(.control) { codes.append(ModifierKeyCode.control) }
        if modifiers.contains(.function) { codes.append(ModifierKeyCode.function) }
        if modifiers.contains(.option) { codes.append(ModifierKeyCode.option) }
        if modifiers.contains(.shift) { codes.append(ModifierKeyCode.shift) }
        return codes
    }


    public static func move(to point: CGPoint, button: MacMouseButton = .left) -> [MacHandStep] {
        [.mouse(MacMouseEvent(phase: .move, button: button, x: point.x, y: point.y))]
    }

    public static func reach(from start: CGPoint, to end: CGPoint) -> (points: [CGPoint], interval: Duration) {
        let dx = Double(end.x - start.x), dy = Double(end.y - start.y)
        let distance = (dx * dx + dy * dy).squareRoot()
        let milliseconds = reachMilliseconds(distance)
        guard milliseconds > 0 else { return ([], .zero) }
        let count = min(32, Int((Double(milliseconds) / 8).rounded(.up)))
        let bow = (dx >= 0 ? -0.03 : 0.03) * distance
        let points = (1..<count).map { index in
            let along = minimumJerk(Double(index) / Double(count))
            let lift = bow * sin(Double.pi * along)
            return CGPoint(x: Double(start.x) + dx * along - dy / distance * lift,
                           y: Double(start.y) + dy * along + dx / distance * lift)
        }
        return (points + [end], .microseconds(milliseconds * 1_000 / count))
    }

    public static func reachMilliseconds(from start: CGPoint, to end: CGPoint) -> Int {
        reachMilliseconds(hypot(Double(end.x - start.x), Double(end.y - start.y)))
    }

    private static func reachMilliseconds(_ distance: Double) -> Int {
        guard distance >= 6 else { return 0 }
        return Int(min(260, max(70, 70 + 55 * log2(1 + distance / 60))).rounded())
    }

    private static func minimumJerk(_ t: Double) -> Double {
        t * t * t * (10 - 15 * t + 6 * t * t)
    }

    public static func hover(at point: CGPoint, dwellMs: Int) -> [MacHandStep] {
        move(to: point) + [.wait(.milliseconds(clampWait(dwellMs)))]
    }

    public static func press(button: MacMouseButton, at point: CGPoint) -> [MacHandStep] {
        return [.mouse(MacMouseEvent(phase: .down, button: button, x: point.x, y: point.y, clickCount: 1))]
    }

    public static func release(button: MacMouseButton, at point: CGPoint) -> [MacHandStep] {
        return [.mouse(MacMouseEvent(phase: .up, button: button, x: point.x, y: point.y, clickCount: 1))]
    }

    public static func pressAndHold(
        button: MacMouseButton,
        at point: CGPoint,
        holdMs: Int
    ) -> [MacHandStep] {
        press(button: button, at: point)
            + [.wait(.milliseconds(clampWait(holdMs)))]
            + release(button: button, at: point)
    }

    public static func click(
        button: MacMouseButton,
        at point: CGPoint,
        count: Int = 1
    ) -> [MacHandStep] {
        var plan = move(to: point, button: button)
        for index in 1...max(1, min(count, 3)) {
            plan.append(.mouse(MacMouseEvent(phase: .down, button: button, x: point.x, y: point.y, clickCount: index)))
            plan.append(.mouse(MacMouseEvent(phase: .up, button: button, x: point.x, y: point.y, clickCount: index)))
        }
        return plan
    }

    public static func drag(
        button: MacMouseButton = .left,
        from: CGPoint,
        to: CGPoint,
        steps: Int,
        holdMs: Int = 0,
        travelMs: Int = 0
    ) throws -> [MacHandStep] {
        try dragPath(
            button: button,
            through: [from, to],
            stepsPerSegment: max(minimumDragSteps, steps),
            holdMs: holdMs,
            travelMs: travelMs
        )
    }

    public static func dragPath(
        button: MacMouseButton = .left,
        through points: [CGPoint],
        stepsPerSegment: Int = 1,
        holdMs: Int = 0,
        travelMs: Int = 0
    ) throws -> [MacHandStep] {
        guard points.count >= 2 else {
            throw MacHandPathError.needsAtLeastTwoPoints(points.count)
        }
        let path = Array(points.prefix(maximumPathPoints))
        let perSegment = max(1, min(stepsPerSegment, maximumDragSteps))
        let dwell = clampWait(holdMs)
        let travel = clampWait(travelMs)
        let moveCount = (path.count - 1) * perSegment
        var moveIndex = 0

        var plan: [MacHandStep] = [
            .mouse(MacMouseEvent(phase: .down, button: button, x: path[0].x, y: path[0].y, clickCount: 1))
        ]
        if dwell > 0 { plan.append(.wait(.milliseconds(dwell))) }

        for index in 1..<path.count {
            let start = path[index - 1]
            let end = path[index]
            for step in 1...perSegment {
                let delay = travel * (moveIndex + 1) / moveCount - travel * moveIndex / moveCount
                if delay > 0 { plan.append(.wait(.milliseconds(delay))) }
                moveIndex += 1
                let progress = minimumJerk(Double(step) / Double(perSegment))
                plan.append(.mouse(MacMouseEvent(
                    phase: .drag,
                    button: button,
                    x: start.x + (end.x - start.x) * progress,
                    y: start.y + (end.y - start.y) * progress
                )))
            }
        }

        if dwell > 0 { plan.append(.wait(.milliseconds(dwell))) }
        let last = path[path.count - 1]
        plan.append(.mouse(MacMouseEvent(phase: .up, button: button, x: last.x, y: last.y, clickCount: 1)))
        return plan
    }

    public enum MacHandPathError: Error, Equatable, Sendable {
        case needsAtLeastTwoPoints(Int)
    }

    public static func scroll(at point: CGPoint, dx: Int32, dy: Int32, unit: MacScrollUnit = .line) -> [MacHandStep] {
        [.scroll(MacScrollEvent(x: point.x, y: point.y, deltaX: dx, deltaY: dy, unit: unit))]
    }


    public static func type(text: String) -> [MacHandStep] {
        text.flatMap { character in
            let unit = String(character)
            return [
                MacHandStep.key(MacKeyEvent(keyCode: 0, down: true, modifiers: [], unicodeText: unit)),
                .key(MacKeyEvent(keyCode: 0, down: false, modifiers: [], unicodeText: unit)),
            ]
        }
    }

    public static func chord(_ chord: MacKeyChord) -> [MacHandStep] {
        hold(modifiers: chord.modifiers, whileDoing: [
            .key(MacKeyEvent(keyCode: chord.keyCode, down: true, modifiers: [])),
            .key(MacKeyEvent(keyCode: chord.keyCode, down: false, modifiers: [])),
        ])
    }

    public static func hold(
        modifiers: MacKeyModifiers = [],
        keys: [UInt16] = [],
        whileDoing steps: [MacHandStep]
    ) -> [MacHandStep] {
        let held = modifierKeyCodes(modifiers) + keys
        var plan: [MacHandStep] = held.map {
            .key(MacKeyEvent(keyCode: $0, down: true, modifiers: modifiers))
        }

        plan.append(contentsOf: steps.map { step in
            switch step {
            case .key(let event):
                return .key(MacKeyEvent(
                    keyCode: event.keyCode, down: event.down,
                    modifiers: event.modifiers.union(modifiers), unicodeText: event.unicodeText
                ))
            case .mouse(let event):
                return .mouse(MacMouseEvent(
                    phase: event.phase, button: event.button, x: event.x, y: event.y,
                    clickCount: event.clickCount, modifiers: event.modifiers.union(modifiers)
                ))
            case .scroll(let event):
                return .scroll(MacScrollEvent(
                    x: event.x, y: event.y, deltaX: event.deltaX, deltaY: event.deltaY, unit: event.unit,
                    modifiers: event.modifiers.union(modifiers)
                ))
            case .wait: return step
            }
        })
        var remaining = modifiers
        return plan + held.reversed().map { code in
            switch code {
            case ModifierKeyCode.command: remaining.remove(.command)
            case ModifierKeyCode.control: remaining.remove(.control)
            case ModifierKeyCode.function: remaining.remove(.function)
            case ModifierKeyCode.option: remaining.remove(.option)
            case ModifierKeyCode.shift: remaining.remove(.shift)
            default: break
            }
            return MacHandStep.key(MacKeyEvent(keyCode: code, down: false, modifiers: remaining))
        }
    }


    public static func residualHeldKeys(in plan: [MacHandStep]) -> [UInt16] {
        var down: [UInt16] = []
        for step in plan {
            guard case .key(let event) = step else { continue }
            if event.down {
                down.append(event.keyCode)
            } else if let index = down.lastIndex(of: event.keyCode) {
                down.remove(at: index)
            }
        }
        return down
    }

    public static func residualHeldButtons(in plan: [MacHandStep]) -> [MacMouseButton] {
        var down: [MacMouseButton] = []
        for step in plan {
            guard case .mouse(let event) = step else { continue }
            switch event.phase {
            case .down:
                down.append(event.button)
            case .up:
                if let index = down.lastIndex(of: event.button) { down.remove(at: index) }
            case .move, .drag:
                continue
            }
        }
        return down
    }

    public static func isBalanced(_ plan: [MacHandStep]) -> Bool {
        residualHeldKeys(in: plan).isEmpty && residualHeldButtons(in: plan).isEmpty
    }


    private static func clampWait(_ milliseconds: Int) -> Int {
        max(0, min(milliseconds, maximumWaitMilliseconds))
    }
}
