// Blueprint: | `DreamReport+Completion.swift` | Say how a dream run ended: why it did not complete, or what it wrote |

extension DreamReport {
    public static func completionFailure(_ result: [String: Any]) -> String? {
        let errors = result["errors"] as? [String] ?? []
        guard DoctorReadout.boolValue(result["ok"]) == true, errors.isEmpty else {
            return errors.isEmpty ? "The dream run did not complete successfully." : errors.joined(separator: "; ")
        }
        return nil
    }

    public static func statusText(_ result: [String: Any]) -> String {
        let entries = DoctorReadout.intValue(result["entriesWritten"]) ?? 0
        let disabled = DoctorReadout.boolValue(result["disabled"]) ?? false
        if disabled { return "Dream cycle disabled" }
        if entries <= 0, let reason = result["skipReason"] as? String {
            switch reason {
            case "already_running": return "A dream cycle is already running"
            case "no_new_material": return "No new material to dream about"
            default: return "Dream cycle skipped: \(reason)"
            }
        }
        if entries <= 0 { return "Dream cycle wrote no entries" }
        return entries == 1 ? "Dream cycle wrote 1 entry" : "Dream cycle wrote \(entries) entries"
    }
}
