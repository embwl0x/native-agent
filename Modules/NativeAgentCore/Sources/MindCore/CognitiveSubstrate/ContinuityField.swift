import NativeAgentShared
import Foundation
import PersistenceCore
import Synchronization
// Blueprint: | `ContinuityField.swift` | Continuity field ingestion, affect, decay, restore and capacity |

struct ContinuityField: Sendable {
    var nodesByKey: [String: CognitiveNode] = [:]
    var claimedAttentionNodes: Set<String> = []
    private var decayAnchorsByKey: [String: Date] = [:]
    private(set) var nonLiveNodeKeys: Set<String> = []
    private var seenEventKeys: Set<String> = []
    private var seenEventKeyOrder: [String] = []
    var associationWeights: [String: [String: Double]] = [:]
    private(set) var associationTokensByKey: [String: Set<String>] = [:]
    static let significantTokensByText = Mutex<[String: Set<String>]>([:])
    static let maximumSeenEventKeys = 4096
    static let seenEventKeyEvictionBatch = 512

    var isEmpty: Bool {
        nodesByKey.isEmpty
            && decayAnchorsByKey.isEmpty
            && nonLiveNodeKeys.isEmpty
            && seenEventKeys.isEmpty
            && associationWeights.isEmpty
            && associationTokensByKey.isEmpty
    }

    struct IngestOutcome: Sendable, Equatable {
        var key: String
        var isNewNode: Bool
    }

    func hasSeenEvent(_ event: CognitiveEvent) -> Bool {
        seenEventKeys.contains(event.deduplicationKey)
    }

    @discardableResult
    mutating func ingest(
        _ event: CognitiveEvent,
        now: Date,
        makeUUID: () -> UUID,
        configuration: CognitiveConfiguration
    ) -> IngestOutcome? {
        let eventKey = event.deduplicationKey
        guard seenEventKeys.insert(eventKey).inserted else { return nil }
        rememberSeenEventKey(eventKey)
        let contributesToLivedState = event.turnKind.contributesToLivedState
        applyDecay(at: now, matchingLivedState: contributesToLivedState)

        let key = nodeKey(
            kind: event.kind.nodeKind,
            subject: event.subject,
            turnKind: event.turnKind
        )
        let input = eventActivationInput(event.importance)
        let confidence = confidenceSeed(for: event.sourceClass)
        let boundedSummary = TextClipping.prefixOrWhole(event.summary, maxCharacters: configuration.maximumSummaryCharacters)
        let boundedMetadata = Self.boundedMetadata(event.metadata, configuration: configuration)

        let isNewNode = nodesByKey[key] == nil
        if var node = nodesByKey[key] {
            node.activation = (node.activation + input * 0.45).clamped01()
            node.salience = (max(node.salience, node.activation * 0.7 + event.importance * 0.3)).clamped01()
            node.confidence = (max(node.confidence, confidence)).clamped01()
            node.sourceClass = strongerSource(lhs: node.sourceClass, rhs: event.sourceClass)
            node.lastActivatedAt = now
            let holdsFailure = Self.holdsToolFailure(node) && (event.kind == .toolStarted || event.kind == .toolCancelled)
            if !holdsFailure {
                node.summary = boundedSummary.isEmpty ? node.summary : boundedSummary
                node.metadata = mergeMetadata(existing: node.metadata, incoming: boundedMetadata, configuration: configuration)
            }
            nodesByKey[key] = node
            decayAnchorsByKey[key] = now
            associationTokensByKey[key] = associationTokens(for: node)
        } else {
            let node = CognitiveNode(
                id: makeUUID(),
                kind: event.kind.nodeKind,
                subjectReference: event.subject,
                activation: input,
                salience: (input * 0.7 + event.importance * 0.3).clamped01(),
                confidence: confidence,
                sourceClass: event.sourceClass,
                createdAt: now,
                lastActivatedAt: now,
                decayHalfLife: configuration.defaultDecayHalfLife,
                summary: boundedSummary,
                metadata: boundedMetadata
            )
            nodesByKey[key] = node
            decayAnchorsByKey[key] = now
            associationTokensByKey[key] = associationTokens(for: node)
        }
        if contributesToLivedState {
            nonLiveNodeKeys.remove(key)
        } else {
            nonLiveNodeKeys.insert(key)
        }

        if contributesToLivedState {
            spreadActivation(from: key, event: event, input: input, configuration: configuration)
        }
        enforceCapacity(configuration.maximumActiveNodes, at: now, retaining: key)
        guard nodesByKey[key] != nil else { return nil }
        return IngestOutcome(key: key, isNewNode: isNewNode)
    }


