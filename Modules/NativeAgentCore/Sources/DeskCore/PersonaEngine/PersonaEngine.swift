import Foundation
import NativeAgentShared
import NativeAgentCore
import PersistenceCore
// Blueprint: | `PersonaEngine.swift` | `PersonaEngine`, `PersonaSelection`. |

public enum PersonaSelection {
    public static func current(defaults: UserDefaults = .standard) -> String? {
        let name = defaults.string(forKey: "chatPersona")?.trimmingCharacters(in: .whitespacesAndNewlines)
        return name?.isEmpty == false ? name : nil
    }

    public static func select(_ name: String, defaults: UserDefaults = .standard) {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if clean.isEmpty { defaults.removeObject(forKey: "chatPersona") }
        else { defaults.set(clean, forKey: "chatPersona") }
    }
}



public enum PersonaEngineError: Error, LocalizedError {
    case rootUnreadable(reason: String)
    case missingRequiredDocument(path: String)
    case profileUnavailable(path: String, reason: String, absent: Bool = false)
    case underlying(String)

    public var errorDescription: String? {
        switch self {
        case .rootUnreadable(let r): return "persona root unreadable: \(r)"
        case .missingRequiredDocument(let path):
            return """
                Required persona document is missing: \(path). Compilation creates only checked-missing required documents after completed onboarding and a \
                checked profile. Complete or repair onboarding and memory/profile.json, then compile again; existing unreadable documents require restoration \
                or access repair.
                """
        case .profileUnavailable(let path, let reason, _):
            return "The saved personality profile is unavailable at \(path). \(PersonaCompiler.profileRepairInstruction) \(reason)"
        case .underlying(let m): return m
        }
    }
}


public enum PersonaRootResolver {
    public static func resolveIsolated(dataRoot: URL) -> URL {
        dataRoot.standardizedFileURL.appendingPathComponent("persona", isDirectory: true)
    }
}

public struct PersonaToolWriteResult: Sendable, Equatable {
    public let kind: String
    public let path: String
    public let backupPath: String?
    public let bytesWritten: Int?
    public let bytesAppended: Int?

    public init(kind: String, path: String, backupPath: String?, bytesWritten: Int?, bytesAppended: Int?) {
        self.kind = kind
        self.path = path
        self.backupPath = backupPath
        self.bytesWritten = bytesWritten
        self.bytesAppended = bytesAppended
    }
}


public actor PersonaEngine {
    private let root: URL
    private let dataRoot: URL

    public init(
        root: URL = PersistenceCore.defaultPersonaRoot(),
        dataRoot: URL = PersistenceCore.defaultDataRoot()
    ) {
        self.root = root
        self.dataRoot = dataRoot
    }

    public static func isolated(dataRoot: URL) -> PersonaEngine {
        PersonaEngine(
            root: PersonaRootResolver.resolveIsolated(dataRoot: dataRoot),
            dataRoot: dataRoot
        )
    }

    public var personaRoot: URL { root }

    public var dataRootURL: URL { dataRoot }

    public static func readPersonaDocument(at url: URL) throws -> String {
        try readPersonaDocumentContents(at: url).text
    }

    static func readPersonaDocumentContents(at url: URL) throws -> (text: String, data: Data) {
        let data = try Data(contentsOf: url)
        guard let text = String(data: data, encoding: .utf8) else {
            throw CocoaError(.fileReadInapplicableStringEncoding, userInfo: [
                NSFilePathErrorKey: url.path, NSStringEncodingErrorKey: String.Encoding.utf8.rawValue
            ])
        }
        return (text, data)
    }


    public func listPersonaDocSpecs() async throws -> PersonaDocListing {
        var docs: [PersonaDocSpec] = []
        for spec in Self.personalityDocSpecsFixed {
            let url = root.appendingPathComponent(spec.filename)
            if try Self.personaDocumentIsMissing(at: url) {
                throw PersonaEngineError.missingRequiredDocument(path: url.path)
            }
            let content: String
            do { content = try Self.readPersonaDocument(at: url) }
            catch {
                throw PersonaEngineError.rootUnreadable(
                    reason: "cannot read \(url.path): \(error.localizedDescription). Repair or restore this document before continuing."
                )
            }
            let values = try url.resourceValues(forKeys: [.contentModificationDateKey])
            docs.append(PersonaDocSpec(
                id: spec.id, title: spec.title, filename: spec.filename,
                path: url.path, content: content,
                updatedAt: values.contentModificationDate.map { NativeTimestampFormat.fractionalZulu($0) }
            ))
        }
        return PersonaDocListing(docs: docs, updatedAt: NativeTimestampFormat.fractionalZulu(Date()))
    }

}



public struct PersonaDocListing: Sendable, Equatable, Codable {
    public let docs: [PersonaDocSpec]
    public let updatedAt: String?

    public init(docs: [PersonaDocSpec], updatedAt: String?) {
        self.docs = docs
        self.updatedAt = updatedAt
    }
}

extension PersonaEngine {
    public nonisolated static func readPersonality(dataRoot: URL) async throws -> PersonalityProfile {
        try await Task.detached { try PersonaCompiler.compileProfile(dataRoot: dataRoot).sharedProfile }.value
    }
}
