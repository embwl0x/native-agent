import DeskCore
// Blueprint: | `StudioWorkFields.swift` | Declared arguments for `StudioWorkFields` |

struct StudioWorkFields: DoorObjectSchema {
    static let titleField = DoorFieldDescriptor.string("title", "The work's title.", required: true)
    static let creatorField = DoorFieldDescriptor.string("creator", "Who made it.")
    static let mediumField = DoorFieldDescriptor.string("medium", "Painting, film, building, typeface, garment, game, photograph, interior …")
    static let dateField = DoorFieldDescriptor.string("date", "When it was made.")
    static let versionField = DoorFieldDescriptor.string("version", "Which version/cut/build, when that matters.")
    static let editionField = DoorFieldDescriptor.string("edition", "Which edition/printing/pressing, when that matters.")
    static let doorFields = NonEmptyFields(titleField, creatorField, mediumField, dateField, versionField, editionField)

    let title: String
    let creator: String?
    let medium: String?
    let date: String?
    let version: String?
    let edition: String?

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        title = try door.string(Self.titleField)!
        creator = try door.string(Self.creatorField)
        medium = try door.string(Self.mediumField)
        date = try door.string(Self.dateField)
        version = try door.string(Self.versionField)
        edition = try door.string(Self.editionField)
    }
}
