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
    var outside: String?
    public var closes: Bool
    public var closing: UUID?
    public var folding: [UUID]?
    public var stance: CognitiveCare.Stance?
    public var acted: Bool?
    public var understood: String?
    public var rests: Bool?
    var shared: Share?
    var move: UUID?
    var again: Bool?

    public init(target: Target, moved: Double, by: CognitiveCare.Mover, felt: String, note: String,
                open: String? = nil, closes: Bool = false, stance: CognitiveCare.Stance? = nil, acted: Bool? = nil,
                understood: String? = nil) {
        self.target = target
        self.moved = moved.isFinite ? min(1, max(-1, moved)) : 0
        self.by = by.current
        self.felt = felt
        self.note = note
        self.open = open
        self.closes = closes
        self.stance = stance
        self.acted = acted
        self.understood = understood
    }

    public static func parse(_ raw: Any?, shown: [CognitiveCareLine], reply: String = "",
                             personReplyAt: Date? = nil) -> (judgments: [CognitiveCareJudgment], faults: [String])? {
        guard let items = (raw == nil || raw is NSNull) ? [Any]() : raw as? [Any] else { return nil }
        let ids = Dictionary(shown.map { ($0.key.lowercased(), $0.id) }, uniquingKeysWith: { first, _ in first })
        let asked = Dictionary(shown.map { ($0.key.lowercased(), $0.questions ?? []) }, uniquingKeysWith: { first, _ in first })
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
            let target: Target
            if care == "new" {
                guard let value = object["between"] as? NSNumber, CFGetTypeID(value) == CFBooleanGetTypeID() else {
                    fault(".between", "a new care needs true or false"); continue
                }
                let between = value.boolValue
                guard let about = text(object["about"]) else { fault(".about", "a new care needs about"); continue }
                target = .new(about: String(about.prefix(CognitiveCare.aboutCharacters)), between: between)
            } else {
                guard let id = ids[care] else { fault(".care", "id was not shown: " + care); continue }
                target = .existing(id)
            }
            func drop(_ field: String, _ words: String) { fault(field, words + "; dropped, the rest of the entry kept") }
            let open: String?
            let openValid: Bool
            if let checked = optionalText(object["open"]) {
                open = checked
                openValid = true
            } else {
                open = nil
                openValid = false
                drop(".open", "needs text or null")
            }
            var closes = false
            var closing: UUID?
            let questions = (asked[care] ?? []).map(\.id)
            switch object["closes"] {
            case nil, is NSNull: break
            case let value as NSNumber where CFGetTypeID(value) == CFBooleanGetTypeID():
                if value.boolValue, questions.count != 1 {
                    drop(".closes", "true closes the one question shown on this care, and \(questions.count) were; give the number of the one that closed")
                } else {
                    closes = value.boolValue
                    closing = closes ? questions.first : nil
                }
            case let value as NSNumber:
                if let number = Int(exactly: value.doubleValue), number >= 1, number <= questions.count {
                    closes = true
                    closing = questions[number - 1]
                } else { drop(".closes", "names no open question shown on this care") }
            default: drop(".closes", "needs a boolean, a shown question's number or null")
            }
            if closes, !openValid { closes = false; closing = nil; drop(".closes", "true beside an invalid open is no evidence of closure") }
            var folding: [UUID]?
            switch object["folds"] {
            case nil, is NSNull: break
            case let value as NSNumber where CFGetTypeID(value) == CFBooleanGetTypeID(): folding = value.boolValue ? questions : nil
            default: drop(".folds", "needs a boolean or null")
            }
            if folding != nil, open == nil { folding = nil; drop(".folds", "true needs the open question that takes the others in") }
            var acted: Bool?
            switch object["acted"] {
            case nil, is NSNull: break
            case let value as NSNumber where CFGetTypeID(value) == CFBooleanGetTypeID(): acted = value.boolValue
            default: drop(".acted", "needs a boolean or null")
            }
            if acted == true, by.current != .agent { acted = nil; drop(".acted", "true requires the agent as mover") }
            if acted == true, reply.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                acted = nil
                drop(".acted", "true needs a reply that acts")
            }
            var stance: CognitiveCare.Stance?
            if let raw = object["stance"], !(raw is NSNull) {
                let fields = raw as? [String: Any] ?? [:]
                if let said = text(fields["text"]), let because = text(fields["because"]), let unless = text(fields["wouldChangeMind"]) {
                    stance = CognitiveCare.Stance(text: said, because: because, wouldChangeMind: unless)
                } else {
                    drop(".stance", raw is [String: Any] ? "needs non-blank text, because and wouldChangeMind" : "needs an object or null")
                }
            }
            var judgment = CognitiveCareJudgment(target: target, moved: number.doubleValue, by: by, felt: felt, note: note,
                                                 open: open, closes: closes, stance: stance, acted: acted)
            judgment.closing = closing
            judgment.folding = folding
            if let raw = object["shared"], !(raw is NSNull) {
                if let source = raw as? String, MemoryManagerPromise.quoted(source, in: reply), let personReplyAt, judgment.moved != 0 {
                    judgment.shared = Share(source: source, at: personReplyAt)
                } else {
                    drop(".shared", "needs a nonzero movement and an exact quote from a delivered reply to the user")
                }
            }
            out.append(judgment)
        }
        return (out, faults)
    }
}
