import NativeAgentShared
import Foundation
import PersistenceCore
import Synchronization
// Blueprint: | `ContinuityField.swift` | Continuity field ingestion, affect, decay, restore and capacity |

struct ContinuityField: Sendable {
    var nodesByKey: [String: CognitiveNode] = [:]
    var claimedAttentionNodes: Set<String> = []
    private var decayAnchorsByKey: [String: Date] = [:]
    /// Keep lived and diagnostic partitions separate for spreading, decay and eviction.
    private(set) var nonLiveNodeKeys: Set<String> = []
    private var seenEventKeys: Set<String> = []
    private var seenEventKeyOrder: [String] = []
    var associationWeights: [String: [String: Double]] = [:]
    /// Update the rebuildable lexical index with canonical nodes so sensory admission need not retokenize the entire field; restore discards the cache.
    private(set) var associationTokensByKey: [String: Set<String>] = [:]
    static let significantTokensByText = Mutex<[String: Set<String>]>([:])
    /// Keep dedup identity beyond a day's traffic so eviction occurs long after its decay window.
    static let maximumSeenEventKeys = 4096
    /// Evicted in one batch when the cap is passed, keeping the eviction amortized O(1) per insert instead of a per-insert `removeFirst`.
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

    /// O(1) owner-level idempotence check. `CognitiveSubstrate` uses this before any enclosing affect, pending-completion, dirty-revision, or persistence work;
    /// `ingest` keeps its own guard below as defense in depth.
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
        // Diagnostic traffic may be retained as bounded audit evidence, but its arrival must not advance the mutable decay anchors of lived nodes. A later read
        // still projects those nodes to the requested time without making the diagnostic event the cause of that settlement.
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
            // Progress and cancellation do not resolve a failed act; keep its receipt and cause until another terminal outcome arrives.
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
        enforceCapacity(configuration.maximumActiveNodes)
        // Report a touched node only if it survives capacity enforcement; an evicted key cannot receive the promised stamp.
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

    /// Worth not yet attended gathers on what it means as drive, never clamped and never spread: it fades on the node's own half-life and only a thought
    /// attending the node drains it. Activation and salience take the worth as an ordinary arrival, so the node also primes and competes as any other.
    mutating func land(_ worth: Double, on landing: Landing, now: Date, makeUUID: () -> UUID,
                       configuration: CognitiveConfiguration) throws -> (key: String, drive: Double) {
        guard worth.isFinite, worth >= 0 else { throw AttentionInputError.invalidWorth }
        guard landing.halfLife.isFinite, landing.halfLife > 0 else { throw AttentionInputError.invalidHalfLife }
        let key = key(of: landing)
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
        enforceCapacity(configuration.maximumActiveNodes, retaining: key)
        return (key, drive)
    }

    /// Clear a crossing the attention owner already read at its batch clock. Do not project again after the record await, or move the activation's
    /// decay anchor backwards if unrelated field work advanced it while the record was being written. Nil when the node is gone.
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


    /// Warm/positive reconsolidation moves faster than cooling so good re-encounters can soften memory; arousal has no positive direction.
    static let emotionBlendFastRate = 0.5
    static let emotionBlendSlowRate = 0.15
    static let emotionBlendArousalRate = 0.35

    private func asymmetricBlend(current: Double, incoming: Double) -> Double {
        let rate = incoming >= current ? Self.emotionBlendFastRate : Self.emotionBlendSlowRate
        return current + rate * (incoming - current)
    }

    /// New tags take measured feeling directly; reactivation blends asymmetrically through clamped setters. A missing node cannot be stamped.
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

    /// Selection needs only associated ids; keep rendered edge reasons out of the resident hot path.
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


    /// Arousal-only consolidation keeps recurring feeling alive while softening stale charge without deleting memory.
    static let overnightRecurredWindow: TimeInterval = 24 * 60 * 60
    static let overnightStaleWindow: TimeInterval = 48 * 60 * 60
    static let overnightReinforceRate = 0.05
    static let overnightCalmFactor = 0.7
    static let overnightCalmArousalFloor = 0.35                      // Only a real charge warrants calming.


