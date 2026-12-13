import PersistenceCore
import Foundation
import NativeAgentCore
// Blueprint: | `AgentPeerStoreError.swift` | Checked contact-store failures and repair instructions. |

public enum AgentPeerStoreError: String, Error, LocalizedError, Sendable {
    case invalidContact, invalidEndpoint, invalidCredentialReference, invalidConfiguration
    case tooManyContacts, configurationTooLarge, unreadableConfiguration
    public var errorDescription: String? {
        switch self {
        case .invalidContact: return "Contact identity, name or conversation settings are invalid."
        case .invalidEndpoint: return """
            Endpoint does not match this contact's transport. Network routes require HTTPS or explicit loopback HTTP without credentials, query or \
            fragment; desktop routes require an exact app bundle identifier; recipe routes require a valid host identity and any configured \
            starting folder.
            """
        case .invalidCredentialReference: return "Credential reference must belong to this contact's dedicated namespace."
        case .invalidConfiguration: return "Saved contacts are invalid; existing bytes were preserved."
        case .tooManyContacts: return "Contact limit reached (128)."
        case .configurationTooLarge: return "Saved contacts exceed 1048576 bytes."
        case .unreadableConfiguration: return "Saved contacts cannot be read safely; existing bytes were preserved."
        }
    }

    func failure(file: URL? = nil) -> ToolFailureError {
        let read = ToolFailureError.call("app", ["action": .string("agent.contacts")])
        var instruction: String
        switch self {
        case .tooManyContacts:
            instruction = "Read contacts, then disconnect an unused contact with agent.connect using its name and disconnect:true."
        case .invalidConfiguration, .configurationTooLarge, .unreadableConfiguration:
            instruction = "Ask the user to repair the contact array and file access while preserving every saved contact and the original bytes."
        case .invalidContact:
            instruction = "Read contacts and correct the invalid ID, name, route or conversation label; preserve the saved identity."
        case .invalidEndpoint:
            instruction = "Use the endpoint shape required by this contact's transport; read contacts for its saved route."
        case .invalidCredentialReference:
            instruction = "Read contacts, then reconnect the affected contact with its own dedicated credential."
        }
        let damaged = [.invalidConfiguration, .configurationTooLarge, .unreadableConfiguration].contains(self)
        if damaged, let file {
            instruction = ToolFailureError.fileRepairInstruction(file,
                shape: """
                    The file must be a JSON array of at most 128 valid AgentPeerContact records, at most 1048576 bytes; preserve IDs and credential \
                    references.
                    """)
        }
        let code = switch self {
        case .invalidContact: "agent_contact_invalid"
        case .invalidEndpoint: "agent_endpoint_invalid"
        case .invalidCredentialReference: "agent_credential_reference_invalid"
        case .invalidConfiguration: "agent_configuration_invalid"
        case .tooManyContacts: "agent_contact_limit"
        case .configurationTooLarge: "agent_configuration_too_large"
        case .unreadableConfiguration: "agent_configuration_unreadable"
        }
        return ToolFailureError(errorDescription!, effects: file == nil ? .none : .unknown, owner: file?.path ?? "Agent contacts",
            nextCall: damaged ? nil : read, code: code, instruction: instruction, recovery: damaged ? .repair : .inspect)
    }
}
