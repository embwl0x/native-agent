import Foundation
import CoreFoundation
import PersistenceCore
import NativeAgentShared
// Blueprint: | `CognitiveCareJudgment.swift` | Decodes checked care judgments and grounds them in presented cares |

public struct CognitiveCareJudgment: Codable, Sendable, Equatable {
    public enum Target: Codable, Sendable, Equatable {
        case existing(UUID)
        case new(about: String, between: Bool)
    }

    struct Share: Codable, Sendable, Equatable {
        let source: String
        let at: Date
    }

    public var target: Target
    public var moved: Double
    public var by: CognitiveCare.Mover
    public var felt: String
    public var note: String
    public var open: String?
    public var closes: Bool
    public var stance: CognitiveCare.Stance?
    public var acted: Bool?
    var shared: Share?

    public init(target: Target, moved: Double, by: CognitiveCare.Mover, felt: String, note: String,
                open: String? = nil, closes: Bool = false, stance: CognitiveCare.Stance? = nil, acted: Bool? = nil) {
        self.target = target
        self.moved = moved.isFinite ? min(1, max(-1, moved)) : 0
        self.by = by.current
        self.felt = felt
        self.note = note
        self.open = open
        self.closes = closes
        self.stance = stance
        self.acted = acted
    }

    public static func parse(_ raw: Any?, shown: [CognitiveCareLine], reply: String = "",
                             personReplyAt: Date? = nil) -> (judgments: [CognitiveCareJudgment], faults: [String])? {
        guard let items = (raw == nil || raw is NSNull) ? [Any]() : raw as? [Any] else { return nil }
        let ids = Dictionary(shown.map { ($0.key.lowercased(), $0.id) }, uniquingKeysWith: { first, _ in first })
        func text(_ value: Any?) -> String? { (value as? String).trimmedNonEmpty }
        func optionalText(_ value: Any?) -> String?? {
            if value == nil || value is NSNull { return .some(nil) }
            guard value is String else { return nil }
            return .some(text(value))
        }
        var out: [CognitiveCareJudgment] = []
        var faults: [String] = []
        for (index, item) in items.enumerated() {
            func fault(_ field: String, _ words: String) { faults.append("cares[\(index)]\(field): \(words)") }
            guard let object = item as? [String: Any] else { fault("", "must be an object"); continue }
            guard let care = text(object["care"])?.lowercased() else { fault(".care", "needs a shown id or new"); continue }
            guard let number = object["moved"] as? NSNumber,
                  CFGetTypeID(number) != CFBooleanGetTypeID(), (-1...1).contains(number.doubleValue) else {
                fault(".moved", "needs a number from -1 to 1"); continue
            }
            guard let by = text(object["by"]).flatMap({ CognitiveCare.Mover(rawValue: $0.lowercased()) }) else {
                fault(".by", "needs a known mover"); continue
            }
            guard let felt = text(object["felt"]) else { fault(".felt", "needs non-blank text"); continue }
            guard let note = text(object["note"]) else { fault(".note", "needs non-blank text"); continue }
            guard let open = optionalText(object["open"]) else { fault(".open", "needs text or null"); continue }
            let closes: Bool
            switch object["closes"] {
            case nil, is NSNull: closes = false
            case let value as NSNumber where CFGetTypeID(value) == CFBooleanGetTypeID(): closes = value.boolValue
            default: fault(".closes", "needs a boolean or null"); continue
            }
            let acted: Bool?
            switch object["acted"] {
            case nil, is NSNull: acted = nil
            case let value as NSNumber where CFGetTypeID(value) == CFBooleanGetTypeID(): acted = value.boolValue
            default: fault(".acted", "needs a boolean or null"); continue
            }
            guard acted != true || by.current == .agent else { fault(".acted", "true requires the agent as mover"); continue }
            var stance: CognitiveCare.Stance?
            if let raw = object["stance"], !(raw is NSNull) {
                guard let fields = raw as? [String: Any] else { fault(".stance", "needs an object or null"); continue }
                guard let said = text(fields["text"]) else { fault(".stance.text", "needs non-blank text"); continue }
                guard let because = text(fields["because"]) else { fault(".stance.because", "needs non-blank text"); continue }
                guard let unless = text(fields["wouldChangeMind"]) else { fault(".stance.wouldChangeMind", "needs non-blank text"); continue }
                stance = CognitiveCare.Stance(text: said, because: because, wouldChangeMind: unless)
            }
            let target: Target
            if care == "new" {
                let between: Bool
                switch object["between"] {
                case nil, is NSNull: between = false
                case let value as NSNumber where CFGetTypeID(value) == CFBooleanGetTypeID(): between = value.boolValue
                default: fault(".between", "needs a boolean or null"); continue
                }
                guard let about = text(object["about"]) else { fault(".about", "a new care needs about"); continue }
                target = .new(about: String(about.prefix(CognitiveCare.aboutCharacters)), between: between)
            } else {
                guard let id = ids[care] else { fault(".care", "id was not shown: " + care); continue }
                target = .existing(id)
            }
            var judgment = CognitiveCareJudgment(target: target, moved: number.doubleValue, by: by, felt: felt, note: note,
                                                 open: open, closes: closes, stance: stance, acted: acted)
            if let raw = object["shared"], !(raw is NSNull) {
                guard let source = raw as? String, MemoryManagerPromise.quoted(source, in: reply),
                      let personReplyAt, judgment.moved != 0 else {
                    fault(".shared", "needs a nonzero movement and an exact quote from a delivered reply to the user")
                    continue
                }
                judgment.shared = Share(source: source, at: personReplyAt)
            }
            out.append(judgment)
        }
        return (out, faults)
    }
}
