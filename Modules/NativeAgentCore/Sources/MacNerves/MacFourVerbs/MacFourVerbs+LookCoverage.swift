import Foundation
import PersistenceCore
// Blueprint: | `MacFourVerbs+LookCoverage.swift` | `MacFourVerbs.LookCoverage`: one coverage verdict per look; `partial` and `coverage` read the same gaps, and its words name an unreadable action name, state or label only when a control has it; there cut content, unreadable action names, attribute gaps that withhold a control's verbs, editor values, pixel text and a capped or failed menu read are missing and the remaining attribute gaps are metadata, in the detail alone |

extension MacFourVerbs {
    struct LookCoverage {
        let notes: String
        let partial: Bool
        let windowTextComplete: Bool
        let detail: JSONValue

        init(seam: [String: JSONValue], truncated: Bool, unreadableEditors: Int64, visualMissing: Bool, failedOCRTiles: Int64, menuIncomplete: Bool) {
            func count(_ key: String) -> Int64? { MacFourVerbs.int(seam[key]).map { max(0, $0) } }
            let actions = count("actions_unreadable_count") ?? 0
            let withholding = count("attribute_gaps_withholding_count") ?? 0
            let optional = count("attribute_gaps_optional_count") ?? 0
            var missing: [String] = []
            var lines: [String] = []
            if truncated { missing.append("accessibility_content") }
            if actions > 0 { missing.append("action_names") }
            if withholding > 0 { missing.append("control_state_or_label") }
            if let controls = count("controls_unreadable_count"), controls > 0 {
                lines.append("\(controls) control\(controls == 1 ? "" : "s") could not be read whole, so a name, a state or what can be done there may be missing.")
            }
            if unreadableEditors > 0 {
                missing.append("editor_values")
                lines.append("Editor values unreadable (\(unreadableEditors)). Text from their children may be incomplete.")
            }
            let pixelTextMissing = visualMissing || failedOCRTiles > 0
            if pixelTextMissing { missing.append("pixel_text") }
            if failedOCRTiles > 0 {
                lines.append("Pixel text may be incomplete. OCR failed on \(failedOCRTiles) tile(s).")
            }
            windowTextComplete = !truncated && withholding == 0 && unreadableEditors == 0 && !pixelTextMissing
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
