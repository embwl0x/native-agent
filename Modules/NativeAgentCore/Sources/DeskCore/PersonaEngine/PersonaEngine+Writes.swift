import Foundation
import NativeAgentShared
import NativeAgentCore
import PersistenceCore
import SenseCore
// Blueprint: | `PersonaEngine+Writes.swift` | Write checked genesis, profiles and persona documents under their locks |


extension PersonaEngine {

    private static let personaDocuments: [
        (id: String, title: String, filename: String, onboardingOrder: Int, sinceVersion: Int, seed: @Sendable (PersonaTemplates.Docs) -> String)
    ] = [
        ("SOUL",   "Soul",             "SOUL.md",   0, 1, { $0.soul }),
        ("VOICE",  "Voice",            "VOICE.md",  1, 1, { $0.voice }),
        ("GROWTH", "Growth",           "GROWTH.md", 3, 1, { $0.growth }),
        ("USER",   "About you",        "USER.md",   2, 1, { $0.user }),
        ("AGENTS", "Operating Manual", "AGENTS.md", 4, 1, { $0.agents }),
    ]

    package static let personalityDocSpecsFixed = personaDocuments.map { (id: $0.id, title: $0.title, filename: $0.filename) }

    package static let onboardingPersonaDocuments = personaDocuments.sorted { $0.onboardingOrder < $1.onboardingOrder }
        .map { (role: $0.id.lowercased(), filename: $0.filename, sinceVersion: $0.sinceVersion, seed: $0.seed) }

    package static func operatingManualGenesis(name: String) -> String {
        "# \(name) Operating Manual\n"
    }

    package static func personaDocumentIsMissing(at path: URL) throws -> Bool {
        do {
            _ = try FileManager.default.attributesOfItem(atPath: path.path)
            return false
        } catch let error as CocoaError where error.isFileAbsent {
            return true
        } catch {
            throw PersonaEngineError.rootUnreadable(
                reason: "cannot inspect \(path.path): \(error.localizedDescription). Restore access to this document; it has not been replaced.")
        }
    }

    @discardableResult
    public func createMissingRequiredDocument(id: String) async throws -> Bool {
        guard let spec = Self.personaDocuments.first(where: { $0.id == id }) else {
            throw PersonaWriteError.unknownDocument(id)
        }
        let repairDataRoot = dataRootURL
        let completionLock = repairDataRoot.appendingPathComponent(NativeAgentPublicSafety.completionIntentPath)
        let path = personaRoot.appendingPathComponent(spec.filename)
        guard try Self.personaDocumentIsMissing(at: path) else { return false }
        return try await DurableFiles.withFileLock(completionLock) { [self] in
            try await DurableFiles.withFileLock(path) { [self] in
                guard try Self.personaDocumentIsMissing(at: path) else { return false }
                guard try NativeAgentPublicSafety.checkedOnboardingCompletion(dataRoot: repairDataRoot) else { return false }
                let profile = try PersonaCompiler.compileProfile(dataRoot: repairDataRoot)
                let userName: String?
                if id == "USER", let saved = profile.extras["userName"], saved != .null {
                    guard let text = saved.stringValue else {
                        throw PersonaWriteError.invalidInput(
                            "USER.md genesis cannot read memory/profile.json.userName as text. Repair that field before creating the document.")
                    }
                    userName = text
                } else { userName = nil }
                let docs = try PersonaTemplates.generate(name: profile.name,
                    personaType: profile.personaKind, userName: userName)
                let content = spec.seed(docs)
                try Self.atomicWriteText(content, to: path)
                await self.publishDerivedPersonaChange(path, reason: "persona_required_document_created")
                do {
                    guard try Self.readPersonaDocument(at: path) == content else {
                        throw PersonaWriteError.ioFailure("created document does not match its committed seed")
                    }
                } catch {
                    throw PersonaWriteError.ioFailure(
                        """
                            \(spec.filename) was created at \(path.path), but verification failed: \(error.localizedDescription). Preserve and inspect the \
                            saved bytes before another repair.
                            """)
                }
                return true
            }
        }
    }


    public func savePersonality(body: [String: JSONValue]) async throws -> CompiledPersonalityProfile {
        let editable: Set<String> = ["name", "personaKind", "traits"]
        guard Set(body.keys).isSubset(of: editable) else {
            throw PersonaWriteError.invalidInput(
                "Profile updates accept name, personaKind and traits only. Edit instructions through the canonical personality documents.")
        }
        if let supplied = body["name"] {
            guard case .string(let name) = supplied else {
                throw PersonaWriteError.invalidInput("The agent's name must be text.")
            }
            if let message = NativeAgentIdentity.nameValidationMessage(name) {
                throw PersonaWriteError.invalidInput(message)
            }
        }
        return try await updateProfile(body)
    }

