import DeskCore
import PersistenceCore
// Blueprint: | `MacScreenViewMark.swift` | Captured AX mark identity, geometry and redacted output |

/// Marks carry the shared AX child path and resolve it fresh at act time rather than trusting a stale element.
public struct MacScreenViewMark: Sendable, Equatable {
    public let mark: Int
    public let role: String
    public let subrole: String?
    public let label: String?
    /// Distinguish owned captions from unreadable or absent names so missing evidence cannot masquerade as a label.
    public let labelSource: String
    public let value: String?
    public let secret: Bool
    public let enabled: Bool?
    public let frame: MacAXFrame
    public let path: [Int]
    public let actions: [String]
    public let actionsUnreadable: String?
    public let attributeGaps: [String]
    public let settableAttributes: [String]
    public let enclosingCaption: MacScreenViewTextRedaction.EnclosingCaptionKinds
    public let labelRedaction: JSONValue?
    public let valueRedaction: JSONValue?
    public init(
        mark: Int,
        role: String,
        subrole: String? = nil,
        label: String? = nil,
        labelSource: String = "title",
        value: String? = nil,
        secret: Bool = false,
        enabled: Bool? = nil,
        frame: MacAXFrame,
        path: [Int],
        actions: [String] = [],
        actionsUnreadable: String? = nil,
        attributeGaps: [String] = [],
        settableAttributes: [String] = [],
        enclosingCaption: MacScreenViewTextRedaction.EnclosingCaptionKinds = .none,
        labelRedaction: JSONValue? = nil,
        valueRedaction: JSONValue? = nil
    ) {
        self.mark = mark
        self.role = role
        self.subrole = subrole
        self.label = label
        self.labelSource = labelSource
        self.value = value
        self.secret = secret
        self.enabled = enabled
        self.frame = frame
        self.path = path
        self.actions = actions
        self.actionsUnreadable = actionsUnreadable
        self.attributeGaps = attributeGaps
        self.settableAttributes = settableAttributes
        self.enclosingCaption = enclosingCaption
        self.labelRedaction = labelRedaction
        self.valueRedaction = valueRedaction
    }
    /// Legend values reach trace, persistence and sync; secure values must use the shared count/digest redaction shape.
    public func toJSON(valueChars: Int = MacAXLimits.hardValueChars) -> JSONValue {
        var object: [String: JSONValue] = [
            "mark": .int(Int64(mark)),
            "role": .string(role),
            "enabled": enabled.map(JSONValue.bool) ?? .null,
            "frame": frame.toJSON(),
            "path": .array(path.map { .int(Int64($0)) }),
            "settable_attributes": .array(settableAttributes.map { .string($0) }),
        ]
        if !attributeGaps.isEmpty {
            object["attribute_gaps"] = .array(attributeGaps.map(JSONValue.string))
        }
        if let actionsUnreadable {
            object["actions_unreadable"] = .string(actionsUnreadable)
        } else {
            object["actions"] = .array(actions.map { .string($0) })
        }
        if let subrole { object["subrole"] = .string(subrole) }
        if let label {
            object["label"] = labelRedaction ?? MacScreenViewTextRedaction.redactedLegendString(
                label,
                valueChars: valueChars,
                // Inferred names can be field values, so enclosing captions apply here too.
                enclosing: enclosingCaption
            )
            if labelSource != "title" { object["label_source"] = .string(labelSource) }
        } else {
            object["label_source"] = .string(labelSource == "unreadable" ? "unreadable" : "none")
        }
        if let value {
            object["value"] = secret
                ? MacInjectionResultRedaction.redactedSecret(value)
                // A row's own caption makes a short CVV a labeled secret, not a bare number.
                : valueRedaction ?? MacScreenViewTextRedaction.redactedLegendString(
                    value,
                    valueChars: valueChars,
                    under: label,
                    enclosing: enclosingCaption
                )
        }
        if secret { object["secret_field"] = .bool(true) }
        return .object(object)
    }
}
