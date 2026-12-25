import Foundation
import CryptoKit
import NativeAgentCore
import PersistenceCore
import NativeAgentShared
// Blueprint: | `PersonaCompiler.swift` | Compile the held persona documents and profile, and render them in one layout per occasion |

public actor PersonaCompiler {
    public typealias Held = [String: [String: String]]

    public struct Layout: Sendable, Equatable {
        public enum Headings: Sendable, Equatable {
            case titles
            case files
        }

        public let documents: [String]
        public let headings: Headings
        public let userMemoryCore: UserPicture?
        public let trimmed: Bool

        public init(documents: [String], headings: Headings = .titles, userMemoryCore: UserPicture? = nil, trimmed: Bool = false) {
            self.documents = documents
            self.headings = headings
            self.userMemoryCore = userMemoryCore
            self.trimmed = trimmed
        }

        public static func prompt(surface: String, userMemoryCore: UserPicture? = nil) -> Layout {
            Layout(documents: ["IDENTITY"] + PersonaCompiler.canonicalDocOrder + ["surface:\(surface)"],
                userMemoryCore: userMemoryCore, trimmed: true)
        }

        public static func dream(userMemoryCore: UserPicture?) -> Layout {
            Layout(documents: ["IDENTITY", "SOUL", "VOICE", "GROWTH", "USER", "AGENTS"], headings: .files, userMemoryCore: userMemoryCore)
        }
    }

    private struct ResolvedCompilation {
        let packet: PersonalityPacket
        let documents: [PersonaContextDocumentSource]
    }

    internal let engine: PersonaEngine

    package static let canonical = "canonical"
    private static let canonicalDocOrder: [String] = [
        "SOUL", "VOICE", "USER", "GROWTH", "MEMORY", "AGENTS",
    ]

    public init(engine: PersonaEngine = PersonaEngine()) {
        self.engine = engine
    }


    public func compile(
        surface: String,
        personaOverride: String? = nil,
        userMemoryCore: UserPicture? = nil,
        held: Held,
        includeVoice: Bool = true
    ) async throws -> PersonalityPacket {
        let persona = try Self.resolveActivePersona(held: held, personaOverride: personaOverride)
        let documents = try Self.canonicalDocuments(persona: persona, held: held, includeVoice: includeVoice)
        let identity = try Self.identityPrompt(dataRoot: await engine.dataRootURL)
        return Self.resolvedCompilation(
            surface: surface, persona: persona,
            documents: documents, identity: identity, held: held, userMemoryCore: userMemoryCore
        ).packet
    }

    public static func selectedPersonaID(held: Held, personaOverride: String?) throws -> String {
        try resolveActivePersona(held: held, personaOverride: personaOverride).id
    }

    private static func canonicalDocuments(
        persona: (kind: String, id: String), held: Held, includeVoice: Bool = true
    ) throws -> [PersonaContextDocumentSource] {
        var documents: [PersonaContextDocumentSource] = []
        for (order, id) in canonicalDocOrder.enumerated() where includeVoice || !ReplyInfluence.expressive.contains(id) {
            let owner = held[persona.id]?[id] == nil ? canonical : persona.id
            if let text = held[owner]?[id] {
                documents.append(PersonaContextDocumentSource(
                    id: id, persona: owner, content: id == "USER" ? UserPicture.authoredText(text) : text,
                    canonicalOrder: order, surfaceOverride: false))
            } else if id != "MEMORY" {
                throw PersonaEngineError.missingRequiredDocument(document: id)
            }
        }
        return documents
    }

    private static func resolvedCompilation(
        surface: String,
        persona: (kind: String, id: String),
        documents: [PersonaContextDocumentSource],
        identity: String,
        held: Held,
        userMemoryCore: UserPicture? = nil
    ) -> ResolvedCompilation {
        var documents = documents
        if let guidance = held[canonical]?["surface:\(surface)"] {
            documents.append(PersonaContextDocumentSource(
                id: "surface:\(surface)", persona: canonical, content: guidance,
                canonicalOrder: canonicalDocOrder.count, surfaceOverride: true))
        }
        var activeDocs = Dictionary(uniqueKeysWithValues: documents.map { ($0.id, $0.content) })
        activeDocs["IDENTITY"] = identity
        let packet = PersonalityPacket(
            surface: surface,
            personaKind: persona.kind,
            personaId: persona.id,
            fingerprint: fingerprint(documents: activeDocs, surface: surface),
            compiledSystemPrompt: render(activeDocs, .prompt(surface: surface, userMemoryCore: userMemoryCore)),
            activeDocs: activeDocs,
            extras: nil
        )
        return ResolvedCompilation(packet: packet, documents: documents)
    }

    public static func render(_ documents: [String: String], _ layout: Layout) -> String {
        let sections = layout.documents.compactMap { id -> String? in
            if id == "IDENTITY" { return documents[id].map { "# IDENTITY now\n" + $0 } }
            switch layout.headings {
            case .titles:
                guard let document = documents[id] else { return nil }
                let body = id == "USER"
                    ? (layout.userMemoryCore?.prompt ?? UserPicture(document: document).preamble) : document
                if id.hasPrefix("surface:") {
                    return "Surface guidance for \(id.dropFirst("surface:".count)):\n\(body)"
                }
                return body.isEmpty ? nil : "# \(id)\n\(body)"
            case .files:
                let raw = documents[id] ?? ""
                let body = id == "USER" ? (layout.userMemoryCore?.prompt ?? UserPicture(document: raw).preamble) : raw
                return "--- \(id).md ---\n" + (body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "(empty)" : body)
            }
        }.joined(separator: "\n\n")
        return layout.trimmed ? sections.trimmingCharacters(in: .whitespacesAndNewlines) : sections
    }

    public static func identityPrompt(dataRoot: URL) throws -> String {
        let profile = try compileProfile(dataRoot: dataRoot)
        let name = agentDisplayName(profile: profile)
        let user = profile.extras["userName"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
        let address = user.flatMap { $0.isEmpty ? nil : "\nThe user goes by \($0)." } ?? ""
        return "Your name is \(name)." + address
    }

    public func contextSourceSnapshots(
        surfaces: [String],
        personaOverrides: [String: String] = [:],
        held: Held
    ) async throws -> [PersonaContextSourceSnapshot] {
        let selected = PersonaSelection.current() ?? ""
        let identity = try Self.identityPrompt(dataRoot: await engine.dataRootURL)
        var snapshots: [PersonaContextSourceSnapshot] = []
        for surface in surfaces {
            let persona = try Self.resolveActivePersona(held: held, personaOverride: personaOverrides[surface] ?? selected)
            let documents = try Self.canonicalDocuments(persona: persona, held: held)
            let resolved = Self.resolvedCompilation(
                surface: surface, persona: persona, documents: documents, identity: identity, held: held)
            snapshots.append(PersonaContextSourceSnapshot(packet: resolved.packet, documents: resolved.documents))
        }
        return snapshots
    }

    public nonisolated static func compileProfile(
        dataRoot: URL = PersistenceCore.defaultDataRoot()
    ) throws -> CompiledPersonalityProfile {
        let profileURL = dataRoot
            .appendingPathComponent("memory", isDirectory: true)
            .appendingPathComponent("profile.json")
        do {
            _ = try FileManager.default.attributesOfItem(atPath: profileURL.path)
        } catch {
            throw PersonaEngineError.profileUnavailable(path: profileURL.path, reason: error.localizedDescription,
                absent: (error as? CocoaError)?.isFileAbsent == true)
        }
        do {
            let data = try Data(contentsOf: profileURL)
            guard let raw = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw PersonaEngineError.underlying("The profile must be a JSON object.")
            }
            return try decodeProfile(raw: raw)
        } catch {
            throw PersonaEngineError.profileUnavailable(path: profileURL.path, reason: error.localizedDescription)
        }
    }

    public nonisolated static func configuredNames(dataRoot: URL) throws -> (agent: String, user: String) {
        let profile = try compileProfile(dataRoot: dataRoot)
        guard case .string(let supplied)? = profile.extras["userName"],
              !supplied.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw PersonaEngineError.underlying("The saved userName must be nonempty text. \(profileRepairInstruction)")
        }
        return (agentDisplayName(profile: profile), supplied.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    public nonisolated static func agentDisplayName(
        profile: CompiledPersonalityProfile
    ) -> String {
        NativeAgentIdentity.displayName(profile.name)
    }

    public nonisolated static func agentDisplayName(
        dataRoot: URL = PersistenceCore.defaultDataRoot()
    ) -> String {
        do { return agentDisplayName(profile: try compileProfile(dataRoot: dataRoot)) }
        catch {
            FileHandle.standardError.write(Data("Persona identity unavailable: \(error.localizedDescription)\n".utf8))
            return ""
        }
    }


    private static func resolveActivePersona(
        held: Held,
        personaOverride: String?
    ) throws -> (kind: String, id: String) {
        let name = (personaOverride ?? PersonaSelection.current() ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let id = name.isEmpty ? canonical : name
        guard held[id]?.isEmpty == false else {
            throw PersonaEngineError.underlying("I have no persona named \(id).")
        }
        return (id == canonical ? "Default" : "Custom", id)
    }

    package static func usablePersonas(held: Held) -> [String] {
        held.keys.sorted().filter { name in
            guard let persona = try? resolveActivePersona(held: held, personaOverride: name), persona.id == name else { return false }
            return (try? canonicalDocuments(persona: persona, held: held)) != nil
        }
    }

    public static func fingerprint(documents: [String: String], surface: String) -> String {
        var documents = documents
        let surfaceID = "surface:\(surface)"
        if let guidance = documents.removeValue(forKey: surfaceID) {
            documents["surfaceGuidance"] = render([surfaceID: guidance], Layout(documents: [surfaceID]))
        }
        var hasher = SHA256()
        let ids = documents.keys.sorted()
        for id in ids {
            hasher.update(data: Data(id.utf8))
            hasher.update(data: Data([0x1F]))
            hasher.update(data: Data((documents[id] ?? "").utf8))
            hasher.update(data: Data([0x1E]))
        }
        hasher.update(data: Data("surface=".utf8))
        hasher.update(data: Data(surface.utf8))
        let digest = hasher.finalize()
        let hex = SHA256Hex.encode(digest)
        return String(hex.prefix(16))
    }
}
