import Foundation
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `DeskChoice.swift` | The version a piece of work chose for its aim: one exact version of a made thing, or words; what it is called, what the latest is and whether it still stands in Make |

package enum DeskChoice: Sendable, Equatable {
    case words(String)
    case made(ref: String, version: Int)

    package init?(_ value: JSONValue) {
        if let words = value.stringValue { self = .words(words); return }
        guard let fields = value.objectValue, Set(fields.keys) == ["ref", "version"], let name = fields["ref"]?.stringValue,
              let version = fields["version"]?.integerValue.map({ Int(clamping: $0) }), version > 0 else { return nil }
        let piece = PageAddress.versionedPiece(name)
        guard piece == nil || piece?.version == version else { return nil }
        let ref = (piece?.ref ?? PageAddress.id(name, kind: "piece")).lowercased()
        guard MakeStudio.isRef(ref) else { return nil }
        self = .made(ref: ref, version: version)
    }

    package var json: JSONValue {
        switch self {
        case .words(let words): .string(words)
        case .made(let ref, let version): .object(["ref": .string(ref), "version": .int(Int64(version))])
        }
    }

    package var place: String? {
        switch self {
        case .made(let ref, let version): DeskThing.made(ref, version: version).name
        case .words(let words): DeskThing.isPlace(words) ? words : nil
        }
    }

    package var words: String {
        switch self {
        case .words(let words): words
        case .made(let ref, let version): "version \(version) of \(DeskThing.made(ref, version: nil).name)"
        }
    }

    package struct Standing: Sendable {
        package let ref: String
        package let version: Int
        package let name: String?
        package let latest: Int?
        package let stands: Bool

        package var called: String { "version \(version) of " + (name.map { "“" + $0 + "”" } ?? "a piece that is gone from Make") }
        package var words: String {
            guard name != nil else { return "Chose " + called }
            guard stands else { return "Chose \(called), which is gone from Make" }
            return latest == version ? "Chose \(called), the latest" : "Chose \(called), latest is \(latest ?? version)"
        }
    }

    package func standing(in dataRoot: URL) throws -> Standing? {
        guard case .made(let ref, let version) = self else { return nil }
        let studio = MakeStudio(dataRoot: dataRoot), meta = try studio.readMeta(ref)
        return Standing(ref: ref, version: version, name: meta.map { studio.name($0) }, latest: meta?.versions.last?.n,
                        stands: meta?.made(version) != nil)
    }
}

extension DeskStore {
    package func chosenVersions() async throws -> MakeStudio.Chosen {
        try await liveState().items.reduce(into: [:]) { chosen, item in
            if case .made(let ref, let version)? = item.choice { chosen[ref, default: []].insert(version) }
        }
    }
}
