import Foundation
import NativeAgentShared
import PersistenceCore
// Blueprint: | `SearchChatHistoryArgs+Attribution.swift` | Match recorded speakers, delivery details and absent attribution |

extension SearchChatHistoryArgs {
    static let speakerField = DoorFieldDescriptor.string("speaker", """
        Match a recorded speaker with owner, peer:<id>, myself, helper:<id> or unknown. Use owner for the user's own words. \
        A contact quoting the user remains the speaker. Unknown requires a recorded attribution.
        """)
    static let relayField = DoorFieldDescriptor.object("relay", RelayFilter.self, description: """
        Match every supplied delivery detail exactly. Give at least one. Works with or without speaker.
        """)
    static let attributionField = DoorFieldDescriptor.choice("attribution", ["missing"], """
        Find messages with no recorded attribution. Omit speaker and relay for this search.
        """)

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
        let speaker: MessageAttribution.Speaker?
        let relay: RelayFilter?
        let missing: Bool
        let wire: [String: JSONValue]

        init?(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
            let requested = try door.string(SearchChatHistoryArgs.speakerField)
            let delivery = try door.object(SearchChatHistoryArgs.relayField, as: RelayFilter.self)
            let attribution = try door.string(SearchChatHistoryArgs.attributionField)
            guard requested != nil || delivery != nil || attribution != nil else { return nil }
            if attribution != nil, requested != nil || delivery != nil {
                throw DoorDecodeError(path: door.path + ".attribution", accepted: "omitted when filtering by speaker or relay")
            }
            switch requested {
            case nil: speaker = nil
            case "owner": speaker = .owner
            case "myself": speaker = .myself
            case "unknown": speaker = .unknown
            case let value?:
                let parts = value.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
                guard parts.count == 2, ["peer", "helper"].contains(String(parts[0])),
                      !parts[1].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    throw DoorDecodeError(path: door.path + ".speaker", accepted: "owner, peer:<id>, myself, helper:<id> or unknown")
                }
                let id = String(parts[1])
                speaker = parts[0] == "peer" ? .peer(id: id) : .helper(id: id)
            }
            relay = delivery
            missing = attribution != nil
            var fields: [String: JSONValue] = [:]
            fields[SearchChatHistoryArgs.speakerField.name] = requested.map(JSONValue.string)
            fields[SearchChatHistoryArgs.relayField.name] = delivery?.wire
            fields[SearchChatHistoryArgs.attributionField.name] = attribution.map(JSONValue.string)
            wire = fields
        }

        func matches(_ recorded: MessageAttribution?) -> Bool {
            guard let recorded else { return missing }
            return !missing && (speaker == nil || speaker == recorded.speaker) && relay?.matches(recorded.relay) != false
        }
    }
}
