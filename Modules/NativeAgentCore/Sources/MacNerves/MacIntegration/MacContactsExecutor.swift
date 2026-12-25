import SenseCore
import Foundation
import Contacts
import NativeAgentCore
import PersistenceCore
// Blueprint: | `MacContactsExecutor.swift` | `CNContactStore`: checked Contacts reads and labeled mutations |

public enum MacContactsExecutor {

    private static func textSchema(_ description: String) -> JSONValue {
        .object(["type": .string("string"), "pattern": .string(#"\S"#), "description": .string(description)])
    }

    private enum SearchKind: String { case identifier, name, phone, email }
    private static let searchKinds: [SearchKind] = [.identifier, .name, .phone, .email]

    private static var contactKeys: [CNKeyDescriptor] {
        [CNContactGivenNameKey, CNContactFamilyNameKey, CNContactOrganizationNameKey,
         CNContactPhoneNumbersKey, CNContactEmailAddressesKey, CNContactIdentifierKey] as [CNKeyDescriptor]
    }

    public static let searchParameters: JSONValue = .object([
        "type": .string("object"), "additionalProperties": .bool(false),
        "properties": .object([
            "identifier": textSchema("Exact identifier from contacts.search; never interpreted as a name."),
            "name": textSchema("Name fragment; selects only a name lookup."),
            "phone": textSchema("Phone number; selects only a phone lookup."),
            "email": textSchema("Email address; selects only an email lookup."),
            "query": textSchema("""
                Search text: @ selects email, phone-shaped text selects phone, otherwise name. When several fields are supplied, selection order is \
                identifier, name, phone, email, query; only one lookup runs.
                """),
            "limit": .object(["type": .string("integer"), "minimum": .int(1),
                "description": .string("Maximum contacts, at most 100; omit for 20.")]),
        ]),
        "anyOf": .array((searchKinds.map(\.rawValue) + ["query"]).map { .object(["required": .array([.string($0)])]) }),
    ])

    private static func labeledArraySchema(_ description: String) -> JSONValue {
        .object(["type": .string("array"), "description": .string(description),
            "items": .object(["type": .string("object"), "additionalProperties": .bool(false),
                "required": .array([.string("label"), .string("value")]),
                "properties": .object([
                    "label": textSchema("Label such as home, work, mobile or other."),
                    "value": textSchema("Nonblank phone number or email address."),
                ])])])
    }

    public static let saveParameters: JSONValue = .object([
        "type": .string("object"), "additionalProperties": .bool(false),
        "properties": .object([
            "identifier": textSchema("Exact identifier from contacts.search to update; never a name."),
            "given_name": textSchema("First name; omit to preserve it on update."),
            "family_name": textSchema("Last name; omit to preserve it on update."),
            "organization": textSchema("Organization; omit to preserve it on update."),
            "phones": labeledArraySchema("Phone entries [{label,value}], added without replacing existing numbers; [] adds none."),
            "emails": labeledArraySchema("Email entries [{label,value}], added without replacing existing addresses; [] adds none."),
        ]),
        "anyOf": .array(["identifier", "given_name", "family_name"].map {
            .object(["required": .array([.string($0)])])
        }),
    ])

    public static let deleteParameters: JSONValue = .object([
        "type": .string("object"), "additionalProperties": .bool(false),
        "properties": .object(["identifier": textSchema("Exact identifier from contacts.search to delete; never a name.")]),
        "required": .array([.string("identifier")]),
    ])

    public static func parameters(for tool: String) -> JSONValue? {
        switch tool {
        case "contacts_search": searchParameters
        case "contacts_create_or_update": saveParameters
        case "contacts_delete": deleteParameters
        default: nil
        }
    }

    public static func validateArguments(tool: String, input: [String: JSONValue]) throws {
        guard let schema = parameters(for: tool) else { return }
        let arguments = input.filter { !$0.key.hasPrefix("__") }
        if let problem = JSONValue.object(arguments).schemaProblem(schema: schema, path: "$") {
            throw ToolFailureError("\(problem.words). No Contacts lookup or save ran.",
                argumentPath: problem.path, effects: .none, code: "invalid_input")
        }
    }


    public static func currentAuthorizationStatus() -> String {
        let authorization = SystemPermissionPreflight.contactsAuthorization()
        if authorization.limited { return "limited" }
        return authorization.grant == .notDetermined ? "not_determined" : authorization.grant.rawValue
    }


    @concurrent public static func search(input: [String: JSONValue], context: MacOperationContext, reach: Reach = .mind) async throws -> JSONValue {
        try validateArguments(tool: "contacts_search", input: input)
        let selected = try selectedSearch(input)
        let limit = reach.rows(input["limit"]?.exactIntegerValue, usual: 20, most: 100)
        let store = CNContactStore()
        guard SystemPermissionPreflight.status(.contacts) == .granted else {
            return permissionDeniedEnvelope(context: context)
        }

        let readDetails = [CNContactPostalAddressesKey, CNContactBirthdayKey, CNContactRelationsKey, CNContactUrlAddressesKey,
                           CNContactNicknameKey, CNContactSocialProfilesKey] as [CNKeyDescriptor]
        let keys = contactKeys + readDetails
        do {
            let matches: [CNContact]
            switch selected.kind {
            case .identifier:
                matches = [try store.unifiedContact(withIdentifier: selected.text, keysToFetch: keys)]
            case .phone:
                matches = try store.unifiedContacts(matching: CNContact.predicateForContacts(matching: CNPhoneNumber(stringValue: selected.text)),
                    keysToFetch: keys)
            case .email:
                matches = try store.unifiedContacts(matching: CNContact.predicateForContacts(matchingEmailAddress: selected.text), keysToFetch: keys)
            case .name:
                matches = try store.unifiedContacts(matching: CNContact.predicateForContacts(matchingName: selected.text), keysToFetch: keys)
            }
            let bounded = Array(matches.prefix(limit))
            let message = matches.isEmpty ? "I found no match in the Mac contacts I can read."
                : matches.count > bounded.count ? "Showing \(bounded.count) of \(matches.count); narrow the query." : nil
            return try ContactsAnswer(contacts: bounded.map { ContactCard($0) }, count: bounded.count, total: matches.count,
                lookup: selected.kind.rawValue, message: message).answer()
        } catch {
            return failedEnvelope(error: error, context: context)
        }
    }

    @concurrent public static func createOrUpdate(input: [String: JSONValue], context: MacOperationContext) async throws -> JSONValue {
        try validateArguments(tool: "contacts_create_or_update", input: input)
        let phones = try parseLabeledValues(input["phones"], field: "phones")
        let emails = try parseLabeledValues(input["emails"], field: "emails")
        let store = CNContactStore()
        guard SystemPermissionPreflight.status(.contacts) == .granted else {
            return permissionDeniedEnvelope(context: context)
        }

        let givenName = input["given_name"]?.stringValue?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let familyName = input["family_name"]?.stringValue?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        let identifier = input["identifier"]?.stringValue?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !givenName.isEmpty || !familyName.isEmpty || !identifier.isEmpty else {
            return failedEnvelope(reason: "Give given_name or family_name for a new contact, or identifier (from contacts_search) to update one.")
        }

        let organization = input["organization"]?.stringValue?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        let writeKeys = contactKeys
        let mutable: CNMutableContact
        let action: String

        do {
        let sameName = identifier.isEmpty
            ? try exactNameMatches(store: store, name: [givenName, familyName].filter { !$0.isEmpty }.joined(separator: " "), keys: writeKeys)
            : []
        var target: CNContact? = sameName.count == 1 ? sameName[0] : nil
        if !identifier.isEmpty {
            target = try store.unifiedContact(withIdentifier: identifier, keysToFetch: writeKeys)
        }
        if let existing = target {
            guard let copy = existing.mutableCopy() as? CNMutableContact else {
                return failedEnvelope(reason: "Failed to copy existing contact for update")
            }
            mutable = copy
            action = "updated"
        } else {
            mutable = CNMutableContact()
            action = "created"
        }

        if !givenName.isEmpty { mutable.givenName = givenName }
        if !familyName.isEmpty { mutable.familyName = familyName }
        if !organization.isEmpty { mutable.organizationName = organization }
        func digits(_ text: String) -> String { text.filter(\.isNumber) }
        var havePhones = Set(mutable.phoneNumbers.map { digits($0.value.stringValue) })
        mutable.phoneNumbers += phones.filter { havePhones.insert(digits($0.value)).inserted }.map { entry in
            CNLabeledValue(
                label: contactLabel(forPhone: entry.label),
                value: CNPhoneNumber(stringValue: entry.value)
            )
        }
        var haveEmails = Set(mutable.emailAddresses.map { ($0.value as String).lowercased() })
        mutable.emailAddresses += emails.filter { haveEmails.insert($0.value.lowercased()).inserted }.map { entry in
            CNLabeledValue(
                label: contactLabel(forEmail: entry.label),
                value: entry.value as NSString
            )
        }

        let saveRequest = CNSaveRequest()
        if action == "updated" {
            saveRequest.update(mutable)
        } else {
            saveRequest.add(mutable, toContainerWithIdentifier: nil)
        }
        try store.execute(saveRequest)

        let message: String? = if identifier.isEmpty, action == "updated" { "Updated the one existing contact with this name." }
            else if sameName.count > 1 { "\(sameName.count) contacts already had this name, so a new one was made; pass identifier to update one." }
            else { nil }
        return try ContactCard(mutable).answer(message.map { ["message": .string($0)] } ?? [:])
        } catch {
            return failedEnvelope(error: error, context: context)
        }
    }

    private static func failedEnvelope(error: Error, context: MacOperationContext) -> JSONValue {
        let failure = error as NSError
        if failure.domain == CNErrorDomain, failure.code == CNError.Code.authorizationDenied.rawValue {
            return permissionDeniedEnvelope(context: context)
        }
        return failedEnvelope(reason: error.localizedDescription)
    }

    private static func failedEnvelope(reason: String) -> JSONValue {
        .object([
            "status": .string("failed"),
            "integration": .string("contacts"),
            "reason": .string(reason),
        ])
    }

    @concurrent public static func delete(input: [String: JSONValue], context: MacOperationContext) async throws -> JSONValue {
        try validateArguments(tool: "contacts_delete", input: input)
        let store = CNContactStore()
        guard SystemPermissionPreflight.status(.contacts) == .granted else {
            return permissionDeniedEnvelope(context: context)
        }
        guard let identifier = input["identifier"]?.stringValue?
            .trimmingCharacters(in: .whitespacesAndNewlines),
              !identifier.isEmpty else {
            return failedEnvelope(reason: "Supply the exact identifier from contacts.search.")
        }
        let writeKeys: [CNKeyDescriptor] = [
            CNContactGivenNameKey,
            CNContactFamilyNameKey,
            CNContactIdentifierKey,
        ] as [CNKeyDescriptor]
        do {
            let existing = try store.unifiedContact(withIdentifier: identifier, keysToFetch: writeKeys)
            guard let mutable = existing.mutableCopy() as? CNMutableContact else {
                return failedEnvelope(reason: "Failed to obtain mutable copy")
            }
            let req = CNSaveRequest()
            req.delete(mutable)
            try store.execute(req)
            return try ReceiptAnswer().answer()
        } catch {
            return failedEnvelope(error: error, context: context)
        }
    }


    private static func exactNameMatches(store: CNContactStore, name: String, keys: [CNKeyDescriptor]) throws -> [CNContact] {
        let wanted = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !wanted.isEmpty else { return [] }
        return try store.unifiedContacts(matching: CNContact.predicateForContacts(matchingName: wanted), keysToFetch: keys).filter {
            ContactCard.name($0).caseInsensitiveCompare(wanted) == .orderedSame
        }
    }


    private static func permissionDeniedEnvelope(context: MacOperationContext) -> JSONValue {
        if context.handsBack { return SkillRunContext.handBack("macOS Contacts permission") }
        return .object([
            "status": .string("denied"),
            "reason": .string("os_permission_denied"),
            "integration": .string("contacts"),
            "remedy": SystemPermissionPreflight.remedy("contacts") ?? .null,
        ])
    }


    private static func selectedSearch(_ input: [String: JSONValue]) throws -> (kind: SearchKind, text: String) {
        for kind in searchKinds {
            guard case .string(let raw)? = input[kind.rawValue] else { continue }
            return (kind, raw.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        if case .string(let raw)? = input["query"] {
            let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            return (looksLikeEmail(text) ? .email : looksLikePhone(text) ? .phone : .name, text)
        }
        throw ToolFailureError("Supply query, identifier, name, phone or email.", argumentPath: "$", effects: .none, code: "invalid_input")
    }

    private static func parseLabeledValues(_ value: JSONValue?, field: String) throws -> [(label: String, value: String)] {
        guard let value else { return [] }
        guard case .array(let items) = value else {
            throw ToolFailureError("\(field) must be an array of {label,value} entries.", argumentPath: "$." + field, effects: .none, code: "invalid_input")
        }
        return try items.enumerated().map { index, item in
            guard case .object(let entry) = item,
                  case .string(let label)? = entry["label"], case .string(let text)? = entry["value"],
                  !label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw ToolFailureError("Each \(field) entry needs nonblank label and value strings.", argumentPath: "$.\(field)[\(index)]", effects: .none,
                    code: "invalid_input")
            }
            return (label.trimmingCharacters(in: .whitespacesAndNewlines), text.trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }


    private static func looksLikePhone(_ s: String) -> Bool {
        let allowed = CharacterSet(charactersIn: "0123456789-+() .")
        let scalars = s.unicodeScalars
        guard !scalars.isEmpty else { return false }
        guard scalars.allSatisfy({ allowed.contains($0) }) else { return false }
        let digitCount = s.filter { $0.isNumber }.count
        return digitCount >= 3
    }

    private static func looksLikeEmail(_ s: String) -> Bool {
        s.contains("@")
    }


    private static func contactLabel(forPhone label: String) -> String {
        switch label.lowercased() {
        case "mobile", "cell", "cell phone": return CNLabelPhoneNumberMobile
        case "iphone": return CNLabelPhoneNumberiPhone
        case "main": return CNLabelPhoneNumberMain
        case "home": return CNLabelHome
        case "work": return CNLabelWork
        case "other", "": return CNLabelOther
        case "home fax": return CNLabelPhoneNumberHomeFax
        case "work fax": return CNLabelPhoneNumberWorkFax
        default: return label
        }
    }

    private static func contactLabel(forEmail label: String) -> String {
        switch label.lowercased() {
        case "home": return CNLabelHome
        case "work": return CNLabelWork
        case "other", "": return CNLabelOther
        case "icloud": return CNLabelEmailiCloud
        default: return label
        }
    }
}
