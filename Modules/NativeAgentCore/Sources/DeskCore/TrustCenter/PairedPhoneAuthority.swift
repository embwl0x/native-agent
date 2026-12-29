import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `PairedPhoneAuthority.swift` | The paired phones, one kept value, and the check its bytes must pass |

public enum PairedPhoneAuthority {
    public struct Phone: Codable, Identifiable, Sendable, Equatable {
        public enum Status: String, Codable, Sendable { case pending, paired, removed }
        public let id: String
        public let publicKey: Data
        public var status: Status
        public var confirmed: Bool?
        public var acceptance: String?

        public init(id: String, publicKey: Data, status: Status, confirmed: Bool? = nil, acceptance: String? = nil) {
            self.id = id
            self.publicKey = publicKey
            self.status = status
            self.confirmed = confirmed
            self.acceptance = acceptance
        }

        public var code: String { NAPairingConfirmation.code(for: id) }
        public var confirmationOwed: Bool { status == .paired && confirmed != true }
    }

    public static func pairedCountChecked(at url: URL) throws -> Int {
        try read(at: url).filter { $0.status == .paired }.count
    }

    public static func read(at url: URL) throws -> [Phone] { try saved(at: url).read() }

    public static func deliveryIDs(at url: URL) throws -> [String] {
        let bytes: Data
        do { bytes = try Data(contentsOf: url) }
        catch CocoaError.fileReadNoSuchFile { return [] }
        let phones = try JSONDecoder().decode([Phone].self, from: bytes)
        try validate(phones)
        return phones.filter { $0.status == .paired }.map(\.id).sorted()
    }

    package static func saved(at url: URL) -> Kept<[Phone]> {
        .at(url, empty: [], form: .json(check: validate))
    }

    private static func validate(_ phones: [Phone]) throws {
        guard Set(phones.map(\.id)).count == phones.count,
              phones.allSatisfy({ $0.publicKey.count == 32 && $0.id == DeviceApprovalSignature.deviceID(publicKey: $0.publicKey) }) else {
            throw unavailable
        }
    }

    private static var unavailable: NSError {
        NSError(domain: "NativeAgentPairing", code: 1, userInfo: [
            NSLocalizedDescriptionKey: "I couldn’t read the paired phones. I haven’t accepted this decision.",
        ])
    }
}
