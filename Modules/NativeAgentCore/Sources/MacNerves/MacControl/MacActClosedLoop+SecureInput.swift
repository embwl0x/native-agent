// Blueprint: | `MacActClosedLoop+SecureInput.swift` | Secure field and active secure-input refusals |

extension MacActClosedLoop {
    public struct SecureInputRefusal: Equatable, Sendable {
        public let reason: String
        public let note: String
        public init(reason: String, note: String) {
            self.reason = reason
            self.note = note
        }
    }

    /// Keep secure fields in typeableRoles so password targets receive a specific credential refusal rather than a generic unsupported-verb answer.
    public static let secureFieldRoles: Set<String> = ["AXSecureTextField"]

    public static func isSecureField(role: String) -> Bool {
        secureFieldRoles.contains(role)
    }

    static func isSecureField(role: String, subrole: String?) -> Bool {
        isSecureField(role: role) || subrole.map(isSecureField(role:)) == true
    }

    public static let secureFieldReason = "secure_field_target"
    public static let secureInputReason = "secure_input_active"

    /// Credential entry belongs to the user even when AXSetValue could technically write the field.
    public static func secureFieldRefusal(role: String) -> SecureInputRefusal? {
        guard isSecureField(role: role) else { return nil }
        return SecureInputRefusal(
            reason: secureFieldReason,
            note: "That field is a password field (\(role)) — a secure text field. I do not type "
                + "into one: macOS turns on secure keyboard entry for it, so my keystrokes would "
                + "be swallowed anyway, and filling a credential box is yours to do, not mine. "
                + "Type it yourself and tell me when to carry on."
        )
    }

    public static func secureInputRefusal(active: Bool) -> SecureInputRefusal? {
        guard active else { return nil }
        return SecureInputRefusal(
            reason: secureInputReason,
            note: """
                Secure keyboard entry blocks synthetic typing; nothing was posted. Dismiss or unfocus its source, often a password field, Terminal sudo \
                prompt or password manager, before continuing.
                """
        )
    }
}
