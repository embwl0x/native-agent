import Foundation
import ApplicationServices
import NativeAgentShared
import NativeAgentCore
import PersistenceCore
// Blueprint: | `MacActClosedLoop.swift` | Closed-loop Mac read identity, focus gates, wait evidence and modal targeting |

public enum MacActClosedLoop {
    public static let notificationKinds: [String] = [
        "AXValueChanged",
        "AXSelectedTextChanged",
        "AXMainWindowChanged",
        "AXFocusedUIElementChanged",
        "AXFocusedWindowChanged",
        "AXWindowCreated",
        "AXSheetCreated",
        "AXUIElementDestroyed",
        "AXTitleChanged",
        "AXLayoutChanged",
        "AXMenuOpened",
        "AXSelectedChildrenChanged",
        "AXRowCountChanged",
        "AXLiveRegionChanged",
    ]

    public static let defaultWaitMs = 300
    public static let maxWaitMs = 2000
    public static let maxDiffRows = 10

    public static let typeableRoles: Set<String> = [
        "AXTextField",
        "AXTextArea",
        "AXComboBox",
        "AXSearchField",
        "AXSecureTextField",
    ]

    public static func canType(role: String) -> Bool { typeableRoles.contains(role) }

    static func replacesTextValue(role: String) -> Bool {
        ["AXTextField", "AXComboBox", "AXSearchField"].contains(role)
    }

    public static func needsFrontReason(_ requestedAction: String) -> String {
        switch requestedAction {
        case "AXPress": return "that control doesn't answer an accessibility press, so it needs a real click"
        case "AXOpen": return "opening it needs a double-click or the app's Open command"
        case "type": return "the field takes neither inserted text nor keys sent to the app while it's in the back"
        case "scroll": return "scrolling it needs the wheel over the window"
        default: return "it needs real input to the window in front"
        }
    }

    public static let dismissLabels: [String] = ["cancel", "close", "dismiss", "done", "ok"]

    public static func clampedWaitMs(_ requested: Int?) -> Int {
        guard let requested else { return defaultWaitMs }
        return max(0, min(requested, maxWaitMs))
    }


    public struct KeyWindowRefusal: Sendable, Equatable {
        public let reason: String
        public let note: String

        public init(reason: String, note: String) {
            self.reason = reason
            self.note = note
        }
    }

    public static func keyWindowRefusal(
        framePid: Int32,
        frontmostPid: Int32?,
        frontmostName: String?,
        frameWindowHandle: Int,
        candidateWindowHandle: Int?,
        frameWindowTitle: String?,
        candidateWindowTitle: String?
    ) -> KeyWindowRefusal? {
        let frameWindowTitle = receiptText(frameWindowTitle)
        let candidateWindowTitle = receiptText(candidateWindowTitle)
        guard let frontmostPid else {
            return KeyWindowRefusal(
                reason: "frontmost_unknown",
                note: "the frontmost application could not be read, so there is no way to know where "
                    + "a synthesized event would land — nothing was posted"
            )
        }
        guard frontmostPid == framePid else {
            let who = frontmostName.map { "\($0) (pid \(frontmostPid))" } ?? "pid \(frontmostPid)"
            return KeyWindowRefusal(
                reason: "window_not_key",
                note: "this frame was captured from pid \(framePid) but \(who) is frontmost now. A "
                    + "synthesized key or mouse event is delivered to the KEY window, so it would have "
                    + "landed in \(who), not in the window you looked at — nothing was posted and "
                    + "nothing was selected. Bring that window to the front and call mac.look again."
            )
        }
        guard let candidateWindowHandle else {
            return KeyWindowRefusal(
                reason: "key_window_unknown",
                note: "the right app is frontmost, but neither its focused window nor a single live window could be confirmed — nothing was posted."
            )
        }
        if frameWindowHandle != candidateWindowHandle {
            return KeyWindowRefusal(
                reason: "window_not_key",
                note: "the right app is frontmost, but the focused or sole live window is not the one this frame "
                    + "describes (live: \(candidateWindowTitle ?? "untitled"); the frame names "
                    + "\(frameWindowTitle ?? "untitled")). A synthesized event goes to the key "
                    + "window — nothing was posted. Bring that window forward and look again."
            )
        }
        return nil
    }


    public static func driftReason(
        expectedRole: String,
        expectedLabel: String?,
        liveRole: String,
        liveTitle: String?,
        liveValue: String?
    ) -> String? {
        if liveRole != expectedRole {
            return "role"
        }
        guard let expectedLabel = normalizedLabel(expectedLabel) else { return nil }
        let live = normalizedLabel(liveTitle) ?? normalizedLabel(liveValue)
        guard let live else { return "label" }
        return live == expectedLabel ? nil : "label"
    }

    public static let positionalDriftTolerancePoints: Double = 2