    /// Felt congruence may add at most 25% activation, never suppress incongruent neighbors or change structural salience/weights.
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
        // Snapshot keys before replacing values so iteration cannot change under mutation.
        for key in Array(nodesByKey.keys) {
            guard var node = nodesByKey[key] else { continue }
            let age = now.timeIntervalSince(node.lastActivatedAt)
            if age >= 0, age <= Self.overnightRecurredWindow,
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
        enforceCapacity(configuration.maximumActiveNodes)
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

    /// Reads decayed copies without advancing anchors, enforcing capacity or evicting nodes.
    func peekDecayedNodes(at now: Date) -> [CognitiveNode] {
        nodesByKey.map { key, node in
            decayedNode(node, forKey: key, at: now) ?? node
        }
        .sorted(by: Self.snapshotSort)
    }

    /// Record an accepted event key and evict the oldest batch once the ring is over capacity. Must be called only for keys that were actually inserted.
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
            // `lastActivatedAt` is semantic recency, not the decay checkpoint. SQLite's row `updated_at` is the exact instant the already-decayed value was
            // materialized. Keeping the two separate prevents restore from applying the pre-checkpoint interval a second time.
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
        enforceCapacity(configuration.maximumActiveNodes)
    }

    /// Initial restoration may suspend while resident events are accepted. Their values, decay checkpoints and replay guards take precedence.
    mutating func mergeRestoredNodes(
        _ nodes: [CognitiveNode],
        decayAnchorsByID: [UUID: Date],
        configuration: CognitiveConfiguration
    ) {
        let resident = self
        replaceNodes(nodes, decayAnchorsByID: decayAnchorsByID, configuration: configuration)
        nodesByKey.merge(resident.nodesByKey) { _, live in live }
        decayAnchorsByKey.merge(resident.decayAnchorsByKey) { _, live in live }
        associationTokensByKey.merge(resident.associationTokensByKey) { _, live in live }
        nonLiveNodeKeys = Set(nodesByKey.compactMap { key, node in
            node.turnKind.contributesToLivedState ? nil : key
        })
        seenEventKeys = resident.seenEventKeys
        seenEventKeyOrder = resident.seenEventKeyOrder
        associationWeights = resident.associationWeights
        enforceCapacity(configuration.maximumActiveNodes)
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
        enforceCapacity(configuration.maximumActiveNodes)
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

    private mutating func enforceCapacity(_ maximumActiveNodes: Int, retaining retainedKey: String? = nil) {
        let cap = max(1, maximumActiveNodes)
        guard nodesByKey.count > cap else { return }
        let hasNonLiveNodes = !nonLiveNodeKeys.isEmpty
        let victims = nodesByKey
            .filter { $0.key != retainedKey && $0.value.drive == 0 && !claimedAttentionNodes.contains($0.key) && !Self.holdsToolFailure($0.value) }
            .sorted { lhs, rhs in
                if hasNonLiveNodes {
                    let lhsLived = !nonLiveNodeKeys.contains(lhs.key)
                    let rhsLived = !nonLiveNodeKeys.contains(rhs.key)
                    if lhsLived != rhsLived {
                        // Audit traffic yields before lived state regardless of its importance, so a diagnostic burst cannot evict attention.
                        return !lhsLived
                    }
                }
                if lhs.value.salience != rhs.value.salience {
                    return lhs.value.salience < rhs.value.salience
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

    /// Unresolved lived consequences, like unattended drive, cannot be evicted as quiet background activation.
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
        // Partition diagnostic keys so shared subjects cannot rewrite, reactivate or demote lived nodes.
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
            // The terminal receipt and act identity keep a failed hand's cause through progress and cancellation.
            "eventKind",
            "motorDomain",
            // Attention maps these record IDs to context activation; retain them under the metadata key cap.
            "memoryRecordIds",
            "sessionId",
            "runId",
            "messageId",
            "surface",
            "role",
            "source",
            "toolName",
            "event_class",
            // Retain reply tails so rut detection can inspect sign-offs beyond the summary bound.
            "replyCharacterCount",
            "replyTail",
        ]
        let presentPriority = priority.filter { metadata[$0] != nil }
        let prioritySet = Set(presentPriority)
        return presentPriority + metadata.keys.sorted().filter { !prioritySet.contains($0) }
    }

}
