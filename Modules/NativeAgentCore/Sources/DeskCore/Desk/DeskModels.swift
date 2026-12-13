import PersistenceCore
import NativeAgentShared
import SenseCore
import Foundation
// Blueprint: | `DeskModels.swift` | Shared Desk enum vocabulary and JSON scalar interpretation |



public enum CadenceMode: String, Sendable, CaseIterable, Equatable {
    case manual, on_ask, tick, event, daily, weekly, blocked_watch

    package static let names = allCases.map(\.rawValue)
}

public enum NotifyLevel: String, Sendable, CaseIterable, Equatable {
    case quiet, digest, direct, urgent

    package static let names = allCases.map(\.rawValue)
}

public enum ArchiveFinalStatus: String, Sendable, CaseIterable, Equatable {
    case done, canceled, superseded
}

public enum DeskOrigin: String, Sendable, CaseIterable, Equatable {
    case owner, agent, system

}


func jsonInt(_ obj: [String: JSONValue], _ key: String) -> Int? {
    if case .int(let i)? = obj[key] { return Int(i) }
    if case .string(let s)? = obj[key], let i = Int(s) { return i }
    return nil
}

func deskStoredCollection<T>(_ value: JSONValue?, decode: (JSONValue) -> T?) -> [T]? {
    guard let value else { return [] }
    guard case .array(let rows) = value else { return nil }
    var result: [T] = []
    for row in rows {
        guard let decoded = decode(row) else { return nil }
        result.append(decoded)
    }
    return result
}

enum DeskJSON {
    static func put(_ fields: (String, String?)..., in object: inout [String: JSONValue]) {
        for (key, value) in fields {
            if let value, !value.isEmpty { object[key] = .string(value) }
        }
    }

    static func optionalStringsAreValid(_ object: [String: JSONValue], keys: [String]) -> Bool {
        keys.allSatisfy { key in
            guard let value = object[key] else { return true }
            if case .string = value { return true }
            return false
        }
    }

    static func strings(_ value: JSONValue?, defaultWhenAbsent: Bool = true) -> [String]? {
        guard let value else { return defaultWhenAbsent ? [] : nil }
        return deskStoredCollection(value) { value in
            guard case .string(let string) = value else { return nil }
            return string
        }
    }
}
