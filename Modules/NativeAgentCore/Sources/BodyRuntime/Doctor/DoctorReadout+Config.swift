import Foundation
import NativeAgentCore
import PersistenceCore
// Blueprint: | `DoctorReadout+Config.swift` | Read, validate and set automatic Doctor configuration |

extension DoctorReadout {
    private static func autoDoctorPath(_ dataRoot: URL) -> URL {
        dataRoot.appendingPathComponent("auto_doctor/config.json")
    }

    public static func readAutoDoctorConfig(dataRoot: URL) -> AutoDoctorConfig {
        do {
            return try readCheckedAutoDoctorConfig(dataRoot: dataRoot)
        } catch {
            var config = AutoDoctorConfig()
            config.enabled = false
            config.runOnStartup = false
            config.readError = error.localizedDescription
            return config
        }
    }

    static func readCheckedAutoDoctorConfig(dataRoot: URL) throws -> AutoDoctorConfig {
        let path = autoDoctorPath(dataRoot)
        do { return try decodeAutoDoctorConfig(autoDoctorObject(at: path)) }
        catch {
            throw ToolFailureError("""
                Auto Doctor configuration is unavailable: \(error.localizedDescription). Use setting.set with auto_doctor.enabled, \
                auto_doctor.run_on_startup or auto_doctor.interval_seconds to set it again.
                """, effects: .none, owner: path.path, recovery: .repair)
        }
    }

    static func writeAutoDoctorValue(_ value: JSONValue, key: String, dataRoot: URL) throws {
        let path = autoDoctorPath(dataRoot)
        try CredentialFileLock.withLock(path) {
            let saved = try? autoDoctorObject(at: path)
            var object = saved ?? [:]
            let invalid = invalidAutoDoctorKeys(in: object, values: autoDoctorValues(object))
            let damaged = saved == nil || !invalid.isEmpty
            for field in invalid { object.removeValue(forKey: field) }
            switch (key, value) {
            case ("enabled", .bool(let flag)), ("run_on_startup", .bool(let flag)): object[key] = flag
            case ("interval_seconds", .int(let seconds)): object[key] = seconds
            default: throw CocoaError(.propertyListWriteInvalid)
            }
            _ = try decodeAutoDoctorConfig(object)
            let bytes = try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys])
            try DurableFiles.writeDataAtomicDurable(bytes, to: path, replacingDamaged: damaged)
        }
    }

    private static func autoDoctorObject(at path: URL) throws -> [String: Any] {
        do {
            let data = try Data(contentsOf: path)
            guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw CocoaError(.propertyListReadCorrupt)
            }
            return object
        } catch let error as CocoaError where error.isFileAbsent {
            return [:]
        }
    }

    private static func decodeAutoDoctorConfig(_ object: [String: Any]) throws -> AutoDoctorConfig {
        let config = autoDoctorValues(object)
        guard invalidAutoDoctorKeys(in: object, values: config).isEmpty else {
            throw CocoaError(.propertyListReadCorrupt)
        }
        return config
    }

    private static func autoDoctorValues(_ object: [String: Any]) -> AutoDoctorConfig {
        var config = AutoDoctorConfig()
        config.enabled = boolValue(object["enabled"])
        config.runOnStartup = boolValue(object["run_on_startup"])
        config.intervalSeconds = intValue(object["interval_seconds"])
        return config
    }

    private static func invalidAutoDoctorKeys(in object: [String: Any], values: AutoDoctorConfig) -> [String] {
        let fields = [
            ("enabled", values.enabled != nil),
            ("run_on_startup", values.runOnStartup != nil),
            ("interval_seconds", (values.intervalSeconds ?? 0) >= AutoDoctorConfig.minimumIntervalSeconds),
        ]
        return fields.compactMap { key, valid in object[key] != nil && !valid ? key : nil }
    }

    public static func boolValue(_ value: Any?) -> Bool? {
        if let bool = value as? Bool { return bool }
        if let number = value as? NSNumber { return number.boolValue }
        if let string = value as? String {
            switch string.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            case "true", "1", "yes", "on": return true
            case "false", "0", "no", "off": return false
            default: return nil
            }
        }
        return nil
    }

    public static func intValue(_ value: Any?) -> Int? {
        if let int = value as? Int { return int }
        if let number = value as? NSNumber { return Int(number.stringValue) }
        if let string = value as? String { return Int(string.trimmingCharacters(in: .whitespacesAndNewlines)) }
        return nil
    }
}
