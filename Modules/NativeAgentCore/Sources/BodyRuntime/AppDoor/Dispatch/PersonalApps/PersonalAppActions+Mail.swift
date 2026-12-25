import Foundation
import NativeAgentCore
import PersistenceCore
import ProviderRouting
import NativeAgentShared
import MacNerves
import SenseCore
// Blueprint: | `PersonalAppActions+Mail.swift` | Mail attachment schema and dispatch binding |

private struct MailSaveAttachmentArgs: PersonalIntegrationArgs {
    static let nameField = DoorFieldDescriptor.string("name", "Observed mail.N workspace name, instead of message_id.")
    static let scopeField = DoorFieldDescriptor("scope", ToolSchema.enumStringSchema(["inbox", "sent"], "The mailbox it is in; default inbox."), required: false)
    static let indexField = DoorFieldDescriptor("index", ToolSchema.intSchema("1-based attachment index from the Mail read; index or filename is required.", minimum: 1), required: false)
    static let filenameField = DoorFieldDescriptor.string("filename", "Exact unique attachment filename; index disambiguates duplicate names.")
    static let destinationField = DoorFieldDescriptor.string("destination", "Destination folder; default ~/Downloads.")
    static let messageIDField = DoorFieldDescriptor.thing("message_id", MailMessage.self, "The mail, or its message_id.")
    static let doorFields = [
        messageIDField, nameField, scopeField, indexField, filenameField, destinationField
    ]
    let name: String?
    let scope: String?
    let index: DoorNumberLiteral?
    let filename: String?
    let destination: String?
    let mail: JSONValue?

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        name = try door.string(Self.nameField)
        scope = try door.string(Self.scopeField)
        index = try door.numberLiteral(Self.indexField)
        filename = try door.string(Self.filenameField)
        destination = try door.string(Self.destinationField)
        mail = try door.value(Self.messageIDField).map { ThingArgument.reduced($0, schema: Self.messageIDField.schema) }
    }

    var wire: [String: JSONValue] {
        MailMessage.flat([
            Self.nameField.name: name.map(JSONValue.string),
            Self.scopeField.name: scope.map(JSONValue.string),
            Self.indexField.name: index?.wire,
            Self.filenameField.name: filename.map(JSONValue.string),
            Self.destinationField.name: destination.map(JSONValue.string),
            Self.messageIDField.name: mail,
        ].compactMapValues { $0 })
    }
}

extension PersonalAppActions {
    static func mailActions() -> [ActionDescriptor] {
        [
            ActionDescriptor(MailSaveAttachmentArgs.self, name: "mail_save_attachment", answers: FileEntry.self,
                run: MailSaveAttachmentArgs.run,
                toolClass: .write, capabilities: [.filesystemWrite, .outsideAppDataWrite, .toolCall],
                macIntegration: .init(MacIntegrationID.mail, .read),
                description: """
                    Save a Mail attachment; one local Apple Mail one, to ~/Downloads by default, or specify a destination folder. Identify it by index or unique \
                    filename. The destination must be within the same writable \
                    roots as files.write in the current mode. Never overwrites: adds a numbered suffix. Returns path and size in bytes. Requires Mail Read \
                    access; no Mail UI or AppleScript is used.
                    """
            ),
        ]
    }
}
