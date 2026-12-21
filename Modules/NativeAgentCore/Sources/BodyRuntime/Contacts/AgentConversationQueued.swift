import Foundation
import MindCore
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `AgentConversationQueued.swift` | Queued send, delivery holds and saved turn restrictions. |

public struct AgentConversationQueued: Codable, Sendable, Equatable {
    public var lifeID: String?
    public var id: String
    public var scopeSessionID: String?
    public var text: String
    public var queuedAt: Date
    public var byPerson: Bool?
    public var arguments: [String: JSONValue]?
    private var continuation: JSONValue?
    var steeredBy: [String]? { strings("steeredBy") }
    var wasQueuedInThisProcess: Bool { continuation?.objectValue?["process"] == .string(ExperienceStore.processID) }
    public var held: String?
    public var notSentReason: String? { waitingForMac == true ? nil : held }
    public var waitingForMac: Bool?
    var replaces: String?
    package init(id: String,
                 scopeSessionID: String,
                 text: String,
                 queuedAt: Date,
                 turn: Turn,
                 byPerson: Bool? = nil,
                 arguments: [String: JSONValue]? = nil,
                 held: String? = nil) {
        self.id = id
        self.scopeSessionID = scopeSessionID
        self.text = text
        self.queuedAt = queuedAt
        self.byPerson = byPerson
        self.arguments = arguments
        let sources = turn.steeringStamp(sources: PeerDataTaint.attestedPeerID(turn: turn).map { ["peer:" + $0] } ?? [])
        self.continuation = .object([
            "steeredBy": .array(sources.map(JSONValue.string)),
            "fileAccessCeiling": .array(turn.fileAccessCeiling.modes.map(JSONValue.string)),
            "liveSteering": .bool(turn.peerSteering != nil),
            "process": .string(ExperienceStore.processID)
        ])
        self.held = held
    }

    private enum CodingKeys: String, CodingKey {
        case lifeID, id, scopeSessionID, text, queuedAt, byPerson, arguments, continuation, held, waitingForMac, replaces
    }

    public init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        lifeID = try fields.decodeIfPresent(String.self, forKey: .lifeID)
        id = try fields.decode(String.self, forKey: .id)
        scopeSessionID = try fields.decodeIfPresent(String.self, forKey: .scopeSessionID)
        text = try fields.decode(String.self, forKey: .text)
        queuedAt = try fields.decode(Date.self, forKey: .queuedAt)
        byPerson = try fields.decodeIfPresent(Bool.self, forKey: .byPerson)
        arguments = try fields.decodeIfPresent([String: JSONValue].self, forKey: .arguments)
        continuation = fields.contains(.continuation) ? try fields.decode(JSONValue.self, forKey: .continuation) : nil
        held = try fields.decodeIfPresent(String.self, forKey: .held)
        waitingForMac = try fields.decodeIfPresent(Bool.self, forKey: .waitingForMac)
        replaces = try fields.decodeIfPresent(String.self, forKey: .replaces)
    }

    func resumed(on turn: Turn) throws -> Turn {
        guard let continuation else { return turn }
        guard let steeredBy, let modes = strings("fileAccessCeiling"), modes.allSatisfy({ ICloudChatFileAccessPolicy.Mode($0) != nil }),
              case .bool(let liveSteering)? = continuation.objectValue?["liveSteering"],
              let process = continuation.objectValue?["process"]?.stringValue, UUID(uuidString: process) != nil else {
            throw AgentConversationStore.Failure(message: "The queued send's initiating restrictions are incomplete or unreadable.")
        }
        guard !liveSteering else {
            throw AgentConversationStore.Failure(message: "The app restarted before the queued send's current steering could be verified.")
        }
        var resumed = turn
        for mode in modes { resumed.fileAccessCeiling = .init(mode) }
        if !steeredBy.isEmpty {
            resumed.peerSteering = PeerDataTaint(dataRoot: turn.dataRoot, restoring: steeredBy)
        }
        return resumed
    }

    private func strings(_ key: String) -> [String]? {
        guard let values = continuation?.objectValue?[key]?.arrayValue else { return nil }
        let strings = values.compactMap(\.stringValue)
        guard strings.count == values.count, strings.allSatisfy({ !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else { return nil }
        return strings
    }
}
