import Foundation
import NativeAgentCore
import Observation
import NativeAgentShared
import PersistenceCore
import DeskCore
import MindCore
// Blueprint: | `PersonaFacade.swift` | Checked profile and document publication with independent save/read outcomes; the documents are read from and saved to mind |

@MainActor
@Observable
public final class PersonaFacade {
    public nonisolated let dataRoot: URL
    private nonisolated let owner: PersonaEngine
    public private(set) var profile: PersonalityProfile?
    public private(set) var documents: [PersonaDocSpec] = []
    public private(set) var profileError: String?
    public private(set) var documentsError: String?
    public var displayName: String {
        guard profileError == nil, let profile else { return "" }
        return NativeAgentIdentity.displayName(profile.name)
    }
    @ObservationIgnored private let profileRead = LatestRead()
    @ObservationIgnored private let documentsRead = LatestRead()
    @ObservationIgnored private var settingsFeed: SettingsFeedProjection?

    public func bindSettingsFeed(_ feed: SettingsFeedProjection) {
        settingsFeed = feed
        publishSettings()
    }

    private func publishSettings() {
        settingsFeed?.updatePersona(profile: profile, documents: documents, profileIssue: profileError, documentsIssue: documentsError)
    }

    public nonisolated init(dataRoot: URL, isolated: Bool) {
        self.dataRoot = dataRoot
        self.owner = PersonaEngine(root: isolated ? PersonaRootResolver.resolveIsolated(dataRoot: dataRoot)
            : PersistenceCore.defaultPersonaRoot(dataRoot: dataRoot), dataRoot: dataRoot)
    }

    @discardableResult
    public func loadProfile() async throws -> PersonalityProfile {
        let result: Result<PersonalityProfile, Error> = await profileRead.read({
            do { return .success(try await PersonaEngine.readPersonality(dataRoot: dataRoot)) }
            catch { return .failure(error) }
        }, publish: { result in
            switch result {
            case .success(let next): profile = next; profileError = nil
            case .failure(let error): profileError = error.localizedDescription
            }
            publishSettings()
        })
        return try result.get()
    }

    @discardableResult
    public func loadDocuments() async throws -> [PersonaDocSpec] {
        let result: Result<[PersonaDocSpec], Error> = await documentsRead.read({
            do { return .success(try await readDocuments()) }
            catch { return .failure(error) }
        }, publish: { result in
            switch result {
            case .success(let next): documents = next; documentsError = nil
            case .failure(let error): documentsError = UserFacingError.cause(error, action: "load the personality docs")
            }
            publishSettings()
        })
        return try result.get()
    }

    public func saveName(_ name: String) async throws -> PersonalityProfile {
        let saved = try await owner.saveName(name)
        profileRead.write { profile = saved; profileError = nil; publishSettings() }
        return saved
    }

    public func saveUserName(_ name: String) async throws {
        let saved = try await owner.saveUserName(name)
        profileRead.write { profile = saved; profileError = nil; publishSettings() }
    }

    public func saveDocument(id: String, content: String, appending: Bool, expectedContent: String? = nil) async throws -> PersonaDocSpec {
        let saved = try await writeDocument(id: id, content: content, appending: appending, expectedContent: expectedContent)
        documentsRead.write {
            if let index = documents.firstIndex(where: { $0.id == saved.id }) {
                documents[index] = saved
            } else {
                documents.append(saved)
            }
            publishSettings()
        }
        return saved
    }

    @concurrent nonisolated private func readDocuments() async throws -> [PersonaDocSpec] {
        let storage = try await MemoryStore.selfStorage(dataRoot: dataRoot)
        var documents: [PersonaDocSpec] = []
        for spec in PersonaEngine.personalityDocSpecsFixed {
            if spec.id == "USER" {
                let recall = try MemoryPolicyGate.crossSessionRecallEnabled(dataRoot: dataRoot)
                let picture = try await storage.userPromptCore(surface: "chat", includePins: recall)
                documents.append(PersonaDocSpec(id: spec.id, title: spec.title, content: picture.page, updatedAt: nil,
                                                passages: try await storage.selfPassages(document: spec.id)))
                continue
            }
            let changedAt = try await storage.selfChangedAt(document: spec.id, persona: SelfInMind.canonical)
            guard let content = try await storage.selfText(document: spec.id, persona: SelfInMind.canonical) else {
                throw PersonaEngineError.missingRequiredDocument(document: spec.id)
            }
            documents.append(PersonaDocSpec(id: spec.id, title: spec.title, content: content, updatedAt: changedAt,
                                            passages: try await storage.selfPassages(document: spec.id)))
        }
        return documents
    }

    @concurrent nonisolated private func writeDocument(id: String, content: String, appending: Bool, expectedContent: String?) async throws -> PersonaDocSpec {
        let docId = id.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        if docId == "USER" {
            throw PersonaWriteError.invalidInput(PersonaEngine.memoryOwnedUserDocMessage)
        }
        guard let spec = PersonaEngine.personalityDocSpecsFixed.first(where: { $0.id == docId }) else {
            throw PersonaWriteError.unknownDocument(docId)
        }
        let storage = try await MemoryStore.selfStorage(dataRoot: dataRoot)
        let change = try await storage.changeSelf(document: docId, by: .user, reason: "persona_document_saved") { current in
            guard let current else { throw PersonaEngineError.underlying("\(docId) is not held in mind; nothing was saved.") }
            if let expectedContent, current != expectedContent {
                throw WireFailure(code: "persona_document_conflict",
                    message: "This document changed after editing began. Compare your draft with the saved version before saving again.",
                    cause: "The saved \(docId) differs from the editor's baseline.", effects: .none)
            }
            let next = appending ? current + content : content
            guard !appending || next.unicodeScalars.count <= 30_000 else {
                throw PersonaWriteError.invalidInput(
                    "The combined document exceeds 30,000 code points. Nothing was appended; shorten the draft or edit the document explicitly.")
            }
            return next
        }
        if change.changed { await owner.recordPersonaDocumentSaved(docId: docId) }
        let changedAt: String?
        let readback: String?
        let passages: [PersonaDocSpec.Passage]
        do {
            changedAt = try await storage.selfChangedAt(document: docId, persona: SelfInMind.canonical)
            readback = try await storage.selfText(document: docId, persona: SelfInMind.canonical)
            passages = try await storage.selfPassages(document: docId)
        } catch {
            throw PersonaWriteError.ioFailure(
                "\(docId) was saved, but its readback is unavailable. Read the saved document before repeating an edit. "
                    + error.localizedDescription)
        }
        guard let saved = readback else { throw PersonaEngineError.underlying("\(docId) was saved but is no longer held in mind.") }
        return PersonaDocSpec(id: spec.id, title: spec.title, content: saved, updatedAt: changedAt, passages: passages)
    }
}
