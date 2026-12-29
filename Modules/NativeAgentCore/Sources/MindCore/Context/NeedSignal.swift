import Foundation
import NativeAgentCore
// Blueprint: | `NeedSignal.swift` | Context need, admitted origin/authorization, cache identity vocabulary |
public enum ContextOriginClass: String, Codable, CaseIterable, Sendable {
    case localAuthenticated = "local_authenticated"
    case remoteAuthenticated = "remote_authenticated"
    case untrusted
}
public struct ContextSelectionAuthorization: Codable, Equatable, Sendable {
    public let allowedOrigins: Set<ContextOriginClass>
    public let allowedPrivacy: Set<ContextPrivacy>
    public let allowedSourceIDs: Set<ContextSourceID>
    public let allowedAtomIDs: Set<ContextAtomID>?
    public let permissionLabels: Set<String>

    public init(
        allowedOrigins: Set<ContextOriginClass>,
        allowedPrivacy: Set<ContextPrivacy>,
        allowedSourceIDs: Set<ContextSourceID>,
        allowedAtomIDs: Set<ContextAtomID>? = nil,
        permissionLabels: Set<String> = []
    ) {
        self.allowedOrigins = allowedOrigins
        self.allowedPrivacy = allowedPrivacy
        self.allowedSourceIDs = allowedSourceIDs
        self.allowedAtomIDs = allowedAtomIDs
        self.permissionLabels = permissionLabels
    }
}
public enum ContextSelectionCacheState: String, Codable, Sendable {
    case hit
    case miss
    case unavailable
}
public struct NeedSignal: Codable, Equatable, Sendable {
    public let message: String
    private let recallSubject: String?
    var rankingMessage: String { recallSubject ?? message }
    var tellingWords: [String: Double] {
        var inChat: [String: Double] = [:]
        for (term, rarity) in wordRarity {
            for word in ContextSelector.tokens(term) { inChat[word] = min(inChat[word] ?? 1, rarity) }
        }
        let words = ContextSelector.tokens(rankingMessage).subtracting(participantNames.flatMap(ContextSelector.tokens))
        return Dictionary(uniqueKeysWithValues: words.map { ($0, inChat[$0] ?? 1) })
    }
    public let extractedEntities: Set<ContextEntity>
    public let surface: ContextSurface
    public let origin: ContextOriginClass
    public let authorization: ContextSelectionAuthorization
    public let sessionID: String?
    public let currentProjectID: String?
    public let executionID: String?
    let wordRarity: [String: Double]
    public let activeTask: String?
    public let unresolvedQuestion: String?
    public let goal: String?
    public let cognitiveActivation: [ContextAtomID: Double]
    public let feedbackUtilityOverrides: [ContextAtomID: Double]
    public let feedbackDecayOverrides: [ContextAtomID: Double]
    public let memoryReachability: [ContextAtomID: Double]
    public let servedAhead: [ContextAtomID: Double]
    public let passedReadings: [String: Double]?
    public let precoveredSourceIDs: Set<ContextSourceID>
    public let mandatoryAtomIDs: Set<ContextAtomID>
    public let deletedAtomIDs: Set<ContextAtomID>
    public let tombstonedAtomIDs: Set<ContextAtomID>
    public let staleRuntimeAtomIDs: Set<ContextAtomID>
    public let secretBearingAtomIDs: Set<ContextAtomID>
    public let queryReadings: ContextQueryReadings?
    private let participants: [String]?
    public var participantNames: [String] { participants ?? [] }
    public let queryEmbeddingModelFingerprint: String?
    public let queryEmbeddingModelID: String?
    public let availableGenerationID: Int64?
    public let characterBudget: Int
    public let mandatoryCharacterBudget: Int
    public let packetAtomExpandThresholdChars: Int
    public let memoryAtomRowLimit: Int?
    public let selectionTimeBucket: Int64
    public let timeBucketSeconds: Int
    public let cacheState: ContextSelectionCacheState
    public let measuredSelectionMicroseconds: Int?

