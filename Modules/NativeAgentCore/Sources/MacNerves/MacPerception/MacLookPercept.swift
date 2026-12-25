import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import DeskCore
import ApplicationServices
import AppKit
import os
import CoreGraphics
import UserNotifications
import SenseCore
import CoreText
import ScreenCaptureKit
// Blueprint: | `MacLookPercept.swift` | Immutable semantic percept, handle and readout vocabulary |
public enum MacLookHandle {
    public static let tokenLength = 6
    public static let ancestorLabelChars = 24
    public static let contentIdentityRoles: Set<String> = [
        "AXRow", "AXCell", "AXOutlineRow", "AXListItem",
    ]
    private static let digits = Array("0123456789abcdefghijklmnopqrstuvwxyz".utf8)
    public static func fingerprint(
        role: String,
        subrole: String?,
        title: String?,
        ancestors: [(role: String, title: String?)],
        contentName: String? = nil
    ) -> String {
        let chain = ancestors.map { ancestor -> String in
            let label = ancestor.title.map { String($0.prefix(ancestorLabelChars)) } ?? ""
            return "\(ancestor.role):\(label)"
        }.joined(separator: "|")
        let content = title == nil ? (contentName.map { "#\($0)" } ?? "") : ""
        return "\(chain)>\(role)/\(subrole ?? "")/\(title ?? "")\(content)"
    }
    public static func ambiguityNote(ordinal: Int, total: Int) -> String {
        "ordinal:\(ordinal) of \(total) identical elements — position-derived, will shift "
            + "if the container reorders; re-look before acting on it"
    }
    public static func token(fingerprint: String) -> String {
        var value = StableHash.fnv1a64(fingerprint)
        var bytes = [UInt8](repeating: 0, count: tokenLength)
        for index in bytes.indices.reversed() {
            bytes[index] = digits[Int(value % 36)]
            value /= 36
        }
        return String(decoding: bytes, as: UTF8.self)
    }
    public static func rendered(token: String, ordinal: Int) -> String {
        ordinal <= 1 ? token : "\(token).\(ordinal)"
    }
    public static func mint(tokens: [String]) -> [(handle: String, ambiguity: String?)] {
        var totals: [String: Int] = [:]
        for token in tokens { totals[token, default: 0] += 1 }
        var seen: [String: Int] = [:]
        return tokens.map { token in
            let ordinal = (seen[token] ?? 0) + 1
            seen[token] = ordinal
            let total = totals[token] ?? 1
            return (rendered(token: token, ordinal: ordinal),
                    total > 1 ? ambiguityNote(ordinal: ordinal, total: total) : nil)
        }
    }
}
public struct MacLookAffordance: Sendable, Equatable {
    public let handle: String
    public let role: String
    public let subrole: String?
    public let label: String
    public let labelSource: String
    public let value: String?
    public let secret: Bool
    public let enabled: Bool?
    public let selected: Bool?
    public let state: String?
    public let frame: MacAXFrame?
    public let path: [Int]
    public let labelJSON: JSONValue?
    public let valueJSON: JSONValue?
    public let handleAmbiguity: String?
    public var handleAmbiguous: Bool { handleAmbiguity != nil }
    public let placeholder: String?
    public let placeholderJSON: JSONValue?
    let inContent: Bool
    public init(
        handle: String,
        role: String,
        subrole: String? = nil,
        label: String,
        labelSource: String,
        value: String? = nil,
        secret: Bool = false,
        enabled: Bool? = nil,
        selected: Bool? = nil,
        frame: MacAXFrame? = nil,
        path: [Int],
        labelJSON: JSONValue? = nil,
        valueJSON: JSONValue? = nil,
        handleAmbiguity: String? = nil,
        placeholder: String? = nil,
        placeholderJSON: JSONValue? = nil,
        state: String? = nil,
        inContent: Bool = false
    ) {
        self.inContent = inContent
        self.handleAmbiguity = handleAmbiguity
        self.placeholder = placeholder
        self.placeholderJSON = placeholderJSON
        self.handle = handle
        self.role = role
        self.subrole = subrole
        self.label = label
        self.labelSource = labelSource
        self.value = value
        self.secret = secret
        self.enabled = enabled
        self.selected = selected
        self.state = state
        self.frame = frame
        self.path = path
        self.labelJSON = labelJSON
        self.valueJSON = valueJSON
    }
    public var displayLabel: String? {
        MacPerceptionCompiler.displayText(label, json: labelJSON)
    }
    public func toJSON(valueChars: Int = MacPerceptionCompiler.affordanceValueChars) -> JSONValue {
        var object: [String: JSONValue] = [
            "handle": .string(handle),
            "role": .string(role),
            "label": labelJSON
                ?? MacScreenViewTextRedaction.redactedLegendString(label, valueChars: valueChars),
            "label_source": .string(labelSource),
            "enabled": enabled.map(JSONValue.bool) ?? .null,
            "path": .array(path.map { .int(Int64($0)) }),
        ]
        if let subrole { object["subrole"] = .string(subrole) }
        if let placeholder {
            object["placeholder"] = placeholderJSON
                ?? MacScreenViewTextRedaction.redactedLegendString(placeholder, valueChars: valueChars)
        }
        if let frame { object["frame"] = frame.toJSON() }
        if let value {
            object["value"] = secret
                ? MacInjectionResultRedaction.redactedSecret(value)
                : (valueJSON ?? MacScreenViewTextRedaction.redactedLegendString(
                    value,
                    valueChars: valueChars,
                    under: label
                ))
        }
        if secret { object["secret_field"] = .bool(true) }
        if let selected { object["selected"] = .bool(selected) }
        if let state { object["state"] = .string(state) }
        if let handleAmbiguity {
            object["handle_ambiguous"] = .bool(true)
            object["handle_ambiguity"] = .string(handleAmbiguity)
        }
        return .object(object)
    }
}
public struct MacLookReadout: Sendable, Equatable {
    public let handle: String?
    public let role: String
    public let text: String
    public let source: String
    public let path: [Int]
    public let nearFocus: Bool
    public let inModal: Bool
    public let textJSON: JSONValue?
    public let handleAmbiguity: String?
    public var handleAmbiguous: Bool { handleAmbiguity != nil }
    public init(
        handle: String?,
        role: String,
        text: String,
        source: String,
        path: [Int],
        nearFocus: Bool = false,
        inModal: Bool = false,
        textJSON: JSONValue? = nil,
        handleAmbiguity: String? = nil
    ) {
        self.handle = handle
        self.role = role
        self.text = text
        self.source = source
        self.path = path
        self.nearFocus = nearFocus
        self.inModal = inModal
        self.textJSON = textJSON
        self.handleAmbiguity = handleAmbiguity
    }
    public var displayText: String? {
        MacPerceptionCompiler.displayText(text, json: textJSON)
    }
    public func toJSON(valueChars: Int = MacPerceptionCompiler.affordanceValueChars) -> JSONValue {
        var object: [String: JSONValue] = [
            "role": .string(role),
            "text": textJSON
                ?? MacScreenViewTextRedaction.redactedLegendString(text, valueChars: valueChars),
            "source": .string(source),
            "path": .array(path.map { .int(Int64($0)) }),
        ]
        if let handle { object["handle"] = .string(handle) }
        if nearFocus { object["near_focus"] = .bool(true) }
        if inModal { object["in_modal"] = .bool(true) }
        if let handleAmbiguity {
            object["handle_ambiguous"] = .bool(true)
            object["handle_ambiguity"] = .string(handleAmbiguity)
        }
        return .object(object)
    }
}
public struct MacLookLandmark: Sendable, Equatable {
    public let kind: String
    public let role: String
    public let label: String?
    public let depth: Int
    public let path: [Int]
    public let frame: MacAXFrame?
    public let enabled: Bool?
    public let labelJSON: JSONValue?
    public init(
        kind: String,
        role: String,
        label: String?,
        depth: Int,
        path: [Int],
        frame: MacAXFrame? = nil,
        labelJSON: JSONValue? = nil,
        enabled: Bool? = nil
    ) {
        self.kind = kind
        self.role = role
        self.label = label
        self.depth = depth
        self.path = path
        self.frame = frame
        self.labelJSON = labelJSON
        self.enabled = enabled
    }
    public func toJSON(valueChars: Int = MacPerceptionCompiler.affordanceValueChars) -> JSONValue {
        var object: [String: JSONValue] = [
            "kind": .string(kind),
            "role": .string(role),
            "depth": .int(Int64(depth)),
            "path": .array(path.map { .int(Int64($0)) }),
        ]
        if let label {
            object["label"] = labelJSON
                ?? MacScreenViewTextRedaction.redactedLegendString(label, valueChars: valueChars)
        }
        if let frame { object["frame"] = frame.toJSON() }
        return .object(object)
    }
}
public struct MacLookModal: Sendable, Equatable {
    public let role: String
    public let subrole: String?
    public let label: String?
    public let path: [Int]
    public let labelJSON: JSONValue?
    public init(role: String, subrole: String?, label: String?, path: [Int], labelJSON: JSONValue? = nil) {
        self.role = role
        self.subrole = subrole
        self.label = label
        self.path = path
        self.labelJSON = labelJSON
    }
    public var displayLabel: String? { MacPerceptionCompiler.displayText(label, json: labelJSON) }
    public func toJSON(valueChars: Int = MacPerceptionCompiler.affordanceValueChars) -> JSONValue {
        var object: [String: JSONValue] = [
            "role": .string(role),
            "path": .array(path.map { .int(Int64($0)) }),
        ]
        if let subrole { object["subrole"] = .string(subrole) }
        if let label {
            object["label"] = labelJSON
                ?? MacScreenViewTextRedaction.redactedLegendString(label, valueChars: valueChars)
        }
        return .object(object)
    }
}
public struct MacLookFocus: Sendable, Equatable {
    public let role: String
    public let label: String?
    public let handle: String?
    public let path: [Int]
    public let labelJSON: JSONValue?
    public let selectionRange: NSRange?
    public let enabled: Bool?
    public init(role: String, label: String?, handle: String?, path: [Int], labelJSON: JSONValue? = nil, selectionRange: NSRange? = nil, enabled: Bool? = nil) {
        self.role = role
        self.label = label
        self.handle = handle
        self.path = path
        self.labelJSON = labelJSON
        self.selectionRange = selectionRange
        self.enabled = enabled
    }
    public var displayLabel: String? { MacPerceptionCompiler.displayText(label, json: labelJSON) }
    public func toJSON(valueChars: Int = MacPerceptionCompiler.affordanceValueChars) -> JSONValue {
        var object: [String: JSONValue] = [
            "role": .string(role),
            "path": .array(path.map { .int(Int64($0)) }),
        ]
        if let handle { object["handle"] = .string(handle) }
        if let selectionRange {
            object["selection_range"] = .object([
                "location": .int(Int64(selectionRange.location)),
                "length": .int(Int64(selectionRange.length)),
                "unit": .string("utf16"),
            ])
        }
        if let label {
            object["label"] = labelJSON
                ?? MacScreenViewTextRedaction.redactedLegendString(label, valueChars: valueChars)
        }
        return .object(object)
    }
}
public struct MacLookPercept: Sendable, Equatable {
    public let app: MacAXAppInfo?
    public let windowTitle: String?
    public let focus: MacLookFocus?
    public let modal: MacLookModal?
    public let landmarks: [MacLookLandmark]
    public let affordances: [MacLookAffordance]
    public let unlabeledByRole: [String: Int]
    public let affordancesOmitted: Int
    public let interactiveCount: Int
    public let labeledCount: Int
    public let truncated: Bool
    public let truncationReasons: [String]
    public let skippedAtLeast: Int
    public let readFailures: [String]
    public let windowTitleJSON: JSONValue?
    public let readouts: [MacLookReadout]
    let raised: Int
    private let readoutLimit: Int?
    public init(
        app: MacAXAppInfo?,
        windowTitle: String?,
        focus: MacLookFocus?,
        modal: MacLookModal?,
        landmarks: [MacLookLandmark],
        affordances: [MacLookAffordance],
        unlabeledByRole: [String: Int],
        affordancesOmitted: Int,
        interactiveCount: Int,
        labeledCount: Int,
        truncated: Bool,
        truncationReasons: [String],
        skippedAtLeast: Int,
        readFailures: [String] = [],
        windowTitleJSON: JSONValue? = nil,
        readouts: [MacLookReadout] = [],
        raised: Int = 0,
        readoutLimit: Int? = nil
    ) {
        self.raised = raised
        self.readouts = readouts
        self.readoutLimit = readoutLimit
        self.app = app
        self.windowTitle = windowTitle
        self.focus = focus
        self.modal = modal
        self.landmarks = landmarks
        self.affordances = affordances
        self.unlabeledByRole = unlabeledByRole
        self.affordancesOmitted = affordancesOmitted
        self.interactiveCount = interactiveCount
        self.labeledCount = labeledCount
        self.readFailures = readFailures
        self.truncated = truncated
        self.truncationReasons = truncationReasons
        self.skippedAtLeast = skippedAtLeast
        self.windowTitleJSON = windowTitleJSON
    }
    func displayReadouts() -> (rows: [MacLookReadout], omitted: Int) {
        var controlText: [[Int]: Set<String>] = [:]
        var siblingCaptions: [[Int]: Set<String>] = [:]
        for control in affordances {
            let words = TextNormalization.trimmedLowercased(control.label)
            controlText[control.path, default: []].insert(words)
            siblingCaptions[Array(control.path.dropLast()), default: []].insert(words)
        }
        var seen = Set([windowTitle, modal?.label].compactMap { $0.map(TextNormalization.trimmedLowercased) })
        var keptPaths = Set<[Int]>()
        for readout in readouts.sorted(by: { MacPerceptionCompiler.pathIsBefore($0.path, $1.path) }) {
            let words = TextNormalization.trimmedLowercased(readout.text)
            let path = readout.path
            if siblingCaptions[Array(path.dropLast())]?.contains(words) == true
                || (0..<path.count).contains(where: { controlText[Array(path.prefix($0))]?.contains(words) == true }) { continue }
            if seen.insert(words).inserted { keptPaths.insert(path) }
        }
        let ranked = readouts.filter { keptPaths.contains($0.path) }
        guard let readoutLimit, ranked.count > readoutLimit else { return (ranked, 0) }
        return (Array(ranked.prefix(readoutLimit)), ranked.count - readoutLimit)
    }
    public func glanceLine(leading: MacLookReadout? = nil) -> String {
        var parts: [String] = []
        let appName = app?.name ?? "unknown app"
        if let title = MacPerceptionCompiler.displayText(windowTitle, json: windowTitleJSON) {
            parts.append("\(appName) — \"\(title)\"")
        } else {
            parts.append(appName)
        }
        if let reads = (leading ?? displayReadouts().rows.first)?.displayText {
            parts.append("reads: \"\(MacAccessibilityReader.truncate(reads, to: 40))\"")
        }
        parts.append("\(interactiveCount) controls (\(labeledCount) labeled)")
        if let focus {
            let label = focus.displayLabel
            parts.append(label.map { "focus: \(focus.role) \"\($0)\"" } ?? "focus: \(focus.role)")
        }
        if let modal {
            parts.append("MODAL: \(modal.displayLabel ?? modal.role)")
        }
        let examples = affordances.lazy
            .filter { $0.role == "AXButton" || $0.role == "AXMenuButton" || $0.role == "AXPopUpButton" }
            .compactMap { $0.displayLabel }
            .prefix(5)
        if !examples.isEmpty {
            parts.append("e.g. \(examples.joined(separator: ", "))")
        }
        let line = parts.joined(separator: " · ")
        return MacAccessibilityReader.truncate(line, to: MacPerceptionCompiler.glanceMaxChars)
    }
    public func lookJSON(
        byteBudget: Int? = MacPerceptionCompiler.lookByteBudget,
        valueChars: Int = MacPerceptionCompiler.affordanceValueChars,
        envelope: ([String: JSONValue]) -> [String: JSONValue]
    ) throws -> JSONValue {
        let controls = affordances.map { $0.toJSON(valueChars: valueChars) }
        let display = displayReadouts()
        let readings = display.rows.map { $0.toJSON(valueChars: valueChars) }
        let ambiguousHandles = affordances.count(where: \.handleAmbiguous) + display.rows.count(where: \.handleAmbiguous)
        func render(keeping count: Int) throws -> (json: JSONValue, bytes: Int) {
            let rowCount = min(controls.count, max(count / 2, count - readings.count))
            let readoutCount = count - rowCount
            let dropped = controls.count - rowCount
            let readoutsDropped = readings.count - readoutCount
            var object: [String: JSONValue] = [
                "grade": .string("look"),
                "app": app?.toJSON() ?? .null,
                "window": windowTitle.map {
                    windowTitleJSON
                        ?? MacScreenViewTextRedaction.redactedLegendString($0, valueChars: valueChars)
                } ?? .null,
                "focus": focus?.toJSON(valueChars: valueChars) ?? .null,
                "modal": modal?.toJSON(valueChars: valueChars) ?? .null,
                "landmarks": .array(landmarks.map { $0.toJSON(valueChars: valueChars) }),
                "affordances": .array(dropped == 0 ? controls : Array(controls.prefix(rowCount))),
                "affordance_count": .int(Int64(rowCount)),
                "affordances_truncated": .bool(dropped > 0 || affordancesOmitted > 0),
                "affordances_omitted": .int(Int64(affordancesOmitted + dropped)),
                "affordances_dropped_for_bytes": .int(Int64(dropped)),
                "unlabeled": .object(unlabeledByRole.mapValues { .int(Int64($0)) }),
                "interactive_count": .int(Int64(interactiveCount)),
                "labeled_count": .int(Int64(labeledCount)),
                "truncated": .bool(truncated),
                "truncation_reasons": .array(truncationReasons.map { .string($0) }),
                "read_failures": .array(readFailures.map(JSONValue.string)),
                "skipped_at_least": .int(Int64(skippedAtLeast)),
                "readouts": .array(readoutsDropped == 0 ? readings : Array(readings.prefix(readoutCount))),
                "readout_count": .int(Int64(readoutCount)),
                "readouts_omitted": .int(Int64(display.omitted + readoutsDropped)),
                "readouts_dropped_for_bytes": .int(Int64(readoutsDropped)),
                "affordance_ranking": .string(MacPerceptionCompiler.affordanceRankingName),
            ]
            if ambiguousHandles > 0 {
                object["ambiguous_handles"] = .int(Int64(ambiguousHandles))
                object["handles_note"] = .string(
                    "\(ambiguousHandles) handle(s) here are position-derived ordinals among "
                    + "identical elements — they will shift if the container reorders; re-look "
                    + "before acting on one."
                )
            }
            guard let byteBudget else { return (.object(envelope(object)), 0) }
            object["byte_budget"] = .int(Int64(byteBudget))
            let perceptBytes = try size(.object(object))
            object = envelope(object)
            object["percept_bytes"] = .int(Int64(perceptBytes))
            object["bytes"] = .int(0)
            while true {
                let bytes = try size(.object(object))
                if bytes > byteBudget, object["byte_budget_exceeded"] != .bool(true) {
                    object["byte_budget_exceeded"] = .bool(true)
                    continue
                }
                if object["bytes"] == .int(Int64(bytes)) { return (.object(object), bytes) }
                object["bytes"] = .int(Int64(bytes))
            }
        }
        func size(_ value: JSONValue) throws -> Int {
            try value.serializedData(pretty: false).count
        }
        var upper = controls.count + readings.count
        let full = try render(keeping: upper)
        guard let limit = byteBudget, full.bytes > limit, upper > 0 else { return full.json }
        var lower = 0
        var best: JSONValue?
        while lower + 1 < upper {
            let count = (lower + upper) / 2
            let candidate = try render(keeping: count)
            if candidate.bytes <= limit {
                best = candidate.json
                lower = count
            } else {
                upper = count
            }
        }
        if let best { return best }
        return try render(keeping: 0).json
    }
}
