import Foundation
import NativeAgentCore
import PersistenceCore
import MacNerves
import SenseCore
// Blueprint: | `PersonalAppActions+Contacts.swift` | Contacts schemas and dispatch bindings |

private protocol PersonalContactsArgs: PersonalIntegrationArgs {
    static var parameters: JSONValue { get }
}

extension PersonalContactsArgs {
    fileprivate static func field(_ name: String, required: Bool = false) -> DoorFieldDescriptor {
        let properties = parameters.objectValue!["properties"]!.objectValue!
        return DoorFieldDescriptor(name, properties[name]!, required: required)
    }

    fileprivate static var rootSchemaConstraints: [String: JSONValue] {
        parameters.objectValue!.filter { !["type", "properties", "required"].contains($0.key) }
    }
}

private struct ContactLabeledEntry: DoorObjectSchema {
    private static let properties = MacContactsExecutor.saveParameters.objectValue!["properties"]!.objectValue!["phones"]!
        .objectValue!["items"]!.objectValue!["properties"]!.objectValue!
    static let labelField = DoorFieldDescriptor("label", properties["label"]!, required: true)
    static let valueField = DoorFieldDescriptor("value", properties["value"]!, required: true)
    static let doorFields = NonEmptyFields(labelField, valueField)
    let label: String
    let value: String

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        label = try door.requiredString(Self.labelField)
        value = try door.requiredString(Self.valueField)
    }

    var wire: JSONValue {
        .object([Self.labelField.name: .string(label), Self.valueField.name: .string(value)])
    }
}

private struct ContactsSearchArgs: PersonalContactsArgs {
    static let parameters = MacContactsExecutor.searchParameters
    static let rootRequired: [String]? = nil
    static let identifierField = DoorFieldDescriptor.thing("identifier", ContactCard.self, "Exactly this contact; never a name.")
    static let nameField = field("name")
    static let phoneField = field("phone")
    static let emailField = field("email")
    static let queryField = field("query")
    static let limitField = field("limit")
    static let doorFields = [identifierField, nameField, phoneField, emailField, queryField, limitField]
    let identifier: ThingGiven?
    let name: String?
    let phone: String?
    let email: String?
    let query: String?
    let limit: DoorNumberLiteral?

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        identifier = try door.thing(Self.identifierField)
        name = try door.string(Self.nameField)
        phone = try door.string(Self.phoneField)
        email = try door.string(Self.emailField)
        query = try door.string(Self.queryField)
        limit = try door.numberLiteral(Self.limitField)
        guard identifier != nil || name != nil || phone != nil || email != nil || query != nil else {
            throw DoorDecodeError(path: door.path, accepted: "an object containing one of identifier, name, phone, email, query")
        }
    }

    var wire: [String: JSONValue] {
        [
            Self.identifierField.name: identifier?.wire,
            Self.nameField.name: name.map(JSONValue.string),
            Self.phoneField.name: phone.map(JSONValue.string),
            Self.emailField.name: email.map(JSONValue.string),
            Self.queryField.name: query.map(JSONValue.string),
            Self.limitField.name: limit?.wire,
        ].compactMapValues { $0 }
    }
}

private struct ContactsCreateOrUpdateArgs: PersonalContactsArgs {
    static let parameters = MacContactsExecutor.saveParameters
    static let rootRequired: [String]? = nil
    static let identifierField = DoorFieldDescriptor.thing("identifier", ContactCard.self, "The contact to update; never a name.")
    static let givenNameField = field("given_name")
    static let familyNameField = field("family_name")
    static let organizationField = field("organization")
    static let phonesField = field("phones")
    static let emailsField = field("emails")
    static let doorFields = [identifierField, givenNameField, familyNameField, organizationField, phonesField, emailsField]
    let identifier: ThingGiven?
    let givenName: String?
    let familyName: String?
    let organization: String?
    let phones: [ContactLabeledEntry]?
    let emails: [ContactLabeledEntry]?

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        identifier = try door.thing(Self.identifierField)
        givenName = try door.string(Self.givenNameField)
        familyName = try door.string(Self.familyNameField)
        organization = try door.string(Self.organizationField)
        phones = try door.objects(Self.phonesField, as: ContactLabeledEntry.self)
        emails = try door.objects(Self.emailsField, as: ContactLabeledEntry.self)
        guard identifier != nil || givenName != nil || familyName != nil else {
            throw DoorDecodeError(path: door.path, accepted: "an object containing one of identifier, given_name, family_name")
        }
    }

    var wire: [String: JSONValue] {
        [
            Self.identifierField.name: identifier?.wire,
            Self.givenNameField.name: givenName.map(JSONValue.string),
            Self.familyNameField.name: familyName.map(JSONValue.string),
            Self.organizationField.name: organization.map(JSONValue.string),
            Self.phonesField.name: phones.map { .array($0.map(\.wire)) },
            Self.emailsField.name: emails.map { .array($0.map(\.wire)) },
        ].compactMapValues { $0 }
    }
}

private struct ContactsDeleteArgs: PersonalContactsArgs {
    static let parameters = MacContactsExecutor.deleteParameters
    static let identifierField = DoorFieldDescriptor.thing("identifier", ContactCard.self, "The contact to delete; never a name.", required: true)
    static let doorFields = [identifierField]
    let identifier: ThingGiven

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        identifier = try door.requiredThing(Self.identifierField)
    }

    var wire: [String: JSONValue] {
        [
            Self.identifierField.name: identifier.wire,
        ]
    }
}

extension PersonalAppActions {
    static func contactReadsAndWrites() -> [ActionDescriptor] {
        [
            ActionDescriptor(ContactsSearchArgs.self, name: "contacts_search", answers: ContactsAnswer.self,
                run: ContactsSearchArgs.run, toolClass: .read, reach: .person,
                macIntegration: .init(MacIntegrationID.contacts, .read),
                description: """
                    Mac Contacts and social handles by ID, name, phone or email. Other directories via mac.look. In query, @ selects email, \
                    phone-like text selects phone, else name. Contacts Read.
                    """
            ),
            ActionDescriptor(ContactsCreateOrUpdateArgs.self, name: "contacts_create_or_update", answers: ContactCard.self,
                run: ContactsCreateOrUpdateArgs.run,
                toolClass: .write, reach: .person, capabilities: [.filesystemWrite, .outsideAppDataWrite, .toolCall],
                macIntegration: .init(MacIntegrationID.contacts, .write),
                description: """
                    Save a contact; create a Mac contact, or update one: by identifier, or the single existing contact with the same full name. Phones and emails \
                    are added, never replaced. Requires Contacts -> Write permission.
                    """
            ),
        ]
    }

    static func contactDeletes() -> [ActionDescriptor] {
        [
            ActionDescriptor(ContactsDeleteArgs.self, name: "contacts_delete", answers: ReceiptAnswer.self,
                run: ContactsDeleteArgs.run,
                toolClass: .destructive, reach: .person, capabilities: [.destructive, .filesystemDelete, .outsideAppDataWrite, .toolCall],
                macIntegration: .init(MacIntegrationID.contacts, .write),
                description: """
                    Delete a contact; the one contacts.search answered. Requires Contacts -> Write permission.
                    """
            ),
        ]
    }
}
