import Foundation
// Blueprint: | `SomaticSignalBus.swift` | `SomaticSignalBus` actor; `observe`, `configure` |

public actor SomaticSignalBus {
    private var configuration: OrganismConfiguration
    private let observer: OrganismKernel
    private var deliveredEventKeys: Set<String> = []
    private var deliveredEventKeyOrder: [String] = []

    private static let maximumDeliveredEventKeys = 4_096
    private static let deliveredEventKeyEvictionBatch = 512

    public init(
        configuration: OrganismConfiguration = .disabled,
        observer: OrganismKernel
    ) {
        self.configuration = configuration
        self.observer = observer
    }

    public func configure(_ configuration: OrganismConfiguration) async {
        self.configuration = configuration
    }

    @discardableResult
    public func observe(_ event: CognitiveEvent) async -> SomaticSignal? {
        guard configuration.enabled else { return nil }
        let eventKey = event.deduplicationKey
        guard !deliveredEventKeys.contains(eventKey) else { return nil }
        guard let signal = CognitiveSomaticSignals.signal(
            from: event,
            id: UUID(),
            bounds: configuration.metadataBounds
        ) else {
            return nil
        }
        deliveredEventKeys.insert(eventKey)
        rememberDeliveredEventKey(eventKey)
        do {
            try await observer.ingest(signal, movesFeelings: CognitiveSomaticSignals.movesFeelings(signal.kind))
        } catch {
            deliveredEventKeys.remove(eventKey)
            return nil
        }
        return signal
    }

    private func rememberDeliveredEventKey(_ key: String) {
        deliveredEventKeyOrder.append(key)
        guard deliveredEventKeyOrder.count > Self.maximumDeliveredEventKeys else { return }
        let overflow = deliveredEventKeyOrder.count - Self.maximumDeliveredEventKeys
        let dropCount = min(
            deliveredEventKeyOrder.count,
            overflow + Self.deliveredEventKeyEvictionBatch
        )
        for stale in deliveredEventKeyOrder.prefix(dropCount) {
            deliveredEventKeys.remove(stale)
        }
        deliveredEventKeyOrder.removeFirst(dropCount)
    }
}
