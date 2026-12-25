import Foundation
import NativeAgentShared
import NativeAgentCore
import PersistenceCore
// Blueprint: | `PersonaEngine.swift` | `PersonaEngine`, `PersonaSelection`. |

public enum PersonaSelection {
    public static var active: String { current() ?? PersonaCompiler.canonical }

    public static func current(defaults: UserDefaults = .standard) -> String? {
        let name = defaults.string(forKey: "chatPersona")?.trimmingCharacters(in: .whitespacesAndNewlines)
        return name?.isEmpty == false ? name : nil
    }

    package static func choose(_ name: String, held: PersonaCompiler.Held) throws -> String {
        let choices = PersonaCompiler.usablePersonas(held: held)
        let available = choices.isEmpty ? "I have no complete personas." : "Available personas: " + choices.joined(separator: ", ")
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if clean.isEmpty {
            let saved = active
            let status = choices.contains(saved) ? saved : "\(saved) (unavailable)"
            return "My persona is \(status). \(available) My display name is separate."
        }
        guard choices.contains(clean) else {
            throw PersonaEngineError.underlying("I can’t select \(clean). \(available) My display name is separate.")
        }
        UserDefaults.standard.set(clean, forKey: "chatPersona")
        guard current() == clean else { throw PersonaEngineError.underlying("I couldn’t confirm the saved persona.") }
        return clean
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
