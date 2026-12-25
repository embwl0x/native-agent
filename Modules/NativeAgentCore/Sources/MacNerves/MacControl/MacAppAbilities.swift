import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `MacAppAbilities.swift` | `MacAppAbilities`: the active abilities that reach an app, told by what each declares it reaches, and the line that names them, and the app's own door for agents, wherever the app is looked at or a name in it is missing |

enum MacAppAbilities {
    struct Ability: Sendable, Equatable {
        let id: String
        let name: String
    }

    static let mostNamed = 6

    static func reaching(_ bundle: String, dataRoot: URL) throws -> [Ability] {
        guard let app = OpenURLClassification.normalizedBundleID(bundle) else { return [] }
        return try AbilityStore(dataRoot: dataRoot).partCallRows().compactMap { row in
            guard row["status"] == .string("active"), row["callable"] == .bool(true), let id = row["id"]?.stringValue,
                  row["permissions"]?.arrayValue?.contains(where: { reaches(app, $0.stringValue) }) == true else { return nil }
            return Ability(id: id, name: row["name"]?.stringValue ?? id)
        }
    }

    private static func reaches(_ app: String, _ permission: String?) -> Bool {
        switch permission.flatMap({ PartReachGrant($0) }) {
        case .appRead(let id), .appWrite(let id), .appURL(let id, _): OpenURLClassification.normalizedBundleID(id) == app
        default: false
        }
    }

    static func line(for bundle: String?, dataRoot: URL) -> String? {
        guard let bundle else { return nil }
        let lines = [abilities(bundle, dataRoot: dataRoot), door(bundle)].compactMap { $0 }
        return lines.isEmpty ? nil : lines.joined(separator: " ")
    }

    private static func door(_ bundle: String) -> String? {
        let app = MacAppIndex.installed(MacAppIndex.shared.readyApps() ?? []).first { $0.bundleID == bundle && $0.agentDoor != nil }
        return app.map { "\($0.name) has its own door for agents (MCP). The user turns it on in the app's settings." }
    }

    private static func abilities(_ bundle: String, dataRoot: URL) -> String? {
        let able: [Ability]
        do { able = try reaching(bundle, dataRoot: dataRoot) }
        catch {
            nativeLog("The abilities that reach an app could not be read: %@", error.localizedDescription)
            return nil
        }
        guard !able.isEmpty else { return nil }
        let named = able.prefix(mostNamed).map { "\($0.name) (authored.\($0.id))" }.joined(separator: ", ")
        return "Some of this can be done without the window: \(named)" + (able.count > mostNamed ? ", and \(able.count - mostNamed) more." : ".")
    }
}
