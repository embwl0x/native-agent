import Foundation
import Synchronization
// Blueprint: | `ContinuityField+Associations.swift` | Association graph weights, token matching and activation spread |

extension ContinuityField {
    mutating func spreadActivation(
        from key: String,
        event: CognitiveEvent,
        input: Double,
        configuration: CognitiveConfiguration
    ) {
        guard nodesByKey.count > 1, let source = nodesByKey[key] else { return }
        let sourceTokens = (associationTokensByKey[key] ?? associationTokens(for: source))
            .union(significantTokens(in: event.summary))
        var boosted: [(key: String, weight: Double)] = []
        let hasNonLiveNodes = !nonLiveNodeKeys.isEmpty
        for otherKey in Array(nodesByKey.keys) where otherKey != key {
            guard var node = nodesByKey[otherKey] else { continue }
            if hasNonLiveNodes, nonLiveNodeKeys.contains(otherKey) { continue }
            let weight = associationWeight(
                source: source,
                target: node,
                event: event,
                sourceTokens: sourceTokens,
                targetTokens: associationTokensByKey[otherKey] ?? associationTokens(for: node)
            )
            guard weight >= 0.15 else { continue }
            let stored = max(associationWeights[key]?[otherKey] ?? 0, weight)
            associationWeights[key, default: [:]][otherKey] = stored
            associationWeights[otherKey, default: [:]][key] = stored
            let whisper = configuration.enabled
                ? Self.affectiveSpreadMaxWhisper * Self.affectiveCongruence(source, node)
                : 0
            node.activation = (node.activation + input * stored * 0.18 * (1 + whisper)).clamped01()
            node.salience = (node.salience + input * stored * 0.10).clamped01()
            nodesByKey[otherKey] = node
            boosted.append((otherKey, stored))
        }
        let workspaceItems = max(0, configuration.maximumWorkspaceItems)
        let associationCap = workspaceItems > Int.max / 4 ? Int.max : workspaceItems * 4
        if boosted.count > associationCap {
            let keep = Set(boosted.sorted { lhs, rhs in
                if lhs.weight != rhs.weight { return lhs.weight > rhs.weight }
                return lhs.key < rhs.key
            }
            .prefix(associationCap)
            .map(\.key))
            for (otherKey, _) in boosted where !keep.contains(otherKey) {
                associationWeights[key]?.removeValue(forKey: otherKey)
                associationWeights[otherKey]?.removeValue(forKey: key)
            }
        }
    }

    private func associationWeight(
        source: CognitiveNode,
        target: CognitiveNode,
        event: CognitiveEvent,
        sourceTokens: Set<String>,
        targetTokens: Set<String>
    ) -> Double {
        var weight = 0.0
        if source.subjectReference.type == target.subjectReference.type {
            weight += 0.12
        }
        let sharedMetadataKeys = ["sessionId", "runId", "executionId", "toolName", "surface"]
        for key in sharedMetadataKeys {
            if let lhs = event.metadata[key], let rhs = target.metadata[key], lhs == rhs {
                weight += 0.22
            }
        }
        if !sourceTokens.isEmpty, !targetTokens.isEmpty {
            let overlap = sourceTokens.intersection(targetTokens)
            let denominator = max(1, min(sourceTokens.count, targetTokens.count))
            weight += min(0.5, Double(overlap.count) / Double(denominator) * 0.5)
        }
        return (weight).clamped01()
    }

    func associationReasons(from: CognitiveNode, to: CognitiveNode) -> [String] {
        var reasons: [String] = []
        if from.subjectReference.type == to.subjectReference.type {
            reasons.append("subject-type")
        }
        for key in ["sessionId", "runId", "executionId", "toolName", "surface"] {
            if from.metadata[key] == to.metadata[key], from.metadata[key] != nil {
                reasons.append(key)
            }
        }
        if !significantTokens(in: from.summary).isDisjoint(with: significantTokens(in: to.summary)) {
            reasons.append("summary-token-overlap")
        }
        return reasons
    }

    private func significantTokens(in text: String) -> Set<String> {
        if let known = Self.significantTokensByText.withLock({ $0[text] }) { return known }
        let stop: Set<String> = [
            "about", "after", "also", "because", "from", "should", "that",
            "this", "with", "will", "your", "nativeagent",
        ]
        let cleaned = text.lowercased().map { char -> Character in
            char.isLetter || char.isNumber ? char : " "
        }
        let tokens = Set(String(cleaned)
            .split(separator: " ")
            .map(String.init)
            .filter { $0.count >= 4 && !stop.contains($0) })
        Self.significantTokensByText.withLock { cache in
            if cache.count >= 4096 { cache.removeAll(keepingCapacity: true) }
            cache[text] = tokens
        }
        return tokens
    }

    func associationTokens(for node: CognitiveNode) -> Set<String> {
        if node.subjectReference.isChatTurn { return significantTokens(in: node.summary) }
        return significantTokens(in: [
            node.summary,
            node.subjectReference.label ?? node.subjectReference.id,
        ].joined(separator: " "))
    }
}
