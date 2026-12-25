import Foundation
// Blueprint: | `AbilityStore+Seed.swift` | `AbilityStore.seedFunction`: one function as the shipped or authored source shows it |

extension AbilityStore {
    public static func seedFunction(_ name: String, of id: String, dataRoot: URL) async throws -> String? {
        guard let url = try seedURL(id) else { return nil }
        let seed = try decode(url)
        guard seed.id == id else { throw CocoaError(.fileReadCorruptFile) }
        return try await function(name, in: seed.body, dataRoot: dataRoot)
    }

    package static func function(_ name: String, in body: String, dataRoot: URL) async throws -> String? {
        guard let span = try await OwnedProgramRunner(dataRoot: dataRoot).analyze(body).functions[name] else { return nil }
        return (body as NSString).substring(with: NSRange(location: span[0], length: span[1] - span[0]))
    }
}
