import Contacts
import Foundation
import NativeAgentCore
import PersistenceCore
// Blueprint: | `MacContactsExecutor+Kinds.swift` | The contact every Contacts action answers with |

package struct ContactCard: DoorThing {
    package static let kind = "contact"
    package static let identity = "identifier"

    package struct Entry: DoorAnswer {
        package let label: String
        package let value: String
    }

    package let identifier: String
    package let name: String
    package let phones: [Entry]
    package let emails: [Entry]
    package let givenName: String
    package let familyName: String
    package let organization: String
    package let postalAddresses: [Entry]?
    package let birthday: String?
    package let relations: [Entry]?
    package let urls: [Entry]?
    package let nickname: String?
    package let socialProfiles: [Entry]?

    init(_ contact: CNContact) {
        func entry(_ label: String?, _ raw: String) -> Entry? {
            let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            return value.isEmpty ? nil : Entry(label: Self.label(label), value: value)
        }
        func told(_ key: String, _ entries: () -> [Entry]) -> [Entry]? {
            guard contact.isKeyAvailable(key) else { return nil }
            let entries = entries()
            return entries.isEmpty ? nil : entries
        }
        identifier = contact.identifier
        name = Self.name(contact)
        phones = contact.phoneNumbers.map { Entry(label: Self.label($0.label), value: $0.value.stringValue) }
        emails = contact.emailAddresses.map { Entry(label: Self.label($0.label), value: $0.value as String) }
        givenName = contact.givenName
        familyName = contact.familyName
        organization = contact.organizationName
        postalAddresses = told(CNContactPostalAddressesKey) {
            contact.postalAddresses.compactMap { entry($0.label, CNPostalAddressFormatter.string(from: $0.value, style: .mailingAddress)) }
        }
        birthday = contact.isKeyAvailable(CNContactBirthdayKey) ? contact.birthday.flatMap { birthday in
            guard let month = birthday.month, let day = birthday.day else { return nil }
            return unsafe (birthday.year.map { unsafe String(format: "%04d", $0) } ?? "-") + String(format: "-%02d-%02d", month, day)
        } : nil
        relations = told(CNContactRelationsKey) { contact.contactRelations.compactMap { entry($0.label, $0.value.name) } }
        nickname = contact.isKeyAvailable(CNContactNicknameKey) && !contact.nickname.isEmpty
            ? NativeAppSecretRedactor.redactText(contact.nickname) : nil
        socialProfiles = told(CNContactSocialProfilesKey) {
            contact.socialProfiles.compactMap { item in
                let profile = item.value
                let handle = profile.username.isEmpty ? profile.urlString : profile.username
                return entry(NativeAppSecretRedactor.redactText(profile.service), NativeAppSecretRedactor.redactText(handle))
            }
        }
        urls = told(CNContactUrlAddressesKey) {
            contact.urlAddresses.compactMap { entry($0.label, NativeAppSecretRedactor.redactText($0.value as String)) }
        }
    }

    static func name(_ contact: CNContact) -> String {
        [contact.givenName, contact.familyName].filter { !$0.isEmpty }.joined(separator: " ")
    }

    private static func label(_ raw: String?) -> String {
        guard let raw, !raw.isEmpty else { return "other" }
        return CNLabeledValue<NSString>.localizedString(forLabel: raw)
    }
}

package struct ContactsAnswer: DoorAnswer {
    package let contacts: [ContactCard]
    package let count: Int
    package let total: Int
    package let lookup: String
    package let message: String?
}