    struct Landing: Sendable, Equatable {
        var kind: CognitiveNodeKind
        var subject: CognitiveSubjectReference
        var halfLife: TimeInterval
        var summary: String
    }

    func key(of landing: Landing) -> String { nodeKey(kind: landing.kind, subject: landing.subject) }

    mutating func land(_ worth: Double, on landing: Landing, now: Date, makeUUID: () -> UUID,
                       configuration: CognitiveConfiguration) throws -> (key: String, drive: Double) {
        guard worth.isFinite, worth >= 0 else { throw AttentionInputError.invalidWorth }
        guard landing.halfLife.isFinite, landing.halfLife > 0 else { throw AttentionInputError.invalidHalfLife }
        let key = key(of: landing)
        guard worth > 0 else {
            return (key, nodesByKey[key].map { (decayedNode($0, forKey: key, at: now) ?? $0).drive } ?? 0)
        }
        applyDecay(at: now, matchingLivedState: true)
        let input = eventActivationInput(worth)
        let summary = TextClipping.prefixOrWhole(landing.summary, maxCharacters: configuration.maximumSummaryCharacters)
        var node = nodesByKey[key] ?? CognitiveNode(id: makeUUID(), kind: landing.kind, subjectReference: landing.subject,
            activation: 0, salience: 0, confidence: confidenceSeed(for: .observed), sourceClass: .observed, createdAt: now,
            lastActivatedAt: now, decayHalfLife: landing.halfLife, summary: summary, metadata: [:])
        node.activation = (node.activation + input * (nodesByKey[key] == nil ? 1 : 0.45)).clamped01()
        node.salience = max(node.salience, node.activation * 0.7 + worth.clamped01() * 0.3).clamped01()
        let drive = node.drive + worth
        guard drive.isFinite, drive >= 0 else { throw AttentionInputError.invalidDrive }
        node.drive = drive
        node.lastActivatedAt = now
        node.decayHalfLife = landing.halfLife
        if !summary.isEmpty { node.summary = summary }
        nodesByKey[key] = node
        decayAnchorsByKey[key] = now
        nonLiveNodeKeys.remove(key)
        associationTokensByKey[key] = associationTokens(for: node)
        enforceCapacity(configuration.maximumActiveNodes, at: now, retaining: key)
        return (key, drive)
    }

    mutating func drain(_ key: String) -> Double? {
        guard var node = nodesByKey[key] else { return nil }
        let drive = node.drive
        node.drive = 0
        nodesByKey[key] = node
        claimedAttentionNodes.insert(key)
        return drive
    }

    mutating func restore(_ drive: Double, to key: String, now: Date) throws -> Bool {
        guard drive.isFinite, drive >= 0 else { throw AttentionInputError.invalidDrive }
        guard var node = nodesByKey[key] else { return false }
        guard drive > 0 else { return true }
        node = decayedNode(node, forKey: key, at: now) ?? node
        let restored = node.drive + drive
        guard restored.isFinite, restored >= 0 else { throw AttentionInputError.invalidDrive }
        node.drive = restored
        nodesByKey[key] = node
        decayAnchorsByKey[key] = now
        claimedAttentionNodes.remove(key)
        return true
    }

    func igniting(at now: Date) -> [(key: String, node: CognitiveNode)] {
        nodesByKey.compactMap { key, node -> (key: String, node: CognitiveNode)? in
            let projected = decayedNode(node, forKey: key, at: now) ?? node
            return projected.drive >= 1 ? (key, projected) : nil
        }.sorted { $0.node.drive > $1.node.drive }
    }


    static let emotionBlendFastRate = 0.5
    static let emotionBlendSlowRate = 0.15
    static let emotionBlendArousalRate = 0.35

    private func asymmetricBlend(current: Double, incoming: Double) -> Double {
        let rate = incoming >= current ? Self.emotionBlendFastRate : Self.emotionBlendSlowRate
        return current + rate * (incoming - current)
    }

