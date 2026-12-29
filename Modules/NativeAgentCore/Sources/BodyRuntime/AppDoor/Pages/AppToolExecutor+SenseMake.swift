import SenseCore
import MindCore
import MacNerves
import CryptoKit
import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import DeskCore
// Blueprint: | `AppToolExecutor+SenseMake.swift` | `AppToolExecutor`; Author captured material under owner-off authority |

extension AppToolExecutor {
    @MainActor
    func runSenseLifecycle(input: [String: JSONValue], turn: Turn) async throws -> JSONValue {
        guard let registry = SensesHub.shared.registry,
              let id = input["sense_id"]?.scalarText, let verb = input["verb"]?.scalarText else {
            return Self.failure("sense_unavailable", "Read Senses for the sense's current identity.")
        }
        let records = try await registry.allChecked()
        guard let current = records.first(where: { $0.id == id }) else {
            let matches = AppActions.matchingSenses(id, records: records)
            return Self.failure("sense_unavailable", "No sense has id \(id). " + (matches.isEmpty
                ? "Read Senses for the sense's current identity."
                : "Matching sense ids: \(matches.map(\.id).joined(separator: ", ")). Call sense.versions with one of these sense_id values."),
                extra: ["matches": .array(matches.map { .object(["sense_id": .string($0.id), "corner": .string($0.corner.key),
                    "next_call": .object(["action": .string("sense.versions"), "args": .object(["sense_id": .string($0.id)])])]) })])
        }
        if verb == "versions" {
            return try await registry.lifecycleRead(id: id).answer(status: "ok")
        }
        if verb == "quarantine", Int(JSONValue.trimmedScalarTextOrEmpty(input["version"])) != current.version {
            return Self.doorRefusal("stale_version", "Sense \(id) changed; the requested version is stale.",
                remedy: "read_version", "Read this sense's retained versions and use the exact current version.",
                next: ["action": .string("sense.versions"), "args": .object(["sense_id": .string(id)])],
                extra: ["sense_id": .string(id), "version": .int(Int64(current.version))])
        }
        let preview = input["preview"] == .bool(true)
        if preview, verb == "restore" {
            let fullMac = await Self.freshQuietPosture(dataRoot: registry.root.deletingLastPathComponent())?.name == Self.fullMacModeName
            do { try CapabilityLifecycle.requireKeep(ownerAuthorized: fullMac) }
            catch { return Self.failure("owners_call", error.localizedDescription) }
        }
        let record: SenseRecord
        switch verb {
        case "drop":
            do { record = try await registry.drop(id: id, version: current.version, preview: preview, turn: turn) }
            catch let refusal as SenseFailure where refusal.code == "owners_call" { return Self.failure(refusal.code, refusal.message) }
        case "quarantine": record = try await registry.setStatus(id: id, version: current.version, status: .off, preview: preview, turn: turn)
        case "restore":
            do {
                record = try await registry.setStatus(id: id, version: current.version, status: .on, preview: preview, turn: turn)
            } catch let refusal as SenseFailure where refusal.code == "owners_call" {
                return Self.failure(refusal.code, refusal.message)
            } catch let refusal as NSError where refusal.domain == "CapabilityLifecycle" {
                return Self.failure("owners_call", refusal.localizedDescription)
            }
        default: return Self.failure("invalid_args", "Unknown sense lifecycle action.")
        }
        guard preview else {
            return try SenseEntry(record, detail: verb == "drop" ? "\(id)'s ability files and run statistics were deleted." : nil)
                .answer(status: "ok", ["effects": .string("occurred")])
        }
        if verb == "drop" {
            return .object(["status": .string("would"), "effects": .string("none"),
                            "detail": .string("Would delete \(id)'s ability files and run statistics.")])
        }
        return .object(["status": .string("would"), "effects": .string("none"), "would_status": .string(record.status.rawValue),
                        "detail": .string("Would \(verb) \(id); its status is \(record.status.rawValue).")])
    }

    @MainActor
    func runSenseMake(input: [String: JSONValue], turn: Turn, execution: AppActionExecution) async -> JSONValue {
        let started = ContinuousClock.now
        var timing: [String: JSONValue] = [:]
        let result = await makeSense(input: input, timing: &timing, turn: turn, execution: execution)
        timing["total_ms"] = .double(Self.senseMilliseconds(since: started))
        var receipt = result.objectValue ?? [:]
        receipt["timing"] = .object(timing)
        return .object(receipt)
    }

    private static func senseMilliseconds(since start: ContinuousClock.Instant) -> Double {
        let elapsed = start.duration(to: .now).components
        return Double(elapsed.seconds) * 1_000 + Double(elapsed.attoseconds) / 1e15
    }

