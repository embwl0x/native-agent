import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `PairedPhoneAuthority.swift` | Read and check stored phone pairing authority |

public enum PairedPhoneAuthority {
    public struct Phone: Codable, Identifiable, Sendable {
        public enum Status: String, Codable, Sendable { case pending, paired, removed }
        public let id: String
        public let publicKey: Data
        public var status: Status
        /// The phone acknowledged this Mac's acceptance. Until it does, that acceptance is owed to the phone and resent.
        public var confirmed: Bool?
        /// This acceptance's identity, new each time the phone becomes paired; only an acknowledgement echoing it settles what is owed.
        public var acceptance: String?

        public init(id: String, publicKey: Data, status: Status, confirmed: Bool? = nil, acceptance: String? = nil) {
            self.id = id
            self.publicKey = publicKey
            self.status = status
            self.confirmed = confirmed
            self.acceptance = acceptance
        }

        public var confirmationOwed: Bool { status == .paired && confirmed != true }
    }

    public static func pairedCountChecked(at url: URL) throws -> Int {
        try read(at: url).filter { $0.status == .paired }.count
    }

    public static func read(at url: URL) throws -> [Phone] {
        let fm = FileManager.default
        let attributes: [FileAttributeKey: Any]
        do { attributes = try fm.attributesOfItem(atPath: url.path) }
        catch let error as NSError {
            if error.domain == NSCocoaErrorDomain && error.code == NSFileReadNoSuchFileError { return [] }
            throw error
        }
        guard attributes[.type] as? FileAttributeType == .typeRegular else { throw unavailable }
        guard let size = attributes[.size] as? NSNumber, size.int64Value <= 128 * 1024 else {
            throw unavailable
        }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let data = try handle.read(upToCount: 128 * 1024 + 1) ?? Data()
        guard data.count <= 128 * 1024 else { throw unavailable }
        let rows = try JSONDecoder().decode([Phone].self, from: data)
        guard Set(rows.map(\.id)).count == rows.count,
              rows.allSatisfy({ $0.publicKey.count == 32 && $0.id == DeviceApprovalSignature.deviceID(publicKey: $0.publicKey) }) else {
            throw unavailable
        }
        return rows
    }

    private static var unavailable: NSError {
        NSError(domain: "NativeAgentPairing", code: 1, userInfo: [
            NSLocalizedDescriptionKey: "I couldn’t read the paired phones. I haven’t accepted this decision.",
        ])
    }
}
