import Foundation
import PersistenceCore
// Blueprint: | `MacFourVerbs+LookCoverage.swift` | `MacFourVerbs.LookCoverage`: one coverage verdict per look; its words, `partial` and `coverage` read the same gaps, where cut content, unreadable action names, attribute gaps that withhold a control's verbs, editor values, pixel text and a capped or failed menu read are missing and the remaining attribute gaps are metadata only |

extension MacFourVerbs {
    struct LookCoverage {
        let notes: String
        let partial: Bool
        let detail: JSONValue

        init(seam: [String: JSONValue], truncated: Bool, unreadableEditors: Int64, failedOCRTiles: Int64, menuIncomplete: Bool) {
            func count(_ key: String) -> Int64? { MacFourVerbs.int(seam[key]).map { max(0, $0) } }
            func cause(_ key: String) -> String { MacFourVerbs.string(seam[key]).map { " (" + $0 + ")" } ?? "" }
            let actions = count("actions_unreadable_count") ?? 0
            let classified = seam["attribute_gaps_withholding_count"] != nil
            let withholding = count(classified ? "attribute_gaps_withholding_count" : "attribute_gaps_count") ?? 0
            let optional = classified ? count("attribute_gaps_optional_count") ?? 0 : 0
            var missing: [String] = []
            var lines: [String] = []
            if truncated { missing.append("accessibility_content") }
            if actions > 0 {
                missing.append("action_names")
                lines.append("Action names unreadable for \(actions) observed element(s)\(cause("actions_unreadable_first_error")); what they can do is unknown.")
            }
            if withholding > 0 {
                missing.append("control_state_or_label")
                let first = cause(classified ? "attribute_gaps_withholding_first_error" : "attribute_gaps_first_error")
                lines.append("Enabled state or label unreadable for \(withholding) observed element(s)\(first); their verbs are withheld.")
            }
            if optional > 0 {
                lines.append("Optional attributes unreadable for \(optional) observed gap(s); metadata only, the read is not partial for it.")
            }
            if unreadableEditors > 0 {
                missing.append("editor_values")
                lines.append("Editor values unreadable (\(unreadableEditors)). Text from their children may be incomplete.")
            }
            if failedOCRTiles > 0 {
                missing.append("pixel_text")
                lines.append("Pixel text may be incomplete. OCR failed on \(failedOCRTiles) tile(s).")
            }
            if menuIncomplete { missing.append("menus") }
            notes = lines.map { $0 + "\n" }.joined()
            partial = !missing.isEmpty
            detail = .object([
                "complete": .bool(missing.isEmpty),
                "missing": .array(missing.map(JSONValue.string)),
                "optional_attribute_gaps": .int(optional),
            ])
        }
    }
}