    @discardableResult
    mutating func stampEmotionTag(
        key: String,
        tag: (valence: Double, arousal: Double, warmth: Double),
        isNewNode: Bool
    ) -> Bool {
        guard var node = nodesByKey[key] else { return false }
        if isNewNode {
            node.emotionalValence = tag.valence
            node.emotionalArousal = tag.arousal
            node.emotionalWarmth = tag.warmth
        } else {
            node.emotionalValence = asymmetricBlend(current: node.emotionalValence, incoming: tag.valence)
            node.emotionalWarmth = asymmetricBlend(current: node.emotionalWarmth, incoming: tag.warmth)
            node.emotionalArousal = node.emotionalArousal
                + Self.emotionBlendArousalRate * (tag.arousal - node.emotionalArousal)
        }
        nodesByKey[key] = node
        return true
    }

    func hasLived(_ seq: UInt64, key: String) -> Bool {
        guard let lived = nodesByKey[key]?.livedSeq else { return false }
        return lived >= seq
    }

    mutating func markLived(_ seq: UInt64, key: String) {
        guard var node = nodesByKey[key] else { return }
        node.livedSeq = max(node.livedSeq ?? 0, seq)
        nodesByKey[key] = node
    }

    func storedEmotionTag(forKey key: String) -> (valence: Double, arousal: Double, warmth: Double)? {
        guard let node = nodesByKey[key] else { return nil }
        return (node.emotionalValence, node.emotionalArousal, node.emotionalWarmth)
    }

    func node(forKey key: String) -> CognitiveNode? {
        nodesByKey[key]
    }

    func associatedNodeIDs() -> Set<UUID> {
        var ids: Set<UUID> = []
        for (fromKey, targets) in associationWeights where !targets.isEmpty {
            if let id = nodesByKey[fromKey]?.id { ids.insert(id) }
            for toKey in targets.keys {
                if let id = nodesByKey[toKey]?.id { ids.insert(id) }
            }
        }
        return ids
    }


    static let overnightRecurredWindow: TimeInterval = 24 * 60 * 60
    static let overnightStaleWindow: TimeInterval = 48 * 60 * 60
    static let overnightReinforceRate = 0.05
    static let overnightCalmFactor = 0.7
    static let overnightCalmArousalFloor = 0.35


    static let affectiveSpreadMaxWhisper = 0.25

    static func affectiveCongruence(_ source: CognitiveNode, _ target: CognitiveNode) -> Double {
        guard source.feltDirection != nil, target.feltDirection != nil else { return 0 }
        let valenceDistance = abs(source.emotionalValence - target.emotionalValence) / 2
        let warmthDistance = abs(source.emotionalWarmth - target.emotionalWarmth)
        return max(0, 1 - (valenceDistance * 0.6 + warmthDistance * 0.4))
    }

    mutating func consolidateEmotionalArousal(at now: Date) -> (reinforced: Int, calmed: Int) {
        var reinforced = 0
        var calmed = 0
        for key in Array(nodesByKey.keys) {
            guard var node = nodesByKey[key] else { continue }
            let age = now.timeIntervalSince(node.lastActivatedAt)
            if age >= 0, age <= Self.overnightRecurredWindow, node.lastActivatedAt > node.createdAt,
               node.emotionalArousal > 0, node.feltDirection != nil {
                node.emotionalArousal = node.emotionalArousal
                    + Self.overnightReinforceRate * (1 - node.emotionalArousal)
                nodesByKey[key] = node
                reinforced += 1
            } else if age > Self.overnightStaleWindow,
                      node.emotionalArousal > Self.overnightCalmArousalFloor {
                node.emotionalArousal = node.emotionalArousal * Self.overnightCalmFactor
                nodesByKey[key] = node
                calmed += 1
            }
        }
        return (reinforced, calmed)
    }

    mutating func snapshot(at now: Date, configuration: CognitiveConfiguration) -> [CognitiveNode] {
        applyDecay(at: now)
        enforceCapacity(configuration.maximumActiveNodes, at: now)
        return nodesByKey.values.sorted(by: Self.snapshotSort)
    }

    @discardableResult
    mutating func evictNodes(where shouldEvict: (CognitiveNode) -> Bool) -> Int {
        let victims = nodesByKey
            .filter { shouldEvict($0.value) }
            .map(\.key)
        guard !victims.isEmpty else { return 0 }
        for key in victims {
            removeNode(forKey: key)
        }
        return victims.count
    }

