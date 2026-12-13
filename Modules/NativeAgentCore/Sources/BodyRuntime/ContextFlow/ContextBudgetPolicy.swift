import Synchronization
import Foundation
import NativeAgentCore
import ProviderRouting
import os
// Blueprint: | `ContextBudgetPolicy.swift` | Resolve model-window budgets for replay, recall and context packets |

public enum ContextBudgetPolicy {


    package static let charactersPerToken = 3.2

    package static let transcriptCharactersPerToken = 2.5

    package static let inputCeilingTokens = 200_000

    package static func inputTokens(windowTokens: Int, outputTokens: Int) -> Int {
        min(physicalInputTokens(windowTokens: windowTokens, outputTokens: outputTokens), inputCeilingTokens)
    }

    package static func physicalInputTokens(windowTokens: Int, outputTokens: Int) -> Int {
        let window = max(0, windowTokens)
        let output = max(0, outputTokens)
        return window > output ? window - output : 0
    }

    static let combinedUtilizationFraction = 0.25

    static let floorWindowTokens = 32_768

    static let referenceFloorTotalCharacters =
        22_000 + (5 * (1_200 + memoryRowOverheadChars)) + 4_000

    static let maximumMemoryBlockCharacters = 24_000
    static let maximumRelevantCharacters = 24_000
    static let maximumCapsuleCharacters = 8_000
    static let maximumPacketCharacters = 32_000
    static let maximumPacketExpandedCharacters = 48_000
    static let maximumPacketPostMandatoryReserve = 40_000

    static let maximumRowScale = 4.0

    static let memoryRowOverheadChars = 64

    static let baseRecallRowLimit = 5
    package static let wideRecallRowLimit = 12
    static let wideRecallWindowTokens = 120_000


    package static let packetAtomExpandThresholdChars = 400


    public struct Floors: Sendable {
        public let relevantChars: Int
    }

    static let floors = Floors(
        relevantChars: 2_400
    )

    static let floorCapsuleChars = 4_000
    static let floorPacketChars = 6_000
    static let floorPacketExpandedChars = 24_000
    static let floorPacketPostMandatoryReserve = 4_000


    public struct Resolved: Sendable {
        public let relevantChars: Int

        public let recallRowLimit: Int
        public let memoryRowChars: Int
        public let memoryBlockChars: Int

        public let capsuleChars: Int

        public let packetChars: Int
        public let packetExpandedChars: Int
        public let packetPostMandatoryReserve: Int

        public let windowTokens: Int?
        public let isDerived: Bool
    }

    public static func derivedCharacterAllowance(windowTokens: Int) -> Int {
        Int(Double(windowTokens) * charactersPerToken * combinedUtilizationFraction)
    }

    public static func windowTokens(
        forModel modelID: String?,
        providerID: String? = nil,
        dataRoot: URL? = nil
    ) -> Int? {
        guard let raw = modelID?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else { return nil }
        return ProviderRouting.verifiedContextLength(forModel: raw, providerID: providerID, dataRoot: dataRoot)
    }


    public static func resolve(turn: Turn, dataRoot: URL?) throws -> Resolved {
        guard let admission = turn.admission,
              !admission.model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !admission.provider.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ProviderRoutingError.configurationFailed("Admit this turn's provider and model before preparing its context.")
        }
        return try resolve(windowTokens: admission.capabilities?.contextLength)
    }

    private static let resolvedGeneration = Mutex<Resolved?>(nil)

    public static func resolve(windowTokens: Int?) throws -> Resolved {
        guard let windowTokens, windowTokens > 0 else {
            throw ProviderRoutingError.configurationFailed(
                "The selected model's context window is unavailable. Refresh its catalog in Providers before preparing this turn.")
        }
        guard windowTokens > floorWindowTokens else {
            return floorBudget(floors: floors, windowTokens: windowTokens)
        }
        return resolvedGeneration.withLock { generation in
            if let generation, generation.windowTokens == windowTokens { return generation }
            let resolved = deriveBudget(windowTokens: windowTokens)
            generation = resolved
            return resolved
        }
    }

    private static func deriveBudget(windowTokens: Int) -> Resolved {
        let allowance = derivedCharacterAllowance(windowTokens: windowTokens)
        let scale = max(1.0, Double(allowance) / Double(referenceFloorTotalCharacters))
        let rowScale = min(scale, maximumRowScale)

        let recallRowLimit = windowTokens >= wideRecallWindowTokens
            ? wideRecallRowLimit
            : baseRecallRowLimit
        let floorMemoryRowChars = UserMDAutogenMarkers.recallFloorRowCharacters
        let memoryRowChars = min(
            grow(floorMemoryRowChars, rowScale),
            max(
                floorMemoryRowChars,
                (maximumMemoryBlockCharacters / recallRowLimit) - memoryRowOverheadChars
            )
        )

        return Resolved(
            relevantChars: min(maximumRelevantCharacters, grow(floors.relevantChars, scale)),
            recallRowLimit: recallRowLimit,
            memoryRowChars: memoryRowChars,
            memoryBlockChars: min(
                maximumMemoryBlockCharacters,
                recallRowLimit * (memoryRowChars + memoryRowOverheadChars)
            ),
            capsuleChars: min(maximumCapsuleCharacters, grow(floorCapsuleChars, scale)),
            packetChars: min(maximumPacketCharacters, grow(floorPacketChars, scale)),
            packetExpandedChars: min(
                maximumPacketExpandedCharacters,
                grow(floorPacketExpandedChars, scale)
            ),
            packetPostMandatoryReserve: min(
                maximumPacketPostMandatoryReserve,
                grow(floorPacketPostMandatoryReserve, scale)
            ),
            windowTokens: windowTokens,
            isDerived: true
        )
    }

    public static func resolve(
        model: String?,
        providerID: String? = nil,
        dataRoot: URL? = nil
    ) throws -> Resolved {
        try resolve(
            windowTokens: windowTokens(
                forModel: model, providerID: providerID, dataRoot: dataRoot
            )
        )
    }


    static func floorBudget(floors: Floors, windowTokens: Int?) -> Resolved {
        Resolved(
            relevantChars: floors.relevantChars,
            recallRowLimit: UserMDAutogenMarkers.recallFloorRows,
            memoryRowChars: UserMDAutogenMarkers.recallFloorRowCharacters,
            memoryBlockChars: UserMDAutogenMarkers.recallFloorCharacters,
            capsuleChars: floorCapsuleChars,
            packetChars: floorPacketChars,
            packetExpandedChars: floorPacketExpandedChars,
            packetPostMandatoryReserve: floorPacketPostMandatoryReserve,
            windowTokens: windowTokens,
            isDerived: false
        )
    }

    private static func grow(_ value: Int, _ scale: Double) -> Int {
        max(value, Int(Double(value) * scale))
    }
}
