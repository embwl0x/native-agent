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
    case missingRequiredDocument(document: String)
    case profileUnavailable(path: String, reason: String, absent: Bool = false)
    case underlying(String)

    public var errorDescription: String? {
        switch self {
        case .missingRequiredDocument(let document):
            return "The agent holds no \(document) in mind. Write it again; nothing was created in its place."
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
}


extension PersonaEngine {
    public nonisolated static func readPersonality(dataRoot: URL) async throws -> PersonalityProfile {
        try await Task.detached { try PersonaCompiler.compileProfile(dataRoot: dataRoot).sharedProfile }.value
    }
}