    func containsNode(where predicate: (CognitiveNode) -> Bool) -> Bool {
        nodesByKey.values.contains(where: predicate)
    }

    func peekNodes() -> [CognitiveNode] {
        Array(nodesByKey.values)
    }

    func peekDecayedNodes(at now: Date) -> [CognitiveNode] {
        nodesByKey.map { key, node in
            decayedNode(node, forKey: key, at: now) ?? node
        }
        .sorted(by: Self.snapshotSort)
    }

    private mutating func rememberSeenEventKey(_ key: String) {
        seenEventKeyOrder.append(key)
        guard seenEventKeyOrder.count > Self.maximumSeenEventKeys else { return }
        let overflow = seenEventKeyOrder.count - Self.maximumSeenEventKeys
        let dropCount = min(seenEventKeyOrder.count, overflow + Self.seenEventKeyEvictionBatch)
        for stale in seenEventKeyOrder.prefix(dropCount) {
            seenEventKeys.remove(stale)
        }
        seenEventKeyOrder.removeFirst(dropCount)
    }

    mutating func replaceNodes(
        _ nodes: [CognitiveNode],
        decayAnchorsByID: [UUID: Date] = [:],
        at now: Date,
        configuration: CognitiveConfiguration
    ) {
        nodesByKey.removeAll(keepingCapacity: true)
        decayAnchorsByKey.removeAll(keepingCapacity: true)
        nonLiveNodeKeys.removeAll(keepingCapacity: true)
        seenEventKeys.removeAll(keepingCapacity: true)
        seenEventKeyOrder.removeAll(keepingCapacity: true)
        associationTokensByKey.removeAll(keepingCapacity: true)
        for node in nodes {
            let turnKind = node.turnKind
            let key = nodeKey(
                kind: node.kind,
                subject: node.subjectReference,
                turnKind: turnKind
            )
            nodesByKey[key] = node
            decayAnchorsByKey[key] = max(
                node.lastActivatedAt,
                decayAnchorsByID[node.id] ?? node.lastActivatedAt
            )
            if !turnKind.contributesToLivedState {
                nonLiveNodeKeys.insert(key)
            }
            associationTokensByKey[key] = associationTokens(for: node)
        }
        associationWeights.removeAll(keepingCapacity: true)
        enforceCapacity(configuration.maximumActiveNodes, at: now)
    }

    mutating func mergeRestoredNodes(
        _ nodes: [CognitiveNode],
        decayAnchorsByID: [UUID: Date],
        at now: Date,
        configuration: CognitiveConfiguration
    ) {
        let resident = self
        replaceNodes(nodes, decayAnchorsByID: decayAnchorsByID, at: now, configuration: configuration)
        nodesByKey.merge(resident.nodesByKey) { _, live in live }
        decayAnchorsByKey.merge(resident.decayAnchorsByKey) { _, live in live }
        associationTokensByKey.merge(resident.associationTokensByKey) { _, live in live }
        nonLiveNodeKeys = Set(nodesByKey.compactMap { key, node in
            node.turnKind.contributesToLivedState ? nil : key
        })
        seenEventKeys = resident.seenEventKeys
        seenEventKeyOrder = resident.seenEventKeyOrder
        associationWeights = resident.associationWeights
        enforceCapacity(configuration.maximumActiveNodes, at: now)
    }

    mutating func clear() {
        claimedAttentionNodes.removeAll()
        nodesByKey.removeAll(keepingCapacity: false)
        decayAnchorsByKey.removeAll(keepingCapacity: false)
        nonLiveNodeKeys.removeAll(keepingCapacity: false)
        seenEventKeys.removeAll(keepingCapacity: false)
        seenEventKeyOrder.removeAll(keepingCapacity: false)
        associationWeights.removeAll(keepingCapacity: false)
        associationTokensByKey.removeAll(keepingCapacity: false)
    }

