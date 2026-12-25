import PersistenceCore
// Blueprint: | `PersonalIntegrationArgs.swift` | Common connector argument contract |

protocol PersonalIntegrationArgs: DoorArgs {
    var wire: [String: JSONValue] { get }
}

extension PersonalIntegrationArgs {
    static func run(_ context: ActionContext, _ args: Self) async throws -> JSONValue {
        try await context.client.dispatchMacIntegrationTool(context: context, args: args)
    }
}

protocol ForwardedIntegrationArgs: PersonalIntegrationArgs {
    init(wire: [String: JSONValue])
}

extension ForwardedIntegrationArgs {
    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        var fields: [String: JSONValue] = [:]
        for field in Self.doorFields {
            if ThingArgument.kind(field.schema) != nil {
                fields[field.name] = try door.thing(field)?.wire
            } else if let items = field.schema.objectValue?["items"], ThingArgument.kind(items) != nil {
                fields[field.name] = try door.things(field).map { .array($0.map(\.wire)) }
            } else {
                fields[field.name] = try door.value(field)
            }
        }
        self.init(wire: fields)
    }
}
