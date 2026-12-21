import NativeAgentCore
import Synchronization
// Blueprint: | `Turn+Mac.swift` | Per-turn Mac continuation, authority and operation context projection |

private enum MacContinuationPart: TurnPart { static let unset: MacWorkContinuation? = nil }
private enum FullMacAdmittedPart: TurnPart { static let unset: Bool = false }
private enum MacActSightPart: TurnPart { static let unset: MacFourVerbs.SightCarry? = nil }
private enum InjectionCapabilityPart: TurnPart { static let unset: MacInjectionCapability? = nil }

final class MacForegroundPart: TurnPart, Sendable {
    static let unset: MacForegroundPart? = nil
    typealias Lease = (snapshot: MacForegroundSnapshot, target: Int32, context: MacOperationContext)
    struct State {
        var closed = false
        var lease: Lease?
    }
    let state = Mutex(State())
    let turnID: String

    init(turnID: String) { self.turnID = turnID }

    func hold(_ snapshot: MacForegroundSnapshot, target: Int32, context: MacOperationContext) -> Bool {
        state.withLock { state in
            guard !state.closed else { return false }
            if let held = state.lease, held.target == snapshot.app.processIdentifier,
               held.context.driver?.generation == context.driver?.generation {
                state.lease?.target = target
            } else {
                let settlement = context.settling().with(\.life, nil).with(\.textDeedStop, nil)
                state.lease = (snapshot, target, settlement)
            }
            return true
        }
    }
}

extension Turn {
    var macForeground: MacForegroundPart? {
        guard let part = self[MacForegroundPart.self], part.turnID == id else { return nil }
        return part
    }

    package func openingMacForeground() -> Turn {
        var turn = self
        turn[MacForegroundPart.self] = MacForegroundPart(turnID: id)
        turn[MacActSightPart.self] = MacFourVerbs.SightCarry()
        return turn
    }

    var macActSight: MacFourVerbs.SightCarry? { self[MacActSightPart.self] }

    package var macForegroundAuthority: Turn? {
        guard macForeground != nil else { return nil }
        var turn = self
        turn[MacForegroundPart.self] = nil
        return turn
    }

    public var macContinuation: MacWorkContinuation? {
        get { self[MacContinuationPart.self] }
        set { self[MacContinuationPart.self] = newValue }
    }
    public var fullMacAdmitted: Bool {
        get { self[FullMacAdmittedPart.self] }
        set { self[FullMacAdmittedPart.self] = newValue }
    }
    public var injectionCapability: MacInjectionCapability? {
        get { self[InjectionCapabilityPart.self] }
        set { self[InjectionCapabilityPart.self] = newValue }
    }
}

extension Turn {
    func holding<Value, Result>(_ key: WritableKeyPath<Self, Value>, _ value: Value,
                                isolation: isolated (any Actor)? = #isolation,
                                _ body: (Self) async throws -> Result) async rethrows -> Result {
        try await body(with(key, value))
    }
}