    private func updateProfile(_ body: [String: JSONValue], preservingFields: Bool = false) async throws -> CompiledPersonalityProfile {
        let profileURL = dataRootURL
            .appendingPathComponent("memory", isDirectory: true)
            .appendingPathComponent("profile.json")

        return try await DurableFiles.withFileLock(profileURL) {
            let existingRaw: [String: Any]
            do {
                let data = try Data(contentsOf: profileURL)
                guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                    throw PersonaWriteError.ioFailure(
                        "Cannot update profile.json because its top-level value is not an object."
                    )
                }
                existingRaw = object
            } catch {
                throw PersonaWriteError.ioFailure(
                    "Cannot update unreadable profile.json: \(error.localizedDescription)"
                )
            }
            let existing = try PersonaCompiler.decodeProfile(raw: existingRaw)
            var merged = preservingFields ? existingRaw : Self.profileToRawDict(existing)

            if let newUserName = body["userName"]?.stringValue, existingRaw["userName"] as? String != newUserName {
                OwnerAttentionPolicy.preserveWaitingName(in: &merged)
            }
            for (key, value) in body {
                merged[key] = value.foundationObject
            }
            if try PersonaCompiler.decodeProfile(raw: merged) == existing { return existing }
            merged["updatedAt"] = NativeTimestampFormat.fractionalZulu(Date())

            let normalized = try PersonaCompiler.decodeProfile(raw: merged)

            let text: String
            if preservingFields {
                let data = try JSONSerialization.data(withJSONObject: merged, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
                text = String(decoding: data, as: UTF8.self)
            } else {
                text = try JSONValue.object(Self.profileFields(normalized)).serialize(pretty: true)
            }
            try Self.atomicWriteText(text, to: profileURL)
            await self.publishDerivedPersonaChange(profileURL, reason: "persona_profile_saved")

            return normalized
        }
    }

    package static func onboardingProfileUpdate(
        profilePath: URL,
        agentName: String,
        personaType: String,
        userName: String
    ) throws -> (content: String, baseSHA256: String?) {
        var raw: [String: Any] = [:]
        var baseSHA256: String?
        let existingData: Data?
        do { existingData = try Data(contentsOf: profilePath) }
        catch CocoaError.fileReadNoSuchFile { existingData = nil }
        catch { throw PersonaWriteError.ioFailure("read existing profile.json failed: \(error.localizedDescription)") }
        if let data = existingData {
            baseSHA256 = SHA256Hex.of(data)
            let decoded: Any
            do {
                decoded = try JSONSerialization.jsonObject(with: data)
            } catch {
                throw PersonaWriteError.ioFailure("existing profile.json is malformed; preserving original bytes")
            }
            guard let object = decoded as? [String: Any] else {
                throw PersonaWriteError.ioFailure("existing profile.json is not an object; preserving original bytes")
            }
            raw = object
        }
        let newKind: String
        switch personaType {
        case "female": newKind = "Female"
        case "male": newKind = "Male"
        case "ai": newKind = "AI"
        default: throw PersonaWriteError.invalidInput("Unknown persona type: \(personaType)")
        }
        let current: CompiledPersonalityProfile
        if baseSHA256 == nil { current = .genesis(name: agentName, personaKind: newKind) }
        else { current = try PersonaCompiler.decodeProfile(raw: raw) }

        var merged = PersonaEngine.profileToRawDict(current)
        merged["name"] = agentName
        merged["personaKind"] = newKind
        merged["updatedAt"] = NativeTimestampFormat.fractionalZulu(Date())
        let renormalized = try PersonaCompiler.decodeProfile(raw: merged)
        var finalDict = PersonaEngine.profileToRawDict(renormalized)
        finalDict["userName"] = try checkedUserName(userName)

        let json = JSONValue(fromFoundation: finalDict)
        let bytes = try json.serializedData(pretty: false)
        let text = String(decoding: bytes, as: UTF8.self)
        return (content: text, baseSHA256: baseSHA256)
    }


