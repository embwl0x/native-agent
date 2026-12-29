import Foundation
import DeskCore
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `SearchChatHistoryArgs+Attribution.swift` | Match recorded speakers, delivery details and absent attribution |

extension SearchChatHistoryArgs {
    static let speakerField = DoorFieldDescriptor.string("speaker",
        "Recorded speaker only. Use owner for the user, myself for the agent, a contact name, peer:<id>, helper:<id> or unknown. A quote keeps the reporter as speaker.")
    static let relayField = DoorFieldDescriptor.object("relay", RelayFilter.self, description: "Match every given delivery detail exactly. Give at least one.")
    static let attributionField = DoorFieldDescriptor.choice("attribution", ["missing"], "No attribution recorded. Omit speaker and relay.")

    struct RelayFilter: DoorObjectSchema {
        static let surfaceField = DoorFieldDescriptor.string("surface", "Where the message arrived.")
        static let viaField = DoorFieldDescriptor.string("via", "How the message was delivered.")
        static let contactField = DoorFieldDescriptor.string("contactID", "ID of the delivering contact.")
        static let conversationField = DoorFieldDescriptor.string("conversationID", "Conversation ID on the relay.")
        static let doorFields = NonEmptyFields(surfaceField, viaField, contactField, conversationField)
        static let constraints: [String: JSONValue] = ["additionalProperties": .bool(false), "minProperties": .int(1)]

        let surface: String?
        let via: String?
        let contactID: String?
        let conversationID: String?

        init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
            surface = try door.string(Self.surfaceField)
            via = try door.string(Self.viaField)
            contactID = try door.string(Self.contactField)
            conversationID = try door.string(Self.conversationField)
        }

        func matches(_ relay: MessageAttribution.Relay) -> Bool {
            (surface == nil || surface == relay.surface) && (via == nil || via == relay.via)
                && (contactID == nil || contactID == relay.contactID)
                && (conversationID == nil || conversationID == relay.conversationID)
        }

        var wire: JSONValue {
            var fields: [String: JSONValue] = [:]
            fields[Self.surfaceField.name] = surface.map(JSONValue.string)
            fields[Self.viaField.name] = via.map(JSONValue.string)
            fields[Self.contactField.name] = contactID.map(JSONValue.string)
            fields[Self.conversationField.name] = conversationID.map(JSONValue.string)
            return .object(fields)
        }
    }

    struct AttributionFilter: Sendable {
        enum Author: Sendable, Equatable {
            case one(MessageAttribution.Speaker)
            case contact(String)
        }

        let speaker: Author?
        let relay: RelayFilter?
        let missing: Bool
        let wire: [String: JSONValue]

        init?(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
            let requested = try door.string(SearchChatHistoryArgs.speakerField)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let delivery = try door.object(SearchChatHistoryArgs.relayField, as: RelayFilter.self)
            let attribution = try door.string(SearchChatHistoryArgs.attributionField)
            guard requested != nil || delivery != nil || attribution != nil else { return nil }
            if attribution != nil, requested != nil || delivery != nil {
                throw DoorDecodeError(path: door.path + ".attribution", accepted: "omitted when filtering by speaker or relay")
            }
            switch requested {
            case nil: speaker = nil
            case "owner": speaker = .one(.owner)
            case "myself": speaker = .one(.myself)
            case "unknown": speaker = .one(.unknown)
            case let value?:
                let parts = value.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
                guard parts.allSatisfy({ !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else {
                    throw DoorDecodeError(path: door.path + ".speaker", accepted: Self.accepted)
                }
                speaker = switch parts[0].lowercased() {
                case "peer" where parts.count == 2: .one(.peer(id: parts[1]))
                case "helper", "bot":
                    if parts.count == 2 { .one(.helper(id: UUID(uuidString: parts[1])?.uuidString ?? parts[1])) }
                    else { .contact(value) }
                default: .contact(value)
                }
            }
            relay = delivery
            missing = attribution != nil
            var fields: [String: JSONValue] = [:]
            fields[SearchChatHistoryArgs.speakerField.name] = requested.map(JSONValue.string)
            fields[SearchChatHistoryArgs.relayField.name] = delivery?.wire
            fields[SearchChatHistoryArgs.attributionField.name] = attribution.map(JSONValue.string)
            wire = fields
        }

        private static let accepted = "owner, a contact's name or peer:<id>, myself, helper:<id> or unknown"

        private init(speaker: Author, of filter: Self) {
            (self.speaker, relay, missing, wire) = (speaker, filter.relay, filter.missing, filter.wire)
        }

        func naming(_ store: AgentPeerStore) throws -> Self {
            guard case .contact(let name) = speaker else { return self }
            if let contact = try store.readingContact(name, field: "speaker") {
                if contact.hasPrefix("bot:") { return Self(speaker: .one(.helper(id: String(contact.dropFirst(4)))), of: self) }
                return Self(speaker: .one(.peer(id: String(contact.dropFirst(5)))), of: self)
            }
            if OwnerAttentionPolicy.canonicalWaitingOn(name, dataRoot: store.dataRoot) == "owner" {
                return Self(speaker: .one(.owner), of: self)
            }
            switch name.lowercased() {
            case "user", "owner": return Self(speaker: .one(.owner), of: self)
            case "assistant", "agent", "myself": return Self(speaker: .one(.myself), of: self)
            case "unknown": return Self(speaker: .one(.unknown), of: self)
            default:
                throw ToolFailureError("Who is \(name)? Give \(Self.accepted).",
                    argumentPath: "speaker", effects: .none)
            }
        }

        func matches(_ recorded: MessageAttribution?) -> Bool {
            guard let recorded else { return missing }
            let isAuthor = switch speaker {
            case nil: true
            case .one(let one): one == recorded.speaker
            case .contact: false
            }
            return !missing && isAuthor && relay?.matches(recorded.relay) != false
        }
    }
}
