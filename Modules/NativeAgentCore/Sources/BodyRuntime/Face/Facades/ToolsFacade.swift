import NativeAgentCore
import NativeAgentShared
import MacNerves
import Foundation
import Observation
import MindCore
import SenseCore
import PersistenceCore
import DeskCore
// Blueprint: | `ToolsFacade.swift` | Read and publish tool catalogs, authored tools and action receipts |

@MainActor
@Observable
public final class ToolsFacade {
    @ObservationIgnored private let nativePowerRead = LatestRead()

    @discardableResult
    public func refreshSkills(includingSource: Bool = false) async throws -> [SkillRecord] {
        try InstalledSkillInventory.entries(dataRoot: dataRoot, includingSource: includingSource)
    }
    public var nativeActions: [NativeActionRecord] { NativeActionRoutes.swiftNativeActionRecords() }
    public private(set) var nativeActionReceipts: [NativeActionReceipt] = []
    public private(set) var browserStatus: BrowserRuntimeStatus?
    public private(set) var nativePowerRefresh: PanelRefreshStatus?
    public internal(set) var browserDryRunStartedAt: Date?
    public internal(set) var browserDryRunPreview: BrowserRun?
    public internal(set) var browserDryRunError: String?
    @ObservationIgnored var capabilitiesDidChange: (@MainActor @Sendable () async -> Void)?

    @ObservationIgnored private lazy var catalogRead = LatestRead()
    @ObservationIgnored private lazy var authoredRead = LatestRead()

    public nonisolated let dataRoot: URL
    nonisolated private let rootEngine: @Sendable () throws -> NativeAgentEngine

    public private(set) var catalog: ChatToolCatalogSnapshot?
    public var catalogLoadError: String?
    public private(set) var authored: [ToolRecord] = []

    public func refreshNativePower() async -> [(endpoint: String, label: String, error: Error)] {
        let read = await nativePowerRead.read({
            let receiptRead: (rows: [NativeActionReceipt], malformedRows: Int, blankRows: Int, truncated: Bool, readFailed: Bool,
                failure: String?) = await RuntimeReadouts.tailJSONL(
                path: BrowserClient.defaultClient(dataRoot: dataRoot).nativeActionsReceiptsPath, limit: 50)
            var browser: BrowserRuntimeStatus?
            var failures: [(endpoint: String, label: String, error: Error)] = []
            if let failure = receiptRead.failure {
                failures.append(("native action receipts", "tailJSONL", RuntimeReadError.unreadableFeed(failure)))
            }
            do {
                let reading = try await RuntimeReadouts.getBrowserStatus(dataRoot: dataRoot)
                browser = reading
                if let issue = reading.recoveryIssue {
                    failures.append(("browser status", "getBrowserStatus", RuntimeReadError.unreadableFeed(issue)))
                }
            } catch { failures.append(("browser status", "getBrowserStatus", error)) }
            return (receiptRead.failure == nil ? receiptRead.rows : nil, browser, failures)
        }, publish: { read in
            if let receipts = read.0 { nativeActionReceipts = receipts }
            browserStatus = read.1
            let measured = read.2.isEmpty && read.1.map { $0.status != "unmeasured" } == true
            nativePowerRefresh = PanelRefreshStatus(lastAttemptAt: Date(),
                lastSuccessAt: measured ? Date() : nativePowerRefresh?.lastSuccessAt,
                failedEndpoints: read.2.map { "\($0.endpoint): \($0.error.localizedDescription)" })
        })
        await capabilitiesDidChange?()
        return read.2
    }

    nonisolated init(dataRoot: URL, rootEngine: @escaping @Sendable () throws -> NativeAgentEngine) {
        self.dataRoot = dataRoot
        self.rootEngine = rootEngine
    }
}

