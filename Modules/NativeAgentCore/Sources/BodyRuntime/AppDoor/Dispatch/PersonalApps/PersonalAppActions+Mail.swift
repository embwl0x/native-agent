import Foundation
import NativeAgentCore
import PersistenceCore
import ProviderRouting
import NativeAgentShared
import MacNerves
import SenseCore
// Blueprint: | `PersonalAppActions+Mail.swift` | Mail attachment schema and dispatch binding |

private struct MailSaveAttachmentArgs: PersonalIntegrationArgs {
    static let nameField = DoorFieldDescriptor.string("name", "Observed mail.N workspace name; use instead of exact locator fields.")
    static let scopeField = DoorFieldDescriptor("scope", ToolSchema.enumStringSchema(["inbox", "sent"], "Mailbox scope from the same row; default inbox."), required: false)
    static let indexField = DoorFieldDescriptor("index", ToolSchema.intSchema("1-based attachment index from the Mail read; index or filename is required.", minimum: 1), required: false)
    static let filenameField = DoorFieldDescriptor.string("filename", "Exact unique attachment filename; index disambiguates duplicate names.")
    static let destinationField = DoorFieldDescriptor.string("destination", "Destination folder; default ~/Downloads.")
    static let messageIDField = DoorFieldDescriptor("message_id", ToolSchema.intSchema("Exact positive message ID from the Mail read.", minimum: 1), required: false)
    static let expectedMessageIDField = DoorFieldDescriptor.string("expected_message_id", "Exact RFC message identifier paired with message_id.")
    static let expectedAccountField = DoorFieldDescriptor.string("expected_account", "expected_account from the same row, when present.")
    static let positionField = DoorFieldDescriptor("position", ToolSchema.intSchema("position from the same row, when present.", minimum: 1), required: false)
    static let expectedAccountIDField = DoorFieldDescriptor.string("expected_account_id", "expected_account_id from the same row.")
    static let doorFields = [
        nameField, scopeField, indexField, filenameField, destinationField, messageIDField,
        expectedMessageIDField, expectedAccountField, positionField, expectedAccountIDField
    ]
    let name: String?
    let scope: String?
    let index: DoorNumberLiteral?
    let filename: String?
    let destination: String?
    let messageID: DoorNumberLiteral?
    let expectedMessageID: String?
    let expectedAccount: String?
    let position: DoorNumberLiteral?
    let expectedAccountID: String?

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        name = try door.string(Self.nameField)
        scope = try door.string(Self.scopeField)
        index = try door.numberLiteral(Self.indexField)
        filename = try door.string(Self.filenameField)
        destination = try door.string(Self.destinationField)
        messageID = try door.numberLiteral(Self.messageIDField)
        expectedMessageID = try door.string(Self.expectedMessageIDField)
        expectedAccount = try door.string(Self.expectedAccountField)
        position = try door.numberLiteral(Self.positionField)
        expectedAccountID = try door.string(Self.expectedAccountIDField)
    }

    var wire: [String: JSONValue] {
        [
            Self.nameField.name: name.map(JSONValue.string),
            Self.scopeField.name: scope.map(JSONValue.string),
            Self.indexField.name: index?.wire,
            Self.filenameField.name: filename.map(JSONValue.string),
            Self.destinationField.name: destination.map(JSONValue.string),
            Self.messageIDField.name: messageID?.wire,
            Self.expectedMessageIDField.name: expectedMessageID.map(JSONValue.string),
            Self.expectedAccountField.name: expectedAccount.map(JSONValue.string),
            Self.positionField.name: position?.wire,
            Self.expectedAccountIDField.name: expectedAccountID.map(JSONValue.string),
        ].compactMapValues { $0 }
    }
}

extension PersonalAppActions {
    static func mailActions() -> [ActionDescriptor] {
        [
            ActionDescriptor(MailSaveAttachmentArgs.self, name: "mail_save_attachment",
                run: MailSaveAttachmentArgs.run,
                toolClass: .write, capabilities: [.filesystemWrite, .outsideAppDataWrite, .toolCall],
                macIntegration: .init(MacIntegrationID.mail, .read),
                description: """
                    Save one local Apple Mail attachment to ~/Downloads by default, or specify a destination folder. Identify it by index or unique \
                    filename using an observed mail.N name or paired message identity from a Mail read. The destination must be within the same writable \
                    roots as files.write in the current mode. Never overwrites: adds a numbered suffix. Returns path and size in bytes. Requires Mail Read \
                    access; no Mail UI or AppleScript is used.
                    """
            ),
        ]
    }
}
