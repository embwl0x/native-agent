import Synchronization
// Blueprint: | `ConversationPrefixTelemetrySink.swift` | Call-owned prefix measurement and tool weight publication |

public final class ConversationPrefixTelemetrySink: Sendable {
    private struct State {
        var value: ConversationPrefixTelemetrySnapshot?
        var pending: Task<ConversationPrefixTelemetrySnapshot, Never>?
        var weight: ToolContractWeight.Measurement?
    }
    private let state = Mutex(State())

    public let marksRequestShapeUnmeasured: Bool

    /// A permanently empty shared sink safely detaches secondary calls from parent receipts.
    public static let unmeasuredRequestShape =
        ConversationPrefixTelemetrySink(marksRequestShapeUnmeasured: true)

    public init(marksRequestShapeUnmeasured: Bool = false) {
        self.marksRequestShapeUnmeasured = marksRequestShapeUnmeasured
    }

    public func set(_ snapshot: ConversationPrefixTelemetrySnapshot) {
        guard !marksRequestShapeUnmeasured else { return }
        state.withLock { $0.value = snapshot; $0.pending = nil }
    }

    /// Diagnostics can prepare beside the request. Receipt writers join this exact work before reading it; request construction never needs it.
    public func setPending(_ task: Task<ConversationPrefixTelemetrySnapshot, Never>) {
        guard !marksRequestShapeUnmeasured else { return }
        state.withLock { $0.value = nil; $0.pending = task }
    }

    public func resolved() async -> ConversationPrefixTelemetrySnapshot? {
        let task = state.withLock { $0.pending }
        if let task { return await task.value }
        return current
    }

    public var current: ConversationPrefixTelemetrySnapshot? {
        state.withLock { $0.value }
    }

    public func set(_ measurement: ToolContractWeight.Measurement) {
        guard !marksRequestShapeUnmeasured else { return }
        state.withLock { $0.weight = measurement }
    }

    public var toolWeight: ToolContractWeight.Measurement? {
        state.withLock { $0.weight }
    }
}