extension ToolsFacade {
    public nonisolated func personTap(_ call: PartFace.Call, _ tap: PartFaces.Tap, personEditOf: Int? = nil) async throws -> FaceActOutcome {
        let work = "face:" + tap.page + "/" + tap.row + "/" + tap.action
        let envelope: TurnEnvelope = switch tap.door {
        case "phone": TurnEnvelope(surface: "ios", verifiedUserId: tap.device, commandSignatureVerified: tap.device != nil, workIdentity: work)
        case "telegram": TurnEnvelope(surface: "telegram", verifiedChatId: tap.chat, verifiedUserId: tap.device, workIdentity: work)
        default: .personOnMac(work)
        }
        let input = call.input
        var decided = tap.decided
        var isPersonTap = true
        if tap.door == "telegram" {
            let owner = try TelegramConfig.loadSavedConfiguration(dataRoot: dataRoot, resolveCredential: false)?.ownerUserId
            if owner == nil || tap.device != owner.map(String.init) {
                guard tap.page != "inbox" else {
                    throw PartCallError(code: "not_the_person", message: owner == nil
                        ? "Telegram can’t identify which user may answer cards. Answer this card on the Mac or the phone. Allowing exactly one "
                            + "Telegram account (Connectors › Telegram › allowed user IDs) makes that account the user there. Nothing changed."
                        : "Only the user answers this card. Nothing changed.")
                }
                decided = false
                isPersonTap = false
            }
        }
        let act = decided ? PersonAct(by: .tap(door: tap.door, device: tap.device, chat: tap.chat, page: tap.page, row: tap.row),
            tool: "app", input: input) : nil
        var turn = Turn(dataRoot: dataRoot, session: Happening.stream).with(\.verifiedSessionID, Happening.stream).with(\.personAct, act)
        if isPersonTap { turn.abilityRunSource = .personTap }
        turn[FacePresentationPart.self] = tap.renderer
        turn.personEditOf = personEditOf
        let readOnly = try AppActionBinding.action(input: input, turn: turn)?.read == true
        let reply = try await rootEngine().withPartDoor(envelope: envelope, turn: turn, traced: true) { door in try await door.perform("app", input) }
        let result = ToolResult(reply)
        let fields = reply.objectValue ?? [:]
        let owner = fields["result"]?.objectValue ?? fields
        let words = fields["result"].flatMap(ChatToolOutcome.explanation) ?? ChatToolOutcome.explanation(reply)
        let effects: FaceEffects = switch result.effects {
        case .none?: .none
        case .occurred?, .partial?: .known
        case .unknown?: .unknown
        case nil: readOnly ? .none : (result.outcome == .succeeded && !result.isOpen ? .known : .unknown)
        }
        let failure: WireFailure?
        if result.outcome.isFailure || result.carriesFailureEvidence {
            failure = WireFailure(code: fields["reason"]?.stringValue ?? result.status ?? "failed",
                message: words ?? result.failure ?? call.action + " did not run.", cause: result.failure, effects: effects,
                fields: owner["argument_path"]?.stringValue.map { [$0: words ?? call.action + " did not run."] })
        } else { failure = nil }
        let settlement = try owner["pageSettlement"].map {
            try JSONDecoder().decode(FaceActSettlement.self, from: $0.serializedData(pretty: false))
        }
        return FaceActOutcome(words: failure == nil ? words : nil, failure: failure, effects: effects,
                              accepted: result.outcome == .succeeded && !result.isOpen,
                              committed: settlement?.committed, undo: settlement?.undo)
    }

    @concurrent public nonisolated func face(id: String, input: JSONValue, version: String,
                                            documentRead: Bool = false) async -> PartCallResult<PartFace> {
        let prepared: NativeAgentSecretRedactor.FaceInput
        do { prepared = try await Parts(root: dataRoot).prepareFace(id: id, input: input) }
        catch { return .failure(.init(code: error is CancellationError ? "cancelled" : "input_limit", message: error.localizedDescription)) }
        do {
            return try await rootEngine().withPartDoor(envelope: .native("background:faces")) { door in
                await Parts(root: dataRoot).face(id: id, input: prepared, version: version, invocation: door.invocation, documentRead: documentRead)
            }
        } catch { return .failure(.init(code: "door_unavailable", message: error.localizedDescription)) }
    }

    @concurrent public nonisolated func pageRead(_ call: PartFace.Call, envelope: TurnEnvelope, turn: Turn? = nil) async throws -> JSONValue {
        let reply = try await pageReply(call, envelope: envelope, turn: turn)
        return Self.answer(reply) ?? reply
    }

    @concurrent nonisolated func pageReply(_ call: PartFace.Call, envelope: TurnEnvelope, turn: Turn? = nil) async throws -> JSONValue {
        try await rootEngine().withPartDoor(envelope: envelope, fileAccess: turn?.fileAccess ?? "auto", turn: turn) { door in
            guard try AppActionBinding.action(input: call.input, turn: door.turn)?.read == true else {
                throw PartCallError(code: "not_a_read", message: "\(call.action) does not declare this call read-only; it did not run.")
            }
            return try await door.perform("app", call.input)
        }
    }

    @concurrent nonisolated func pagePreview(_ call: PartFace.Call, envelope: TurnEnvelope) async throws -> JSONValue {
        try await rootEngine().withPartDoor(envelope: envelope, fileAccess: "auto", turn: nil) { door in
            try await door.perform("app", call.input.merging(["preview": .bool(true)]) { $1 })
        }
    }

    nonisolated static func answer(_ reply: JSONValue) -> JSONValue? {
        let result = ToolResult(reply)
        guard result.outcome == .succeeded, result.hasReadEvidence(completeOnly: true), !result.isOpen,
              let value = reply.objectValue?["result"] else { return nil }
        return value
    }

