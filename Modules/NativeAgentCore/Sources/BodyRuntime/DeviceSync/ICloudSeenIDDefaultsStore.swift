import Foundation
// Blueprint: | `ICloudSeenIDDefaultsStore.swift` | Checked defaults-backed bounds for signed message replay IDs. |

enum ICloudSeenIDDefaultsStore {
    static func load(defaults: UserDefaults, key: String, cap: Int) throws -> [String] {
        guard let value = defaults.object(forKey: key) else { return [] }
        guard let stored = value as? [String], stored == cappedUnique(stored, cap: cap) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return stored
    }

    static func save(_ ids: [String], defaults: UserDefaults, key: String, cap: Int) {
        defaults.set(cappedUnique(ids, cap: cap), forKey: key)
    }

    private static func cappedUnique(_ ids: [String], cap: Int) -> [String] {
        var unique: [String] = []
        var seen: Set<String> = []
        for id in ids where seen.insert(id).inserted {
            unique.append(id)
        }
        return Array(unique.suffix(max(0, cap)))
    }
}
