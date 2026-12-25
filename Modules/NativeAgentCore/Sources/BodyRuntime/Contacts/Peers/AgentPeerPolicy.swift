import ProviderRouting
import Foundation
import PersistenceCore
import NativeAgentCore
// Blueprint: | `AgentPeerPolicy.swift` | `AgentPeerPolicy`, `peerFailure`, `peerAuthorizeInterface` |

package enum AgentPeerPolicy {
    package static func origin(_ url: URL) -> String {
        "\(url.scheme?.lowercased() ?? "")://\(url.host?.lowercased() ?? ""):\(url.port ?? (url.scheme?.lowercased() == "https" ? 443 : 80))"
    }

    package static func peerFailure(_ failure: ProviderFailure.Report, into envelope: inout [String: JSONValue]) {
        envelope["status"] = .string("failed")
        envelope["completed"] = .bool(false)
        envelope["detail"] = .string(failure.errorDescription!)
        envelope["work"] = .string(failure.work.rawValue)
        if let value = try? JSONValue.fromEncodable(failure) {
            envelope["provider_failure"] = value
        }
    }

    package static func peerAuthorizeInterface(_ interface: AgentA2AWire.Interface, cardURL: URL, hasCredential: Bool) throws {
        try AgentPeerHTTP.validateURL(cardURL)
        try AgentPeerHTTP.validateURL(interface.endpoint)
        var candidate = AgentPeerContact(name: "Peer endpoint", endpoint: interface.endpoint, transport: .a2a)
        candidate.credentialKey = nil
        try AgentPeerStore.validate(candidate)
        guard origin(interface.endpoint) == origin(cardURL) else {
            throw ToolFailureError("The agent interface is on a different origin from its card.", effects: .none,
                owner: interface.endpoint.absoluteString,
                nextCall: ToolFailureError.call("app", ["action": .string("agent.contacts")]),
                code: "agent_interface_origin_mismatch", status: .refused,
                instruction: "Read contacts, then configure that origin under its own contact name; do not forward this contact's credential.",
                    recovery: .inspect)
        }
        guard case .array(let alternatives) = interface.securityRequirements,
              case .object(let schemes) = interface.securitySchemes else {
            throw ToolFailureError("The agent card's securityRequirements or securitySchemes has the wrong shape.", effects: .none,
                owner: cardURL.absoluteString, tap: "\(cardURL.absoluteString) → securityRequirements / securitySchemes",
                code: "agent_security_requirements_invalid", status: .refused,
                instruction: "Have the operator of the remote agent correct the card's security requirements and scheme definitions.")
        }
        if alternatives.isEmpty { return }
        var bearerSupported = false
        for requirement in alternatives {
            guard case .object(let rawEntries) = requirement else { continue }
            let entries: [String: JSONValue]
            if interface.version == "1.0" {
                guard case .object(let values)? = rawEntries["schemes"] else { continue }
                entries = values
            } else { entries = rawEntries }
            if entries.isEmpty { return }
            let supported = entries.allSatisfy { name, scopes in
                let scopeList: JSONValue
                if interface.version == "1.0", case .object(let value) = scopes { scopeList = value["list"] ?? .array([]) }
                else { scopeList = scopes }
                guard case .array(let values) = scopeList, values.isEmpty,
                      case .object(let raw)? = schemes[name] else { return false }
                let scheme: [String: JSONValue]
                if case .object(let http)? = raw["httpAuthSecurityScheme"] { scheme = http }
                else { guard raw["type"] == .string("http") else { return false }; scheme = raw }
                guard case .string(let kind)? = scheme["scheme"] else { return false }
                return kind.lowercased() == "bearer"
            }
            if supported {
                bearerSupported = true
                if hasCredential { return }
            }
        }
        if bearerSupported {
            throw ToolFailureError("This agent requires a bearer credential; none is configured.", effects: .none,
                owner: cardURL.absoluteString,
                nextCall: ToolFailureError.call("app", ["action": .string("agent.contacts")]),
                code: "agent_credential_required", status: .refused,
                instruction: """
                    Read contacts and obtain the real token from the operator of the remote agent. Configure the authenticated connection with name, endpoint, transport:a2a and \
                    bearer_token in agent.connect.
                    """, recovery: .inspect)
        }
        throw ToolFailureError("No advertised authentication alternative is supported; this connection supports HTTP bearer authentication without scopes.",
            effects: .none, owner: cardURL.absoluteString, tap: "\(cardURL.absoluteString) → securityRequirements / securitySchemes",
            code: "agent_authentication_unsupported", status: .refused,
            instruction: "Have the operator of the remote agent advertise a supported authentication alternative; a token alone cannot fix an unsupported scheme.")
    }
}

package enum AgentCommunicationError: Error, LocalizedError {
    package enum Code: String, Sendable {
        case answerMissing = "contact_answer_missing"
        case answerUnreadable = "contact_answer_unreadable"
        case appNotInstalled = "contact_app_not_installed"
        case approvalRequired = "contact_approval_required"
        case argumentInvalid = "contact_argument_invalid"
        case argumentMissing = "contact_argument_missing"
        case bundleMissing = "contact_bundle_missing"
        case cardUnsupported = "contact_card_unsupported"
        case connectByName = "contact_connect_by_name"
        case conversationIDInvalid = "contact_conversation_id_invalid"
        case conversationMismatch = "contact_conversation_mismatch"
        case credentialCleanupFailed = "contact_credential_cleanup_failed"
        case credentialMissing = "contact_credential_missing"
        case credentialsUnavailable = "contact_credentials_unavailable"
        case endpointInvalid = "contact_endpoint_invalid"
        case fieldsConflict = "contact_fields_conflict"
        case filterMisplaced = "contact_filter_misplaced"
        case idTooLong = "contact_id_too_long"
        case idsUnsupported = "contact_ids_unsupported"
        case inboundUnavailable = "contact_inbound_unavailable"
        case labelFixed = "contact_label_fixed"
        case labelInvalid = "contact_label_invalid"
        case labelUnsupported = "contact_label_unsupported"
        case messageMismatch = "contact_message_mismatch"
        case noCommandLine = "contact_no_command_line"
        case noLocalChat = "contact_no_local_chat"
        case notSaved = "contact_not_saved"
        case oneConversation = "contact_one_conversation"
        case originMismatch = "contact_origin_mismatch"
        case programChanged = "contact_program_changed"
        case receiptMismatch = "contact_receipt_mismatch"
        case replyPlaceMissing = "contact_reply_place_missing"
        case setupUnavailable = "contact_setup_unavailable"
        case standaloneMessages = "contact_standalone_messages"
        case taskListUnavailable = "contact_task_list_unavailable"
        case textInvalid = "contact_text_invalid"
    }

    case invalid(Code, String)

    package var code: String {
        switch self { case .invalid(let code, _): code.rawValue }
    }

    package var errorDescription: String? {
        switch self { case .invalid(_, let detail): return "Agent communication: \(detail)." }
    }
}
