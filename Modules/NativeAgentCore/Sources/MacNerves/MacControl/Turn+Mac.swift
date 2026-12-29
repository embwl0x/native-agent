import NativeAgentCore
// Blueprint: | `Turn+Mac.swift` | Per-turn Mac continuation, authority and operation context projection, the room the hand found (`MacRoom`) |

private enum MacContinuationPart: TurnPart { static let unset: MacWorkContinuation? = nil }
private enum FullMacAdmittedPart: TurnPart { static let unset: Bool = false }
private enum MacActSightPart: TurnPart { static let unset: MacFourVerbs.SightCarry? = nil }
private enum MacOpenMenusPart: TurnPart { static let unset: MacOpenMenus? = nil }
private enum MacWindowHolderPart: TurnPart { static let unset: MacWindowHolder? = nil }
private enum MacRoomPart: TurnPart { static let unset: MacRoom? = nil }
private enum InjectionCapabilityPart: TurnPart { static let unset: MacInjectionCapability? = nil }

extension Turn {
    package func openingMacSight() -> Turn {
        var turn = self
        turn[MacActSightPart.self] = MacFourVerbs.SightCarry()
        return turn
    }

    package mutating func openMacMenus() -> (@Sendable () -> Void)? {
        guard macMenus?.turnID != id else { return nil }
        let menus = MacOpenMenus(turnID: id)
        self[MacOpenMenusPart.self] = menus
        return { menus.settle(closing: true) }
    }

    package mutating func openMacWindows(as name: String, answersUser: Bool) -> (@Sendable () -> Void)? {
        guard macWindows?.turnID != id else { return nil }
        let windows = MacWindowHolder(turnID: id, name: name, answersUser: answersUser)
        self[MacWindowHolderPart.self] = windows
        return { windows.settle() }
    }

    package mutating func openMacRoom() {
        if macRoom?.turnID != id { self[MacRoomPart.self] = MacRoom(turnID: id) }
    }

    package var macRoom: MacRoom? { self[MacRoomPart.self] }

    var macWindows: MacWindowHolder? { self[MacWindowHolderPart.self] }

    var macMenus: MacOpenMenus? { self[MacOpenMenusPart.self] }

    var macActSight: MacFourVerbs.SightCarry? { self[MacActSightPart.self] }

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
