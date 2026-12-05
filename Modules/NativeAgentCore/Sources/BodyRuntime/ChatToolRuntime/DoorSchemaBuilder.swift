import PersistenceCore
// Blueprint: | `DoorSchemaBuilder.swift` | Generate a checked schema from declared fields |

struct DoorSchemaBuilder<Args: DoorArgs>: Sendable {
    let contract: DoorArgsContract
    private let names: Set<String>

    init(fields: [DoorFieldDescriptor] = Args.doorFields) {
        names = Set(fields.map(\.name))
        contract = DoorArgsContract(fields: fields, constraints: Args.rootSchemaConstraints, required: Args.rootRequired,
                                    names: Args.argumentNames, references: Args.argumentReferences)
    }

    func decode(_ input: [String: JSONValue]) throws -> Args {
        let fields = input.filter { names.contains($0.key) || !($0.key.hasPrefix("__") || Args.isTransportMetadata($0.key)) }
        var decoder = DoorObjectDecoder(fields, schema: contract.schema)
        do throws(DoorDecodeError) {
            let value = try Args(door: &decoder)
            try decoder.rejectUnknownKeys()
            return value
        } catch { throw error.failure }
    }
}
