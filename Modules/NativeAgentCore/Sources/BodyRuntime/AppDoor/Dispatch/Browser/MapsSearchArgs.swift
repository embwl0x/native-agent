import NativeAgentCore
import PersistenceCore
import MindCore
import DeskCore
import NativeAgentShared
import MacNerves
import SenseCore
// Blueprint: | `MapsSearchArgs.swift` | Declared arguments for `MapsSearchArgs` |

struct MapsSearchArgs: DoorArgs {
    static let queryField = DoorFieldDescriptor.string("query", """
        Kind of business, place name or search terms. If near is absent, include a place after near/in/around, for example 'coffee \
        near Tampa airport'; the result reports the split.
        """, required: true)
    static let nearField = DoorFieldDescriptor.string("near", """
        Optional center address or place name; include city/region to disambiguate. When absent, split query at its first \
        near/in/around.
        """)
    static let radiusMilesField = DoorFieldDescriptor("radius_miles", ActionDescriptor.numSchema("Positive search radius in miles; defaults to 25, capped at 100.", minimum: 0), required: false)
    static let limitField = DoorFieldDescriptor("limit", ToolSchema.intSchema("Maximum places returned; defaults to 8, capped at 20.", minimum: 1), required: false)
    static let doorFields = [queryField, nearField, radiusMilesField, limitField]
    let query: String
    let near: String?
    let radiusMiles: Double?
    let limit: Int

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        query = try door.requiredString(Self.queryField)
        near = try door.string(Self.nearField)
        radiusMiles = try door.number(Self.radiusMilesField)
        let requestedLimit = try door.number(Self.limitField) ?? 8
        limit = Int(min(requestedLimit, 20))
    }
}