    mutating func associationEdges(at now: Date, configuration: CognitiveConfiguration)
        -> (edges: [CognitiveAssociationEdge], missingEndpointCount: Int) {
        applyDecay(at: now)
        enforceCapacity(configuration.maximumActiveNodes, at: now)
        var edges: [CognitiveAssociationEdge] = []
        var missingEndpointCount = 0
        for fromKey in associationWeights.keys.sorted() {
            for toKey in (associationWeights[fromKey] ?? [:]).keys.sorted() {
                guard fromKey < toKey else { continue }
                guard let from = nodesByKey[fromKey], let to = nodesByKey[toKey] else {
                    missingEndpointCount += 1
                    continue
                }
                guard let weight = associationWeights[fromKey]?[toKey] else { continue }
                edges.append(CognitiveAssociationEdge(
                    fromNodeId: from.id,
                    toNodeId: to.id,
                    weight: weight,
                    reasons: associationReasons(from: from, to: to)
                ))
            }
        }
        return (edges.sorted {
            if $0.weight != $1.weight { return $0.weight > $1.weight }
            return $0.id < $1.id
        }, missingEndpointCount)
    }

    private mutating func applyDecay(
        at now: Date,
        matchingLivedState: Bool? = nil
    ) {
        for key in Array(nodesByKey.keys) {
            guard let node = nodesByKey[key] else { continue }
            if let matchingLivedState {
                if matchingLivedState {
                    if !nonLiveNodeKeys.isEmpty, nonLiveNodeKeys.contains(key) { continue }
                } else if !nonLiveNodeKeys.contains(key) {
                    continue
                }
            }
            guard let decayed = decayedNode(node, forKey: key, at: now) else { continue }
            nodesByKey[key] = decayed
            decayAnchorsByKey[key] = now
        }
    }

    private func decayedNode(_ node: CognitiveNode, forKey key: String, at now: Date) -> CognitiveNode? {
        let anchor = decayAnchorsByKey[key] ?? node.lastActivatedAt
        let elapsed = max(0, now.timeIntervalSince(anchor))
        guard elapsed > 0, node.decayHalfLife > 0 else { return nil }
        let factor = pow(0.5, elapsed / node.decayHalfLife)
        var decayed = node
        decayed.activation = (decayed.activation * factor).clamped01()
        decayed.salience = (decayed.salience * factor).clamped01()
        decayed.drive *= factor
        return decayed
    }

    private mutating func removeNode(forKey key: String) {
        claimedAttentionNodes.remove(key)
        nodesByKey.removeValue(forKey: key)
        decayAnchorsByKey.removeValue(forKey: key)
        nonLiveNodeKeys.remove(key)
        associationTokensByKey.removeValue(forKey: key)
        associationWeights.removeValue(forKey: key)
        for source in Array(associationWeights.keys) {
            associationWeights[source]?.removeValue(forKey: key)
        }
    }

    static func handPainWindow(at now: Date) -> ClosedRange<Date> {
        now.addingTimeInterval(-30 * 60)...now
    }

    private mutating func enforceCapacity(_ maximumActiveNodes: Int, at now: Date, retaining retainedKey: String? = nil) {
        let cap = max(1, maximumActiveNodes)
        guard nodesByKey.count > cap else { return }
        let hasNonLiveNodes = !nonLiveNodeKeys.isEmpty
        let painWindow = Self.handPainWindow(at: now)
        let victims = nodesByKey
            .filter { key, node in
                key != retainedKey && projected(node, key, at: now).drive < Self.spentDrive && !claimedAttentionNodes.contains(key)
                    && !(painWindow.contains(node.lastActivatedAt) && Self.holdsToolFailure(node))
            }
            .sorted { lhs, rhs in
                if hasNonLiveNodes {
                    let lhsLived = !nonLiveNodeKeys.contains(lhs.key)
                    let rhsLived = !nonLiveNodeKeys.contains(rhs.key)
                    if lhsLived != rhsLived {
                        return !lhsLived
                    }
                }
                let lhsStanding = projected(lhs.value, lhs.key, at: now).salience, rhsStanding = projected(rhs.value, rhs.key, at: now).salience
                if lhsStanding != rhsStanding {
                    return lhsStanding < rhsStanding
                }
                if lhs.value.activation != rhs.value.activation {
                    return lhs.value.activation < rhs.value.activation
                }
                if lhs.value.lastActivatedAt != rhs.value.lastActivatedAt {
                    return lhs.value.lastActivatedAt < rhs.value.lastActivatedAt
                }
                return lhs.value.id.uuidString < rhs.value.id.uuidString
            }
            .prefix(nodesByKey.count - cap)
            .map(\.key)
        for key in victims {
            removeNode(forKey: key)
        }
    }

