import PersistenceCore
// Blueprint: | `MacFourVerbsReply+Shown.swift` | `shown`: a Mac act's receipt as the agent reads it: what it came to stands in `came`, so its first line and the fields that judge the same thing are not said again; the receipt itself keeps them for the scripts that read them |

extension MacFourVerbsReply {
    private static let judged: Set<String> = [
        "verification", "verified", "verification_scope", "verification_evidence", "status_reason", "status_note", "message", "step_outcomes",
        "unverified_steps", "first_unverified_step", "activation_verified", "observed_destination", "ax_cause", "ax_readback",
        "ax_emission_attempted", "ax_native_code", "ax_outcome", "ax_outcomes", "ax_delivered",
    ]

    public static func shown(_ receipt: [String: JSONValue], action: JSONValue?) -> [String: JSONValue] {
        guard action?.stringValue?.hasPrefix("mac.") == true else { return receipt }
        var fields = plain(receipt)
        if case .object(let body)? = fields["result"] { fields["result"] = .object(plain(body)) }
        return fields
    }

    private static func plain(_ body: [String: JSONValue]) -> [String: JSONValue] {
        guard body[ActCame.key] != nil, let came = ActCame(in: body) else { return body }
        var fields = body.filter { !judged.contains($0.key) }
        if let said = fields["text"]?.stringValue { fields["text"] = .string(text(said, without: came.words)) }
        if came.words != nil, fields["says"]?.stringValue == came.words { fields["says"] = nil }
        for key in ["detail", "output"] {
            if case .object(let inner)? = fields[key] { fields[key] = .object(inner.filter { !judged.contains($0.key) }) }
        }
        return fields
    }
}
