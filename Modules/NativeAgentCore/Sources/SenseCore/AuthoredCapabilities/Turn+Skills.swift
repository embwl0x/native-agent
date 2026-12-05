import Foundation
import NativeAgentCore
// Blueprint: | `Turn+Skills.swift` | Turn-held part identity, requester, host call, file reach and ability rounds |

private enum PartIDPart: TurnPart { static let unset: String? = nil }
private enum AbilityIDPart: TurnPart { static let unset: String? = nil }
private enum RequesterPart: TurnPart { static let unset: String? = nil }
private enum HostCallIDPart: TurnPart { static let unset: UUID? = nil }
private enum FileReachPart: TurnPart { static let unset: (root: URL, write: Bool)? = nil }
private enum AbilityRoundsPart: TurnPart { static let unset: AbilityRounds? = nil }

extension Turn {
    public var abilityRounds: AbilityRounds? {
        get { self[AbilityRoundsPart.self] }
        set { self[AbilityRoundsPart.self] = newValue }
    }
    public var partID: String? {
        get { self[PartIDPart.self] }
        set { self[PartIDPart.self] = newValue }
    }
    /// The ability whose own code may answer as that ability.
    public var abilityID: String? {
        get { self[AbilityIDPart.self] }
        set { self[AbilityIDPart.self] = newValue }
    }
    public var requester: String? {
        get { self[RequesterPart.self] }
        set { self[RequesterPart.self] = newValue }
    }
    public var hostCallID: UUID? {
        get { self[HostCallIDPart.self] }
        set { self[HostCallIDPart.self] = newValue }
    }
    public var fileReach: (root: URL, write: Bool)? {
        get { self[FileReachPart.self] }
        set { self[FileReachPart.self] = newValue }
    }
}
