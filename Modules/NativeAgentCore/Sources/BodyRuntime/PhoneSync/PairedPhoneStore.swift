import Foundation
import Combine
import NativeAgentShared
import NativeAgentCore
import PersistenceCore
import DeskCore
// Blueprint: | `PairedPhoneStore.swift` | Canonical pairing-array mutations; local approval authority excluded from export and sync. |

@MainActor
public final class PairedPhoneStore: ObservableObject {
    public typealias Phone = PairedPhoneAuthority.Phone

    @Published public private(set) var phones: [Phone] = []
    @Published public private(set) var message: String?
    private let saved: Kept<[Phone]>
    private let storage: DeviceSyncStorage
    private var observationTask: Task<Void, Never>?

    init(url: URL, storage: DeviceSyncStorage) {
        let saved = PairedPhoneAuthority.saved(at: url)
        self.saved = saved
        self.storage = storage
        observationTask = Task { [weak self] in
            let changes = saved.changes()
            self?.show()
            for await _ in changes { self?.show() }
        }
    }
    deinit { observationTask?.cancel() }

    nonisolated public static func pairedCountChecked(at url: URL) throws -> Int {
        try PairedPhoneAuthority.pairedCountChecked(at: url)
    }

    public func checkedPhones() async -> [Phone]? { show() }

    @discardableResult
    private func show() -> [Phone]? {
        do {
            let rows = try saved.read()
            if phones != rows { phones = rows }
            message = nil
            return rows
        } catch {
            message = "The paired phones could not be read: \(error.localizedDescription). Restore access to paired_phones.json and try again."
            return nil
        }
    }

    @discardableResult
    public func setStatus(_ status: Phone.Status, id: String) async -> Bool {
        do {
            try await storage.perform { [saved] in
                try saved.edit { rows in
                    guard let index = rows.firstIndex(where: { $0.id == id }) else { throw StoreError.unavailable }
                    guard rows[index].status != status else { return }
                    rows[index].status = status
                    rows[index].confirmed = nil
                    rows[index].acceptance = status == .paired ? UUID().uuidString : nil
                }
            }
            show()
            return true
        } catch {
            message = StoreError.unavailable.localizedDescription
            return false
        }
    }

    @discardableResult
    func confirm(id: String, acceptance: String) async -> Bool {
        do {
            try await storage.perform { [saved] in
                try saved.edit { rows in
                    guard let index = rows.firstIndex(where: { $0.id == id && $0.status == .paired }) else { throw StoreError.notPaired }
                    guard (rows[index].acceptance ?? "") == acceptance else { throw StoreError.earlierAcceptance }
                    rows[index].confirmed = true
                }
            }
            show()
            return true
        } catch {
            message = (error as? StoreError)?.localizedDescription ?? StoreError.unavailable.localizedDescription
            return false
        }
    }

    enum Authorization: Sendable {
        case authorized(pairingAcceptance: String?)
        case status(Phone?)
        case pending(String, newlyAsking: Phone?)
        case refused(String)
    }

    func authorize(_ action: InboxAction) async -> Authorization {
        do {
            return try await storage.perform { [saved] in
                let identity = try DeviceApprovalSignature.verify(JSONEncoder().encode(action))
                if action.action == NAPairingConfirmation.status {
                    return .status(try saved.read().first { $0.id == identity.id })
                }
                let isPairing = action.action == "pairDevice"
                let answer = try saved.edit { rows -> Authorization in
                    let asks = NAPairingConfirmation.pending
                    guard let index = rows.firstIndex(where: { $0.id == identity.id }) else {
                        guard isPairing else { throw StoreError.notPaired }
                        guard rows.count < 100 else { throw StoreError.unavailable }
                        let phone = Phone(id: identity.id, publicKey: identity.key, status: .pending)
                        rows.append(phone)
                        return .pending(asks, newlyAsking: phone)
                    }
                    if rows[index].status == .paired {
                        guard isPairing else { return .authorized(pairingAcceptance: nil) }
                        if rows[index].acceptance?.isEmpty != false { rows[index].acceptance = UUID().uuidString }
                        return .authorized(pairingAcceptance: rows[index].acceptance)
                    }
                    guard rows[index].status == .removed, isPairing else { return .pending(asks, newlyAsking: nil) }
                    rows[index].status = .pending
                    rows[index].confirmed = nil
                    rows[index].acceptance = nil
                    return .pending(asks, newlyAsking: rows[index])
                }
                if case .pending = answer, !isPairing { throw StoreError.notPaired }
                return answer
            }
        } catch {
            let notice = (error as? DeviceApprovalSignature.Failure)?.localizedDescription
                ?? (error as? StoreError)?.localizedDescription
                ?? StoreError.unavailable.localizedDescription
            message = notice
            return .refused(notice)
        }
    }

    private enum StoreError: LocalizedError {
        case unavailable, notPaired, earlierAcceptance
        var errorDescription: String? {
            switch self {
            case .earlierAcceptance: "The iPhone confirmed an earlier pairing."
            case .unavailable: "I couldn’t read the paired phones. I haven’t accepted this decision."
            case .notPaired: "This phone can’t approve yet. Open Pair with Mac on the phone."
            }
        }
    }
}