    @concurrent nonisolated func paneFace(id: String, source: String, input: NativeAgentSecretRedactor.FaceInput) async -> PartCallResult<JSONValue> {
        do {
            return try await rootEngine().withPartDoor(envelope: .native("background:faces")) { door in
                await Parts(root: dataRoot).face(source: source, id: id, input: input, invocation: door.invocation)
            }
        } catch { return .failure(.init(code: "door_unavailable", message: error.localizedDescription)) }
    }

    public nonisolated func loadManifest(detail: String? = nil) async throws -> JSONValue {
        let turn = Turn(dataRoot: dataRoot).with(\.envelope, .personOnMac("mac_ui:tools.catalog"))
        return try await rootEngine().toolDispatchClient().toolManifest(detail: detail, turn: turn)
    }

    public func loadCatalog() async throws -> ChatToolCatalogSnapshot {
        let result: Result<ChatToolCatalogSnapshot, Error> = await catalogRead.read({
            do { return .success(try await readCatalog()) }
            catch { return .failure(error) }
        }, publish: { result in
            switch result {
            case .success(let value):
                catalog = value
                catalogLoadError = nil
            case .failure(let error):
                catalogLoadError = error.localizedDescription
            }
        })
        return try result.get()
    }

    private nonisolated func readCatalog() async throws -> ChatToolCatalogSnapshot {
        let envelope = try await loadManifest(detail: "full")
        guard let snapshot = ChatToolCatalogSnapshot(envelope: envelope) else {
            throw NSError(
                domain: "NativeAgent.ChatToolCatalog",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "Tool manifest returned an invalid envelope."]
            )
        }
        for tool in snapshot.tools {
            guard let raw = tool.catalogBucket, ChatToolCatalogBucket(rawValue: raw) != nil else {
                throw RuntimeReadError.unreadableFeed(
                    "Tool catalog bucket is unavailable for \(tool.name). Repair its registered catalog entry before reading Tools again.")
            }
        }
        return snapshot
    }

    public func listAuthored() async throws -> [ToolRecord] {
        try await authoredRead.read({
            try await ToolRegistry(root: dataRoot).listTools()
        }, publish: { authored = $0 })
    }

    public func refreshAuthored(confirming id: String, status: String) async throws -> Bool {
        let records = try await listAuthored()
        guard records.first(where: { $0.id == id })?.status == status else { return false }
        return true
    }

    public nonisolated func keepRefusal(_ tool: ToolRecord, fullMac: Bool = false, ownerAuthorized: Bool = true, turn: Turn?) -> String? {
        guard tool.candidateDigest != nil || ["draft", "disabled"].contains(tool.status) else {
            return tool.status == "active" ? "\(tool.name) is already on." : "Save a version of \(tool.name) before keeping it."
        }
        if (tool.candidateDigest ?? tool.codeFingerprint) != nil, tool.reviewedKeepDigest == nil {
            return "Refresh Tools to read the exact version before keeping it."
        }
        let outcome = Parts(root: dataRoot).keepEligibility(tool, fullMac: fullMac, ownerAuthorized: ownerAuthorized, turn: turn)
        return outcome.ok ? nil : outcome.text
    }

    public nonisolated func keep(id: String, version: String?, byPerson: Bool, turn: Turn) async throws -> ToolRecord {
        guard let envelope = turn.envelope else { throw PartError.invalid("The ability keep has no admitted surface; nothing changed.") }
        let fullMac = if byPerson { false } else { try await TrustCenter(dataRoot: dataRoot).agentOwnsLevers(turn: turn) }
        let outcome = try await rootEngine().withPartDoor(envelope: envelope, fileAccess: turn.fileAccess ?? "auto", turn: turn) { door in
            await Parts(root: dataRoot).enable(id, version: version, fullMac: fullMac, ownerAuthorized: byPerson, invocation: door.invocation)
        }
        guard outcome.ok else { throw PartError.invalid(outcome.text) }
        return try await readBack(id)
    }

    public nonisolated func switchOff(id: String, reason: String, byPerson: Bool, turn: Turn) async throws -> ToolRecord {
        let fullMac = if byPerson { false } else { try await TrustCenter(dataRoot: dataRoot).agentOwnsLevers(turn: turn) }
        let outcome = Parts(root: dataRoot).disable(id, reason: reason, fullMac: fullMac, ownerAuthorized: byPerson, turn: turn)
        guard outcome.ok else { throw PartError.invalid(outcome.text) }
        return try await readBack(id)
    }

    private func readBack(_ id: String) async throws -> ToolRecord {
        guard let record = try await listAuthored().first(where: { $0.id == id }) else {
            throw ToolRegistryError.registryUnreadable(reason: "ability \(id) has no registry record")
        }
        return record
    }

    @discardableResult
    public func refreshCatalog() async -> Bool {
        do {
            _ = try await loadCatalog()
            return true
        } catch {
            nativeLog("[ChatToolCatalog] dispatch failed: \(error.localizedDescription)")
            return false
        }
    }
}
