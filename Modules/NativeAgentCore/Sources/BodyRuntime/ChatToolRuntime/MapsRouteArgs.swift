import PersistenceCore
import MindCore
import ProviderRouting
// Blueprint: | `MapsRouteArgs.swift` | Declared arguments for `MapsRouteArgs` |

struct MapsRouteArgs: DoorArgs {
    static let originField = DoorFieldDescriptor.string("origin", "Origin address or place name; include city/region to disambiguate.", required: true)
    static let destinationField = DoorFieldDescriptor.string("destination", "Destination address or place name; include city/region to disambiguate.", required: true)
    static let transportField = DoorFieldDescriptor("transport", ToolSchema.enumStringSchema(["automobile", "walking"], "Transport; defaults to automobile."), required: false)
    static let fractionField = DoorFieldDescriptor("fraction", ActionDescriptor.numSchema("Optional point along route distance, from 0 through 1; 0.5 is halfway.", minimum: 0, maximum: 1), required: false)
    static let doorFields = [originField, destinationField, transportField, fractionField]
    let origin: String
    let destination: String
    let transport: String?
    let fraction: DoorNumberLiteral?

    var wire: [String: JSONValue] {
        var fields: [String: JSONValue] = ["origin": .string(origin), "destination": .string(destination)]
        fields["transport"] = transport.map(JSONValue.string)
        fields["fraction"] = fraction?.wire
        return fields
    }

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        origin = try door.requiredString(Self.originField)
        destination = try door.requiredString(Self.destinationField)
        transport = try door.string(Self.transportField)
        fraction = try door.numberLiteral(Self.fractionField)
    }
}