    public func savePersonalityDoc(id: String, content: String, appending: Bool = false,
                                   expectedContent: String? = nil) async throws -> PersonaDocSpec {
        let docId = id.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()

        if docId == "USER" {
            throw PersonaWriteError.invalidInput(Self.memoryOwnedUserDocMessage)
        }

        guard let spec = Self.personalityDocSpecsFixed.first(where: { $0.id == docId }) else {
            throw PersonaWriteError.unknownDocument(docId)
        }
        let path = personaRoot.appendingPathComponent(spec.filename)
        let activityPath = activityEventsPath
        let activityDataRoot = dataRootURL

        let result: PersonaDocSpec = try await DurableFiles.withFileLock(path) { [self] in
            let existing = try Self.readPersonaDocumentForMutation(at: path)
            if let expectedContent, existing.text != expectedContent {
                throw WireFailure(code: "persona_document_conflict",
                    message: "This document changed after editing began. Compare your draft with the saved version before saving again.",
                    cause: "The saved \(docId).md differs from the editor's baseline.", effects: .none)
            }
            let nextContent = appending ? existing.text + content : content
            guard !appending || nextContent.unicodeScalars.count <= 30_000 else {
                throw PersonaWriteError.invalidInput(
                    "The combined document exceeds 30,000 code points. Nothing was appended; shorten the draft or edit the document explicitly.")
            }
            if nextContent == existing.text {
                let values = try path.resourceValues(forKeys: [.contentModificationDateKey])
                return PersonaDocSpec(id: spec.id, title: spec.title, filename: spec.filename, path: path.path,
                    content: existing.text, updatedAt: values.contentModificationDate.map { NativeTimestampFormat.fractionalZulu($0) })
            }
            try DurableFiles.writeDataAtomicDurable(
                existing.data,
                to: path.appendingPathExtension("bak")
            )
            try Self.atomicWriteText(nextContent, to: path)

            await self.publishDerivedPersonaChange(path, reason: "persona_document_saved")

            let activityFailure: String? = await settle {
                do {
                    try await self.recordPersonaDocActivity(docId: docId)
                    await RepairOwed.settle(activityDataRoot, operation: "persona.document_activity",
                        evidence: .init(source: "persona", id: docId)).value
                } catch let activityError {
                    let failure = "\(docId).md was saved, but its activity recording failed: \(activityError.localizedDescription)"
                    do {
                        try await RepairOwed.oweChecked(activityDataRoot, id: "persona-activity:" + docId, kind: .act,
                            evidence: [.init(source: "persona", id: docId)],
                            operation: "persona.document_activity", owner: activityPath.path, words: failure)
                    } catch {
                        return "\(failure) Its repair debt could not be recorded either: \(error.localizedDescription)"
                    }
                }
                return nil
            }

            let reread: String
            let mtime: Date
            do {
                reread = try Self.readPersonaDocument(at: path)
                guard let date = try path.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate else {
                    throw PersonaWriteError.ioFailure("The saved document has no readable modification time.")
                }
                mtime = date
            } catch {
                throw PersonaWriteError.ioFailure(
                    """
                        \(docId).md was saved, but its readback is unavailable. Read the saved document before repeating an edit; repair access to \
                        \(path.path). \(error.localizedDescription)
                        """ + (activityFailure.map { " " + $0 } ?? ""))
            }
            if let activityFailure { throw PersonaWriteError.ioFailure(activityFailure) }
            return PersonaDocSpec(
                id: spec.id,
                title: spec.title,
                filename: spec.filename,
                path: path.path,
                content: reread,
                updatedAt: NativeTimestampFormat.fractionalZulu(mtime)
            )
        }

        return result
    }


    var activityEventsPath: URL {
        DurableFiles.activityEventsPath(dataRoot: dataRootURL)
    }

    func recordPersonaDocActivity(docId: String) async throws {
        let event = DurableFiles.activityEvent(
            id: UUID().uuidString.lowercased(),
            kind: "memory",
            title: "\(docId).md updated",
            detail: "Personality document saved",
            status: "ok",
            executionId: nil,
            payload: .object([:]),
            createdAt: NativeTimestampFormat.flooredOptionalMicrosecondUTCOffset(Date())
        )
        try await DurableFiles.appendActivityEvent(
            event, to: activityEventsPath, logLabel: "PersonaEngine"
        )
    }


    package static func profileToRawDict(_ p: CompiledPersonalityProfile) -> [String: Any] {
        profileFields(p).mapValues { $0.foundationObject }
    }

    static func profileFields(_ p: CompiledPersonalityProfile) -> [String: JSONValue] {
        let traits: JSONValue = .object([
            "warmth": .double(p.traits.warmth),
            "directness": .double(p.traits.directness),
            "humor": .double(p.traits.humor),
            "proactivity": .double(p.traits.proactivity),
            "rigor": .double(p.traits.rigor),
            "autonomy": .double(p.traits.autonomy),
            "creativity": .double(p.traits.creativity),
            "brevity": .double(p.traits.brevity),
        ])
        var obj: [String: JSONValue] = [
            "schemaVersion": .int(Int64(p.schemaVersion)),
            "personaEngineVersion": .string(p.personaEngineVersion),
            "name": .string(p.name),
            "personaKind": .string(p.personaKind),
            "traits": traits,
            "updatedAt": .string(p.updatedAt),
        ]
        for (key, value) in p.extras where obj[key] == nil {
            obj[key] = value
        }
        return obj
    }

    package static func atomicWriteText(_ content: String, to path: URL) throws {
        do {
            try DurableFiles.writeDataAtomicDurable(Data(content.utf8), to: path)
        } catch PersistenceCoreError.ioFailure(let detail) {
            throw PersonaWriteError.ioFailure(detail)
        }
    }
}


extension PersonaEngine {
    public func saveName(_ rawName: String) async throws -> PersonalityProfile {
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        return try await savePersonality(body: ["name": .string(name)]).sharedProfile
    }

    package static func checkedUserName(_ rawName: String) throws -> String {
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else {
            throw PersonaWriteError.invalidInput("Enter your name before saving.")
        }
        guard name.count <= 80 else {
            throw PersonaWriteError.invalidInput("Use at most 80 characters for your name.")
        }
        guard !name.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
            throw PersonaWriteError.invalidInput("Use a name without control characters.")
        }
        return name
    }

    public func saveUserName(_ rawName: String) async throws -> PersonalityProfile {
        let name = try Self.checkedUserName(rawName)
        return try await updateProfile(["userName": .string(name)], preservingFields: true).sharedProfile
    }
}