    private static let spentDrive = 0.001

    private func projected(_ node: CognitiveNode, _ key: String, at now: Date) -> CognitiveNode {
        decayedNode(node, forKey: key, at: now) ?? node
    }

    private static func holdsToolFailure(_ node: CognitiveNode) -> Bool {
        node.kind == .toolObservation && node.turnKind.contributesToLivedState
            && node.metadata["eventKind"] == .string(CognitiveEventKind.toolFailed.rawValue)
    }

    private func nodeKey(
        kind: CognitiveNodeKind,
        subject: CognitiveSubjectReference,
        turnKind: CognitiveTurnKind? = nil
    ) -> String {
        let base = "\(kind.rawValue)|\(subject.stableKey)"
        guard let turnKind, !turnKind.contributesToLivedState else { return base }
        return "\(base)|turnKind:\(turnKind.rawValue)"
    }

    private func eventActivationInput(_ importance: Double) -> Double {
        (0.2 + (importance).clamped01() * 0.8).clamped01()
    }

    private func confidenceSeed(for source: CognitiveSourceClass) -> Double {
        switch source {
        case .observed, .verified: return 0.9
        case .userStated: return 0.85
        case .imported: return 0.7
        case .inferred: return 0.55
        case .selfReported: return 0.5
        case .dreamed, .simulated: return 0.35
        }
    }

    private func strongerSource(lhs: CognitiveSourceClass, rhs: CognitiveSourceClass) -> CognitiveSourceClass {
        confidenceSeed(for: rhs) > confidenceSeed(for: lhs) ? rhs : lhs
    }

    private func mergeMetadata(
        existing: [String: JSONValue],
        incoming: [String: JSONValue],
        configuration: CognitiveConfiguration
    ) -> [String: JSONValue] {
        guard configuration.maximumMetadataKeys > 0 else { return [:] }
        var merged = existing
        for key in incoming.keys.sorted() {
            merged[key] = incoming[key]
        }
        var out: [String: JSONValue] = [:]
        for key in Self.orderedMetadataKeys(merged).prefix(configuration.maximumMetadataKeys) {
            out[key] = merged[key]
        }
        return out
    }

    private static func snapshotSort(_ lhs: CognitiveNode, _ rhs: CognitiveNode) -> Bool {
        if lhs.activation != rhs.activation { return lhs.activation > rhs.activation }
        if lhs.salience != rhs.salience { return lhs.salience > rhs.salience }
        if lhs.lastActivatedAt != rhs.lastActivatedAt { return lhs.lastActivatedAt > rhs.lastActivatedAt }
        return lhs.id.uuidString < rhs.id.uuidString
    }

    private static func boundedMetadata(
        _ metadata: [String: JSONValue],
        configuration: CognitiveConfiguration
    ) -> [String: JSONValue] {
        guard configuration.maximumMetadataKeys > 0 else { return [:] }
        var out: [String: JSONValue] = [:]
        for key in orderedMetadataKeys(metadata).prefix(configuration.maximumMetadataKeys) {
            let value = metadata[key] ?? .null
            out[key] = key == CognitiveTurnKind.metadataKey
                ? value
                : JSONValueBounding.bounded(
                    value,
                    bounds: OrganismMetadataBounds(
                        maximumKeys: 8,
                        maximumStringCharacters: configuration.maximumMetadataStringCharacters,
                        maximumArrayItems: 8,
                        maximumDepth: JSONValueBounding.uncappedDepth
                    ),
                    keyPath: key.lowercased()
                )
        }
        return out
    }

    private static func orderedMetadataKeys(_ metadata: [String: JSONValue]) -> [String] {
        let priority = [
            CognitiveTurnKind.metadataKey,
            "eventKind",
            "motorDomain",
            "memoryRecordIds",
            "sessionId",
            "runId",
            "messageId",
            "surface",
            "role",
            "source",
            "toolName",
            "event_class",
            "replyCharacterCount",
            "replyTail",
        ]
        let presentPriority = priority.filter { metadata[$0] != nil }
        let prioritySet = Set(presentPriority)
        return presentPriority + metadata.keys.sorted().filter { !prioritySet.contains($0) }
    }

}
