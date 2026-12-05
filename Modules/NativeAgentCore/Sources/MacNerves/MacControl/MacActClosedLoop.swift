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

    /// Refuse non-editable targets rather than activating them through a typing approximation.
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

    /// Try modal dismiss labels from least destructive to most so a sheet offering Cancel and OK is cancelled.
    public static let dismissLabels: [String] = ["cancel", "close", "dismiss", "done", "ok"]

    public static func clampedWaitMs(_ requested: Int?) -> Int {
        guard let requested else { return defaultWaitMs }
        return max(0, min(requested, maxWaitMs))
    }


    /// Synthesized input targets the key window independently of AX anchors; unknown foreground ownership refuses.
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
        /// Compare concrete window handles for key ownership; descriptive identity matching tolerates retitles and its sole-candidate rule cannot prove which
        /// window is focused.
        frameWindowHandle: Int?,
        focusedWindowHandle: Int?,
        frameWindowTitle: String?,
        focusedWindowTitle: String?,
        /// When focus is unknown, a known single-window app has no window ambiguity; multiple windows prove nothing. Nil leaves the source's window count
        /// unknown.
        appWindowCount: Int? = nil
    ) -> KeyWindowRefusal? {
        let frameWindowTitle = receiptText(frameWindowTitle)
        let focusedWindowTitle = receiptText(focusedWindowTitle)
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
        if let frameWindowHandle, let focusedWindowHandle, frameWindowHandle != focusedWindowHandle {
            return KeyWindowRefusal(
                reason: "window_not_key",
                note: "the right app is frontmost, but its key window is not the one this frame "
                    + "describes (key: \(focusedWindowTitle ?? "untitled"); the frame names "
                    + "\(frameWindowTitle ?? "untitled")). A synthesized event goes to the key "
                    + "window — nothing was posted. Bring that window forward and look again."
            )
        }
        // Unknown focus refuses when multiple windows could receive input; a single-window app has no window ambiguity.
        if focusedWindowHandle == nil, let appWindowCount, appWindowCount > 1 {
            return KeyWindowRefusal(
                reason: "key_window_unknown",
                note: "the right app is frontmost, but which of its \(appWindowCount) windows is key "
                    + "could not be read, so there is no way to know whether a synthesized event "
                    + "would land in \(frameWindowTitle ?? "the window this frame describes") or in "
                    + "one of the others — nothing was posted."
            )
        }
        return nil
    }


    /// Handles are references, not leases: rebuilt child paths can point at another control. Recheck live identity before acting.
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
        // Compare labels only when the frame recorded one, using the compiler's title/value identity ordering so popup state stays comparable.
        guard let expectedLabel = normalizedLabel(expectedLabel) else { return nil }
        let live = normalizedLabel(liveTitle) ?? normalizedLabel(liveValue)
        guard let live else { return "label" }
        return live == expectedLabel ? nil : "label"
    }

    /// Two points tolerate layout rounding while remaining below a real row height.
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
        // Focus-derived entries use the same rendered handle, role and contextual redaction as the frame. They have no rect and cannot enter positional
        // matching.
        return MacLookAffordance(
            handle: handle,
            role: focus.role,
            label: focus.label ?? "",
            labelSource: "focus",
            path: focus.path,
            labelJSON: focus.labelJSON
        )
    }

    /// An identity not found in this observation cannot authorize an act; an incomplete/unreadable observation does not prove removal.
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
        // Compare ordinal cohort size as well as label and geometry; removing an identical sibling can otherwise retarget the same handle.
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

    /// Navigation waits for structural transition or deadline; early selection and element destruction alone do not prove it.
    public static let navigationNotificationKinds: Set<String> = [
        // Finder retitles its window to the opened folder, providing a navigation signal.
        "AXTitleChanged",
        "AXFocusedWindowChanged",
        "AXWindowCreated",
        "AXSheetCreated",
    ]

    /// Navigation gets a larger default than immediate value changes because folder loads take longer; the deadline still ends early on a transition.
    public static let navigationWaitMs = 1500

    static func effectWait(collector: MacAXEffectCollector, startedAt: Date) -> EffectWait {
        EffectWait(observed: collector.count() > 0,
            firstNotificationMs: collector.first().map { max(0, Int($0.at.timeIntervalSince(startedAt) * 1000)) },
            notifications: collector.kinds(), notificationCount: collector.count())
    }



    /// Scope dismiss buttons to the current modal's path prefix; a Close button in the window behind must never receive the dismissal.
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
