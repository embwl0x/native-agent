import Dispatch
import Foundation
import Synchronization
import NativeAgentShared
// Blueprint: | `MobileLocalStorage.swift` | The phone's small saved records off the main thread: defaults values, atomic files and voice recordings |

final class MobileLocalStorage: @unchecked Sendable {
    static func restore<Value: Decodable>(_ type: Value.Type, key: String, defaults: UserDefaults) throws -> Value? {
        guard let raw = defaults.object(forKey: key) else { return nil }
        guard let data = raw as? Data else {
            throw CocoaError(.fileReadCorruptFile, userInfo: [NSLocalizedDescriptionKey: "Saved \(key) is not a data record."])
        }
        return try JSONDecoder().decode(type, from: data)
    }

    static func recordingURL(id: String, mime: String? = nil) throws -> URL {
        guard let id = UUID(uuidString: id) else { throw CocoaError(.fileReadInvalidFileName) }
        let ext = mime == "audio/mp4" || mime == "audio/x-m4a" ? "m4a" : "caf"
        return URL.applicationSupportDirectory.appendingPathComponent("chat/attachments/\(id.uuidString).\(ext)")
    }

    static func retainRecording(_ attachment: MultimodalAttachment) throws -> URL {
        let url = try recordingURL(id: attachment.id, mime: attachment.mime)
        guard let bytes = Data(base64Encoded: attachment.base64), !bytes.isEmpty else {
            throw CocoaError(.fileReadCorruptFile)
        }
        var directory = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try directory.setResourceValues(values)
        try bytes.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        return url
    }

    private let defaults: UserDefaults
    private let queue = DispatchQueue(label: "nativeagent.mobile.defaults", qos: .utility)
    private var errors: [String: Error] = [:]

    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    private let writes = Mutex<[String: @Sendable () -> Void]>([:])

    private func submit(key: String, operation: @escaping @Sendable () -> Void) {
        let scheduled = writes.withLock { $0.updateValue(operation, forKey: key) != nil }
        guard !scheduled else { return }
        queue.async { [self] in
            let write = writes.withLock { $0.removeValue(forKey: key) }
            write?()
        }
    }

    func save<Value: Encodable & Sendable>(key: String, value: @escaping @Sendable () throws -> Value,
                                         onError: @escaping @Sendable (Error) -> Void) {
        submit(key: key) { [self] in
            do {
                let payload = try value()
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.sortedKeys]
                let data = try encoder.encode(payload)
                if defaults.data(forKey: key) != data { defaults.set(data, forKey: key) }
                errors[key] = nil
            } catch { errors[key] = error; onError(error) }
        }
    }

    @MainActor func flush() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            queue.async { [self] in
                do {
                    if let error = errors.values.first { throw error }
                    guard defaults.synchronize() else { throw DeviceSyncError.underlying(message: "The saved record could not be written.") }
                    continuation.resume()
                } catch { continuation.resume(throwing: error) }
            }
        }
    }

    @MainActor func checkpoint<Value: Encodable & Sendable>(_ value: Value, to file: URL) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            queue.async {
                do {
                    let encoder = JSONEncoder()
                    encoder.outputFormatting = [.sortedKeys]
                    let data = try encoder.encode(value)
                    do {
                        if try Data(contentsOf: file) == data { continuation.resume(); return }
                    } catch CocoaError.fileReadNoSuchFile {  }
                    try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try data.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
                    continuation.resume()
                } catch { continuation.resume(throwing: error) }
            }
        }
    }

    @MainActor func read<Value: Decodable & Sendable>(_ type: Value.Type, key: String) async throws -> Value? {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { [self] in
                do {
                    let value = try Self.restore(type, key: key, defaults: defaults)
                    continuation.resume(returning: value)
                } catch { continuation.resume(throwing: error) }
            }
        }
    }
}