    enum CodingKeys: String, CodingKey {
        case message, recallSubject, extractedEntities, surface, origin, authorization
        case sessionID, currentProjectID
        case executionID
        case wordRarity, activeTask, unresolvedQuestion, goal
        case cognitiveActivation, feedbackUtilityOverrides, feedbackDecayOverrides
        case memoryReachability, servedAhead, passedReadings, precoveredSourceIDs, mandatoryAtomIDs, deletedAtomIDs, tombstonedAtomIDs
        case staleRuntimeAtomIDs, secretBearingAtomIDs, queryReadings
        case participants = "participantNames", queryEmbeddingModelFingerprint, queryEmbeddingModelID, availableGenerationID
        case characterBudget, mandatoryCharacterBudget
        case packetAtomExpandThresholdChars, memoryAtomRowLimit
        case selectionTimeBucket, timeBucketSeconds
        case cacheState, measuredSelectionMicroseconds
    }
    public init(
        message: String,
        recallSubject: String? = nil,
        extractedEntities: Set<ContextEntity> = [],
        surface: ContextSurface,
        origin: ContextOriginClass,
        authorization: ContextSelectionAuthorization,
        sessionID: String? = nil,
        currentProjectID: String? = nil,
        executionID: String? = nil,
        wordRarity: [String: Double] = [:],
        activeTask: String? = nil,
        unresolvedQuestion: String? = nil,
        goal: String? = nil,
        cognitiveActivation: [ContextAtomID: Double] = [:],
        feedbackUtilityOverrides: [ContextAtomID: Double] = [:],
        feedbackDecayOverrides: [ContextAtomID: Double] = [:],
        memoryReachability: [ContextAtomID: Double] = [:],
        servedAhead: [ContextAtomID: Double] = [:],
        passedReadings: [String: Double]? = nil,
        precoveredSourceIDs: Set<ContextSourceID> = [],
        mandatoryAtomIDs: Set<ContextAtomID> = [],
        deletedAtomIDs: Set<ContextAtomID> = [],
        tombstonedAtomIDs: Set<ContextAtomID> = [],
        staleRuntimeAtomIDs: Set<ContextAtomID> = [],
        secretBearingAtomIDs: Set<ContextAtomID> = [],
        queryReadings: ContextQueryReadings? = nil,
        participantNames: [String] = [],
        queryEmbeddingModelFingerprint: String? = nil,
        queryEmbeddingModelID: String? = nil,
        availableGenerationID: Int64? = nil,
        characterBudget: Int = 6_000,
        mandatoryCharacterBudget: Int? = nil,
        packetAtomExpandThresholdChars: Int = 0,
        memoryAtomRowLimit: Int? = nil,
        now: Date = Date(),
        timeBucketSeconds: Int = 60,
        cacheState: ContextSelectionCacheState = .unavailable,
        measuredSelectionMicroseconds: Int? = nil
    ) {
        let bucketSize = max(1, timeBucketSeconds)
        self.message = message
        self.recallSubject = recallSubject
        self.extractedEntities = extractedEntities
        self.surface = surface
        self.origin = origin
        self.authorization = authorization
        self.sessionID = sessionID
        self.currentProjectID = currentProjectID
        self.executionID = executionID
        self.wordRarity = wordRarity
        self.activeTask = activeTask
        self.unresolvedQuestion = unresolvedQuestion
        self.goal = goal
        self.cognitiveActivation = cognitiveActivation.mapValues { min(1, max(0, $0)) }
        self.feedbackUtilityOverrides = feedbackUtilityOverrides.mapValues {
            min(1, max(-1, $0.isFinite ? $0 : 0))
        }
        self.feedbackDecayOverrides = feedbackDecayOverrides.mapValues {
            min(1, max(0, $0.isFinite ? $0 : 0))
        }
        self.memoryReachability = memoryReachability.mapValues { min(1, max(0, $0.isFinite ? $0 : 0)) }
        self.servedAhead = servedAhead.compactMapValues { $0.isFinite ? max(0, $0) : nil }
        self.passedReadings = passedReadings
        self.precoveredSourceIDs = precoveredSourceIDs
        self.mandatoryAtomIDs = mandatoryAtomIDs
        self.deletedAtomIDs = deletedAtomIDs
        self.tombstonedAtomIDs = tombstonedAtomIDs
        self.staleRuntimeAtomIDs = staleRuntimeAtomIDs
        self.secretBearingAtomIDs = secretBearingAtomIDs
        self.queryReadings = queryReadings
        self.participants = participantNames
        let embeddingFingerprint = queryEmbeddingModelFingerprint?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        self.queryEmbeddingModelFingerprint = queryReadings == nil
            ? nil
            : ((embeddingFingerprint?.isEmpty == false) ? embeddingFingerprint : nil)
        self.queryEmbeddingModelID = queryReadings == nil ? nil : queryEmbeddingModelID
        self.availableGenerationID = availableGenerationID
        self.characterBudget = max(0, characterBudget)
        self.mandatoryCharacterBudget = max(0, mandatoryCharacterBudget ?? characterBudget)
        self.packetAtomExpandThresholdChars = max(0, packetAtomExpandThresholdChars)
        self.memoryAtomRowLimit = memoryAtomRowLimit.map { max(0, $0) }
        self.selectionTimeBucket = Int64(floor(now.timeIntervalSince1970 / Double(bucketSize)))
        self.timeBucketSeconds = bucketSize
        self.cacheState = cacheState
        self.measuredSelectionMicroseconds = measuredSelectionMicroseconds
    }
    public var evaluationTime: Date {
        Date(timeIntervalSince1970: (Double(selectionTimeBucket) + 1) * Double(timeBucketSeconds))
    }
    public var deterministicFingerprint: String {
        let entityParts = extractedEntities
            .map { "\($0.kind.lowercased()):\($0.id.lowercased()):\($0.label.lowercased())" }
            .sorted()
        var parts = [
            message,
            surface.rawValue,
            origin.rawValue,
            sessionID ?? "",
            currentProjectID ?? "",
            executionID ?? "",
            activeTask ?? "",
            unresolvedQuestion ?? "",
            goal ?? "",
            String(selectionTimeBucket),
            String(timeBucketSeconds),
            String(characterBudget),
            String(mandatoryCharacterBudget),
            String(packetAtomExpandThresholdChars),
            memoryAtomRowLimit.map(String.init) ?? "no-memory-atom-row-limit",
            String(availableGenerationID ?? -1),
            cacheState.rawValue,
        ]
        if let recallSubject { parts.append("recall-subject:" + recallSubject) }
        parts += entityParts
        parts += wordRarity.map { $0.key + ":" + String($0.value) }.sorted()
        parts += authorization.allowedOrigins.map(\.rawValue).sorted()
        parts += authorization.allowedPrivacy.map(\.rawValue).sorted()
        parts += authorization.allowedSourceIDs.map(\.rawValue).sorted()
        parts += authorization.allowedAtomIDs?.map(\.rawValue).sorted() ?? ["all-authorized-atoms"]
        parts += authorization.permissionLabels.sorted()
        parts += mandatoryAtomIDs.map(\.rawValue).sorted()
        parts += deletedAtomIDs.map(\.rawValue).sorted()
        parts += tombstonedAtomIDs.map(\.rawValue).sorted()
        parts += staleRuntimeAtomIDs.map(\.rawValue).sorted()
        parts += secretBearingAtomIDs.map(\.rawValue).sorted()
        parts += memoryReachability.map { "reachability:\($0.key.rawValue):\($0.value.bitPattern)" }.sorted()
        parts += servedAhead.map { "served:\($0.key.rawValue):\($0.value.bitPattern)" }.sorted()
        parts += (passedReadings ?? [:]).map { "passed:\($0.key):\($0.value.bitPattern)" }.sorted()
        parts += precoveredSourceIDs.map(\.rawValue).sorted()
        parts += cognitiveActivation.map { atomID, value in
            "\(atomID.rawValue):\(value.bitPattern)"
        }.sorted()
        parts += feedbackUtilityOverrides.map { atomID, value in
            "feedback-utility:\(atomID.rawValue):\(value.bitPattern)"
        }.sorted()
        parts += feedbackDecayOverrides.map { atomID, value in
            "feedback-decay:\(atomID.rawValue):\(value.bitPattern)"
        }.sorted()
        if queryReadings == nil { parts.append("no-query-embedding") }
        for values in queryReadings?.message ?? [] {
            parts.append(values.withUnsafeBytes { unsafe Data($0) }.base64EncodedString())
        }
        parts += participantNames.map { "participant:" + $0 }
        parts.append(queryEmbeddingModelFingerprint ?? "no-query-embedding-fingerprint")
        return ContextStableID.digest(parts: parts)
    }
}