    public struct IdentityDrift: Sendable, Equatable {
        public let on: String
        public let found: JSONValue
    }

    public static func liveIdentity(
        entry: MacLookFrameEntry,
        percept: MacLookPercept
    ) -> MacLookAffordance? {
        if let affordance = percept.affordances.first(where: { $0.handle == entry.handle }) {
            return affordance
        }
        guard let focus = percept.focus, focus.handle == entry.handle, let handle = focus.handle else {
            return nil
        }
        return MacLookAffordance(
            handle: handle,
            role: focus.role,
            label: focus.label ?? "",
            labelSource: "focus",
            path: focus.path,
            labelJSON: focus.labelJSON
        )
    }

    public static func identityDrift(
        entry: MacLookFrameEntry,
        live: MacLookAffordance?
    ) -> IdentityDrift? {
        guard let live else {
            return IdentityDrift(
                on: "element_absent",
                found: .object([
                    "role": .null,
                    "handle": .null,
                    "label": .null,
                    "note": .string("the recorded control identity could not be confirmed in the live observation"),
                ])
            )
        }
        func foundJSON(_ note: String) -> JSONValue {
            .object([
                "role": .string(live.role),
                "handle": .string(live.handle),
                "label": live.labelJSON
                    ?? MacScreenViewTextRedaction.redactedLegendString(
                        live.label,
                        valueChars: MacAXLimits.hardValueChars
                    ),
                "note": .string(note),
            ])
        }
        if live.handle != entry.handle {
            return IdentityDrift(
                on: "handle",
                found: foundJSON("a different control now renders at that path")
            )
        }
        guard entry.ambiguous else { return nil }
        if let was = entry.ambiguityNote, was != live.handleAmbiguity {
            return IdentityDrift(
                on: "positional_cohort",
                found: foundJSON(
                    "that handle is a position-derived ordinal and the set of identical elements it "
                    + "was numbered within changed (was \"\(was)\", now "
                    + "\"\(live.handleAmbiguity ?? "no longer ambiguous")\")"
                )
            )
        }
        guard let was = entry.frame, let now = live.frame else {
            return IdentityDrift(
                on: "positional_rect_unknown",
                found: foundJSON(
                    "that handle is a position-derived ordinal and the live element publishes no "
                    + "frame, so its identity cannot be confirmed"
                )
            )
        }
        let tolerance = positionalDriftTolerancePoints
        let moved = abs(was.x - now.x) > tolerance
            || abs(was.y - now.y) > tolerance
            || abs(was.w - now.w) > tolerance
            || abs(was.h - now.h) > tolerance
        guard moved else { return nil }
        return IdentityDrift(
            on: "positional_rect",
            found: foundJSON(
                "that handle is a position-derived ordinal and the element at that position moved "
                + "(was \(rectText(was)), now \(rectText(now)))"
            )
        )
    }

    static func rectText(_ frame: MacAXFrame) -> String {
        func short(_ value: Double) -> String { String(format: "%.0f", value) }
        return "\(short(frame.x)),\(short(frame.y)) \(short(frame.w))×\(short(frame.h))"
    }

    static func normalizedLabel(_ text: String?) -> String? {
        text.trimmedNonEmpty
    }


    public struct EffectWait: Sendable, Equatable {
        public let observed: Bool
        public let firstNotificationMs: Int?
        public let notifications: [String]
        public let notificationCount: Int

        public init(
            observed: Bool,
            firstNotificationMs: Int?,
            notifications: [String],
            notificationCount: Int
        ) {
            self.observed = observed
            self.firstNotificationMs = firstNotificationMs
            self.notifications = notifications
            self.notificationCount = notificationCount
        }
    }

    public static let navigationNotificationKinds: Set<String> = [
        "AXTitleChanged",
        "AXFocusedWindowChanged",
        "AXWindowCreated",
        "AXSheetCreated",
    ]

    public static let navigationWaitMs = 1500

    static func effectWait(collector: MacAXEffectCollector, startedAt: Date) -> EffectWait {
        EffectWait(observed: collector.count() > 0,
            firstNotificationMs: collector.first().map { max(0, Int($0.at.timeIntervalSince(startedAt) * 1000)) },
            notifications: collector.kinds(), notificationCount: collector.count())
    }



    public static func dismissTarget(
        in frame: MacLookFrame
    ) -> MacLookFrameEntry? {
        guard let modalPath = frame.modalPath else { return nil }
        let candidates = frame.entries.values.filter { entry in
            entry.path.count > modalPath.count
                && Array(entry.path.prefix(modalPath.count)) == modalPath
        }
        for label in dismissLabels {
            let matches = candidates.filter {
                normalizedLabel($0.label)?.lowercased() == label
            }
            if let best = matches.min(by: { MacPerceptionCompiler.pathIsBefore($0.path, $1.path) }) {
                return best
            }
        }
        return nil
    }
}
