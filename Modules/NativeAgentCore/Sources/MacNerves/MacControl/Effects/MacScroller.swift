import ApplicationServices
import Foundation
import NativeAgentCore
// Blueprint: | `MacScroller.swift` | `MacScroller`: the one owner of a scroll's proof: the nearest area with a scroll bar on the asked axis, its position before, and whether it then moved the asked way, was already at that edge, stayed, or went the other way; every scroll route and the document read judge by it, and it puts a position back |

final class MacScroller: @unchecked Sendable {
    struct Position {
        let value: Double
        let minimum: Double?
        let maximum: Double?

        var atStart: Bool? { minimum.flatMap { $0 <= value ? value == $0 : nil } }
        var atEnd: Bool? {
            guard let minimum, let maximum, minimum < maximum, value >= minimum, value <= maximum else { return nil }
            return value == maximum
        }

        var words: String {
            guard let minimum, let maximum, minimum < maximum else { return "\(value)" }
            return unsafe String(format: "%.1f%%", (value - minimum) / (maximum - minimum) * 100)
        }
    }

    private let owner: AXUIElement
    private let bar: AXUIElement
    private let barAttribute: String
    private let original: NSNumber
    let start: Position

    private init(owner: AXUIElement, bar: AXUIElement, barAttribute: String, original: NSNumber, start: Position) {
        self.owner = owner
        self.bar = bar
        self.barAttribute = barAttribute
        self.original = original
        self.start = start
    }

    static func capture(source: SystemMacAXElementSource, element: AXUIElement, horizontal: Bool = false,
                        needsRestore: Bool = false, context: MacOperationContext) -> MacScroller? {
        MacAXExecutionLane.sync {
            let attribute = horizontal ? kAXHorizontalScrollBarAttribute : kAXVerticalScrollBarAttribute
            var candidate: AXUIElement? = element
            for _ in 0..<32 {
                guard let node = candidate else { return nil }
                _ = source.prepareForRead(node)
                if let bar = MacAXAttributeRead.copyElement(node, attribute, context: context) {
                    let bar = source.prepareForRead(bar)
                    if needsRestore {
                        var settable = DarwinBoolean(false)
                        guard unsafe AXUIElementIsAttributeSettable(bar, kAXValueAttribute as CFString, &settable) == .success,
                              settable.boolValue else { return nil }
                    }
                    guard let original = MacAXAttributeRead.copyRaw(bar, kAXValueAttribute, context: context) as? NSNumber,
                          let start = position(of: bar, value: original, context: context) else { return nil }
                    return MacScroller(owner: node, bar: bar, barAttribute: attribute, original: original, start: start)
                }
                if MacAXAttributeRead.copyString(node, kAXRoleAttribute, context: context) == "AXWindow" { return nil }
                candidate = MacAXAttributeRead.copyElement(node, kAXParentAttribute, context: context)
            }
            return nil
        }
    }

    private static func position(of bar: AXUIElement, value: NSNumber, context: MacOperationContext) -> Position? {
        guard value.doubleValue.isFinite else { return nil }
        func limit(_ attribute: String) -> Double? {
            (MacAXAttributeRead.copyRaw(bar, attribute, context: context) as? NSNumber).flatMap { $0.doubleValue.isFinite ? $0.doubleValue : nil }
        }
        return Position(value: value.doubleValue, minimum: limit(kAXMinValueAttribute), maximum: limit(kAXMaxValueAttribute))
    }

    private func current(context: MacOperationContext) -> NSNumber? {
        guard let held = MacAXAttributeRead.copyElement(owner, barAttribute, context: context), CFEqual(held, bar) else { return nil }
        return MacAXAttributeRead.copyRaw(bar, kAXValueAttribute, context: context) as? NSNumber
    }

    func position(context: MacOperationContext) -> Position? {
        MacAXExecutionLane.sync { current(context: context).flatMap { Self.position(of: bar, value: $0, context: context) } }
    }

    func restore(context: MacOperationContext) {
        MacAXExecutionLane.sync {
            guard let held = current(context: context), held != original,
                  context.driver?.allowsAction(context: context) == true,
                  (try? SystemMacAXElementSource.ensureRenderer(bar, refresh: true, context: context)) != nil,
                  context.driver?.allowsAction(context: context) == true else { return }
            AXUIElementSetAttributeValue(bar, kAXValueAttribute as CFString, original)
        }
    }

    func isRestored(context: MacOperationContext) -> Bool {
        MacAXExecutionLane.sync { current(context: context) == original }
    }

    static let unprovenReasons: Set<String> = ["scroll_unread", "scroll_unmoved", "scroll_edge_reached"]
    static let unread = MacActClosedLoop.ActClassification(status: "acted_unobserved", reason: "scroll_unread",
        note: "That area has no scroll bar I can read, so its position is not known.")

    func judged(_ direction: MacActScrollDirection, context: MacOperationContext) -> MacActClosedLoop.ActClassification {
        guard let now = position(context: context) else { return Self.unread }
        let forward = direction == .down || direction == .right
        guard now.value == start.value else {
            let path = "The scroll bar went from \(start.words) to \(now.words)"
            guard (now.value > start.value) == forward else {
                return .init(status: "acted_mismatch", reason: "scroll_reversed", note: path + ", the other way from \(direction.rawValue).")
            }
            let atEdge = forward ? now.atEnd : now.atStart
            return .init(status: "acted", note: path + (atEdge == true ? ", as far as it goes." : "."))
        }
        let atEdge = (forward ? start.atEnd : start.atStart) == true
        return .init(status: "acted_unobserved", reason: atEdge ? "scroll_edge_reached" : "scroll_unmoved",
            note: atEdge ? "The scroll bar was already as far \(direction.rawValue) as it goes." : "The scroll bar stayed at \(start.words).")
    }
}