    private static let senseMakingScope = """
        A sense is for a Mac app, a live Chrome site, or a foreign file format (including binary) whose read captures material. Plain text uses files.read; a \
        web page is read with read_page (app web.read). Folder watches are not sense.make corners.
        """

    @MainActor
    private func makeSense(input: [String: JSONValue], timing: inout [String: JSONValue], turn: Turn, execution: AppActionExecution) async -> JSONValue {
        guard let registry = SensesHub.shared.registry, let runner = SensesHub.shared.runner else {
            return Self.failure("senses_unavailable", "Senses are not running.")
        }
        let kit = Bundle.main.resourceURL?.appendingPathComponent("Senses").path ?? "NativeAgent.app/Contents/Resources/Senses"
        let showMaterial = input["show"]?.scalarText == "material"
        let code = input["code"]?.scalarText ?? ""
        let scope = turn.verifiedSessionID ?? ""
        if input["trial_id"] != nil || input["digest"] != nil {
            return await keepSenseTrial(input, registry: registry, scope: scope, turn: turn, timing: &timing)
        }
        let place = input["place"]?.scalarText.map(SenseDoorViews.placeIdentity)
        let views = SenseDoorViews.shared.latest.filter {
            $0.scope == scope && (place == nil || SenseDoorViews.placeIdentity($0.page.address) == place
                || $0.page.corner.key == place || $0.materialRef.map(SenseDoorViews.placeIdentity) == place)
        }
        guard let view = views.last else {
            if let place, let scheme = URL(string: place)?.scheme, ["https", "http"].contains(scheme.lowercased()) {
                return Self.failure("no_material", """
                    A web page is read with read_page; a sense is for a Mac app, a live Chrome site, or a foreign file format. Plain text uses files.read. \
                    Read a live Chrome site with chrome.snapshot before making its sense.
                    """)
            }
            return Self.failure("no_place", Self.senseMakingScope + """
                 Read the place first in this conversation with mac.look, chrome.snapshot or files.read, then make its sense; files.list does not capture \
                sense material.
                """)
        }
        if !showMaterial, let refusal = view.growthRefusal {
            return ChatToolOutcome.failure(error: AutonomyGateError.toolDenied(reason: refusal), tool: "app")
        }
        let corner = view.page.corner
        let keep = input["keep"] == .bool(true)
        guard let material = view.capturedMaterial else {
            let alternative: String = if case .fileKind = corner { "Plain text is read with files.read; " }
                else { "A web page is read with read_page; " }
            return Self.failure("no_material", alternative + """
                a sense is for a Mac app, a live Chrome site, or a foreign file format (including binary). This read captured no material. Plain text uses \
                files.read; web pages use read_page (app web.read); live Chrome sites use chrome.snapshot before sense.make.
                """)
        }
        switch corner {
        case .app, .site, .fileKind: break
        case .stream, .need: return Self.failure("unsupported_corner", Self.senseMakingScope)
        }
        if showMaterial {
            return Self.senseMaterial(material, corner: corner, kit: kit)
        }
        guard !code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return Self.failure("invalid_args", Self.senseMakingScope + """
                 code is the complete sense.js: define read(request) and publish a page from sense.source.read(). show:\"material\" returns the captured \
                material.
                """,
                                extra: ["kit": .string(kit)])
        }
        var identity: [String: JSONValue] = ["place": .string(view.page.address)]
        var publicationEffects = ToolFailureError.Effects.none
        do {
            let existing = try await registry.allChecked().first { $0.corner == corner && $0.origin != .builtIn && $0.language == .javascript }
            let id: String
            if let existing { id = existing.id } else { id = Self.placeID(corner) }
            identity["sense_id"] = .string(id)
            var record = SenseRecord(id: id, corner: corner, status: .draft, language: .javascript,
                                     mode: .onCall, origin: .grown, entry: "sense.js", createdAt: Date())
            if let apps = input["apps"] {
                guard case .array(let values) = apps, values.allSatisfy({ $0.scalarText != nil }) else {
                    return Self.failure("invalid_args", "apps declares a list of bundle ids for read-only app reach.")
                }
                record.reach.apps = values.compactMap { $0.scalarText }
            }
            let part = try AbilityStore.partHeader(input.merging(["reach": try .fromEncodable(record.reach)]) { first, _ in first })
            let wakes = JSONValue.stringArray(part["wake"])
            do { _ = try Parts.checkedWakes(wakes) }
            catch { return Self.failure("invalid_wake", error.localizedDescription + " Nothing was saved.") }
            guard let declaredReach = part["reach"] else {
                return Self.failure("invalid_reach", "The part header has no reach declaration; nothing was staged.")
            }
            record.reach = try JSONDecoder().decode(SenseReach.self, from: declaredReach.serializedData(pretty: false))
            record.grownBecause = input["why"]?.scalarText ?? "the agent made it in its turn"
            guard !scope.isEmpty else { return Self.failure("no_conversation", "Run sense.make in a chat conversation to retain this trial.") }
            let validateStarted = ContinuousClock.now
            let candidate = try await registry.candidate(record, codeFiles: ["sense.js": Data(code.utf8)], scope: scope, header: part, turn: turn)
            timing["validate_ms"] = .double(Self.senseMilliseconds(since: validateStarted))
            identity["digest"] = .string(candidate.digest)
            record = try FileSenseRegistry.record(candidate)
            identity["version"] = .int(Int64(record.version))
            let runStarted = ContinuousClock.now
            let outcome = await runner.run(record, request: .read(address: view.page.address),
                                           source: CapturedSenseSource(corner: corner, material: material, place: view.page.address), operation: execution.senseOperation(turn: turn))
            timing["run_ms"] = .double(Self.senseMilliseconds(since: runStarted))
            guard case .page(let page, let provenance) = outcome else {
                let error: SenseFailure = if case .failed(let failure) = outcome { failure }
                    else { SenseFailure(code: "sense_no_page", message: "read() returned no page.") }
                var failure = ChatToolOutcome.failure(error: error, tool: "app", effects: .unknown).objectValue ?? [:]
                do { try registry.programs.discard(candidate, turn: turn) }
                catch { failure["candidate_retention_failure"] = ChatToolOutcome.failure(error: error, tool: "app", effects: .unknown) }
                failure["sense_id"] = .string(id); failure["version"] = .int(Int64(record.version))
                failure["digest"] = .string(candidate.digest); failure["place"] = .string(view.page.address); failure["kit"] = .string(kit)
                if error.remedy == nil {
                    let read = JSONValue.object(["tool": .string("app"), "input": .object(["action": .string("sense.make"),
                        "args": .object(["place": .string(view.page.address), "show": .string("material")])])])
                    failure["remedy"] = error.code == "cancelled"
                        ? .object(["kind": .string("inspect"), "next_call": read,
                            "instruction": .string("The trial stopped. Read the captured material before starting a new trial.")])
                        : Repair.remedy(owner: "sense \(id) version \(candidate.digest)", nextCall: read, tap: nil,
                            instruction: "Read this place's captured material, revise sense.js and run a new sense.make trial. This candidate did not produce a page.")
                }
                return .object(failure)
            }
            let shown = SenseDoor.render(page, provenance: provenance, readContent: execution.invocation.readContent)
            let proofStarted = ContinuousClock.now
            let key = try await ManifestSigner(dataRoot: registry.root.deletingLastPathComponent()).loadOrCreateSigningKey()
            do {
                _ = try registry.programs.bind(candidate, receipts: [.object(["status": .string("ok"), "page": try .fromEncodable(page)])],
                    key: key, captured: .array([.object(["input": .object(["address": .string(view.page.address)]), "expected": try .fromEncodable(page)])]),
                        turn: turn)
            } catch let bindingError {
                do { try registry.programs.discard(candidate, turn: turn) }
                catch { identity["candidate_retention_failure"] = ChatToolOutcome.failure(error: error, tool: "app", effects: .unknown) }
                throw bindingError
            }
            timing["proof_ms"] = .double(Self.senseMilliseconds(since: proofStarted))
            guard keep else {
                return try SenseMade(place: corner.key, page: shown, trialId: id, digest: candidate.digest, trialRetention: """
                    Available in this conversation until another candidate for this sense replaces it or its selected version changes.
                    """, nextCall: DoorCall("sense.make", ["trial_id": .string(id), "digest": .string(candidate.digest), "keep": .bool(true)]))
                    .answer(status: "tried")
            }
            let writeStarted = ContinuousClock.now
            publicationEffects = .partial
            let (published, keptPage) = try await registry.keep(candidate, key: key, scope: scope, turn: turn)
            timing["write_ms"] = .double(Self.senseMilliseconds(since: writeStarted))
            SenseDoorViews.shared.forget(corner: corner, scope: scope)
            var made = SenseMade(place: corner.key, page: keptPage, senseId: published.id, version: published.version)
            made.scheduled(await Parts.scheduleReceipt(published.id, wakes, in: [:], dataRoot: registry.root.deletingLastPathComponent()))
            return try made.answer(status: "kept")
        } catch let error as NSError where error.domain == "CapabilityLifecycle" {
            identity["effects"] = .string(publicationEffects.rawValue)
            return Self.failure("owners_call", error.localizedDescription, extra: identity)
        } catch {
            var failure = Self.ownedFailure(error, code: "sense_make_failed", owner: "sense at \(view.page.address)",
                instruction: "Read the captured material and the reported cause before revising this sense; its saved state is unverified.",
                next: ["action": .string("sense.make"), "args": .object(["place": .string(view.page.address), "show": .string("material")])], effects: .unknown)
                    .objectValue ?? [:]
            failure.merge(identity) { _, identity in identity }
            return .object(failure)
        }
    }

    @MainActor
    private func keepSenseTrial(_ input: [String: JSONValue], registry: FileSenseRegistry, scope: String, turn: Turn,
                                timing: inout [String: JSONValue]) async -> JSONValue {
        guard let trial = input["trial_id"]?.scalarText, let digest = input["digest"]?.scalarText,
              input["keep"] == .bool(true), !scope.isEmpty,
              (["code", "place", "why", "show", "apps"] + Array(AbilityStore.partKeys)).allSatisfy({ input[$0] == nil || input[$0] == .null }) else {
            return Self.failure("invalid_args", """
                Keep with trial_id, digest and keep:true in the conversation that tried it. Omit code, place, why, show, apps and ability headers; use a \
                new trial to revise the candidate.
                """)
        }
        do {
            let started = ContinuousClock.now
            let candidate = try registry.programs.load(id: trial, digest: digest)
            let wakes = JSONValue.stringArray(candidate.manifest.objectValue?["wake"])
            _ = try Parts.checkedWakes(wakes)
            let key = try await ManifestSigner(dataRoot: registry.root.deletingLastPathComponent()).loadOrCreateSigningKey()
            let (published, page) = try await registry.keep(candidate, key: key, scope: scope, turn: turn)
            timing["write_ms"] = .double(Self.senseMilliseconds(since: started))
            SenseDoorViews.shared.forget(corner: published.corner, scope: scope)
            var made = SenseMade(place: published.corner.key, page: page, senseId: published.id, version: published.version,
                                 trialId: trial, digest: digest)
            made.scheduled(await Parts.scheduleReceipt(published.id, wakes, in: [:], dataRoot: registry.root.deletingLastPathComponent()))
            return try made.answer(status: "kept")
        } catch let error as NSError where error.domain == "CapabilityLifecycle" {
            return Self.failure("owners_call", error.localizedDescription,
                extra: ["sense_id": .string(trial), "digest": .string(digest)])
        } catch {
            var failure = Self.ownedFailure(error, code: "trial_unavailable", owner: "sense \(trial) version \(digest)",
                instruction: "Read this sense's retained versions before revising it; keeping this trial was not verified.",
                next: ["action": .string("sense.versions"), "args": .object(["sense_id": .string(trial)])], effects: .unknown).objectValue ?? [:]
            failure["sense_id"] = .string(trial); failure["digest"] = .string(digest)
            return .object(failure)
        }
    }

    private static func senseMaterial(_ material: SenseMaterial, corner: SenseCorner, kit: String) -> JSONValue {
        let shape: JSONValue = switch material {
        case .accessibility(let tree): .object(["kind": .string("accessibility"), "tree": tree])
        case .file(let path, let bytes, _): .object(["kind": .string("file"), "path": .string(path), "bytes": .int(Int64(bytes)),
                                                  "data": .string("base64 file bytes, given to the sense at runtime")])
        case .pageSnapshot(let snapshot): .object(["kind": .string("page"), "snapshot": snapshot])
        case .text(let text): .object(["kind": .string("text"), "text": .string(text)])
        }
        do { return try SenseMade(place: corner.key, material: shape, kit: kit).answer(status: "material") }
        catch { return ChatToolOutcome.failure(error: error, tool: "app", effects: ToolFailureError.Effects.none) }
    }

    private static func placeID(_ corner: SenseCorner) -> String {
        var slug = String(corner.key.lowercased().map { $0.isASCII && ($0.isLetter || $0.isNumber) ? $0 : "-" })
        while slug.contains("--") { slug = slug.replacingOccurrences(of: "--", with: "-") }
        slug = String(slug.trimmingCharacters(in: CharacterSet(charactersIn: "-")).prefix(90))
        let tag = SHA256Hex.encode(SHA256.hash(data: Data(corner.key.utf8)).prefix(3))
        return (slug.isEmpty ? "place" : slug) + "-" + tag
    }

    private struct CapturedSenseSource: SenseSourceProvider {
        let corner: SenseCorner
        let material: SenseMaterial
        let place: String
        func material(for corner: SenseCorner, address: String?, operation: SenseReadOperation) async throws -> SenseMaterial {
            guard corner == self.corner else { throw SenseFailure(code: "source_unavailable", message: "That place is outside this sense.") }
            if case .fileKind = corner, case .file(let captured, _, _) = material, let address, address != place,
               let requested = try SenseMaterial.requestedFilePath(address), let identity = SenseMaterial.absoluteFileIdentity(requested),
               identity != (SenseMaterial.absoluteFileIdentity(captured) ?? captured) {
                throw SenseFailure(code: "source_denied", message: """
                    This trial holds material only for \(captured). Read \(requested) with files.read first, then run sense.make on that place.
                    """)
            }
            return material
        }
    }
}
