import Foundation
import Darwin
import NativeAgentCore
import PersistenceCore
import NativeAgentShared
import SenseCore
// Blueprint: | `MacOperationContext.swift` | Stack-local Mac operation context and scoped refinements |

public struct MacOperationContext: Sendable {
    public var appCapture: SenseAppReadCapture?
    public var readContent: OwnedProgramRunner.ReadContent?
    public var deadline: ContinuousClock.Instant?
    public var life: TurnDeadline?
    public var observationMode: MacObservationMode = .interactive
    public var driver: MacDriverBinding?
    public var background = false
    package var phoneWriteAppend: Bool?
    var inputStartCounts = (requested: 0, recovery: 0)
    var holdsAcrossCalls = false
    var axSession: MacControl.AXSession?
    var axTargets: MacAXTargets?
    var capture: MacSightCaptureBinding?
    var textRestore: MacTextRestore?
    var textDeedStop: URL?
    public var frameSource = "direct"
    public var batchFrames: [String: MacLookFrame]?
    var batchImages: [String: (id: String, geometry: MacScreenViewGeometry)]?
    var nativeSurfaceApp: String?
    var nativeSurfaceLabel: String?
    var foregroundRequested = false
    var typedJustBefore: String?
    var requiredFrontPid: Int32?
    var afterOwnStep = false
    var sightedHandWindow: MacAXWindowIdentity?
    var requiredFrontWindow: Int?
    var holdsActSerial = false
    var restoring: MacForegroundSnapshot?
    package var foregroundRestoreHost: (@Sendable () async throws -> any MacControlClient)?
    public var dataRoot: URL
    var looking = false
    public internal(set) var seesAsPerson = false
    var readDeadline: Date?
    var preparingRenderer = false
    public var handsBack = false
    var evidence: MacAXAttributeRead.Evidence?
    var attributeGaps: MacAXAttributeRead.AttributeGaps?

    public init(dataRoot: URL = defaultDataRoot(), deadline: ContinuousClock.Instant? = nil,
                observationMode: MacObservationMode = .interactive) {
        self.dataRoot = dataRoot
        self.deadline = deadline
        self.observationMode = observationMode
    }

    public var expired: Bool { deadline.map { ContinuousClock.now >= $0 } == true }
    public var waitBudget: OperationWaitBudget { .init(deadline: deadline) }
    public var cancellationError: any Error { waitBudget.cancellationError }
    var wallDate: Date? {
        guard let deadline else { return nil }
        let remaining = ContinuousClock.now.duration(to: deadline).components
        return Date().addingTimeInterval(Double(remaining.seconds) + Double(remaining.attoseconds) * 1e-18)
    }

    func with<Value>(_ key: WritableKeyPath<Self, Value>, _ value: Value) -> Self {
        var next = self
        next[keyPath: key] = value
        return next
    }

    func settling() -> Self {
        var next = self
        next.deadline = nil
        next.readDeadline = nil
        return next
    }

    public func holding<Value, Result>(_ key: WritableKeyPath<Self, Value>, _ value: Value,
                                _ body: (Self) throws -> Result) rethrows -> Result {
        var next = self
        next[keyPath: key] = value
        return try body(next)
    }

    public func holding<Value, Result>(_ key: WritableKeyPath<Self, Value>, _ value: Value,
                                isolation: isolated (any Actor)? = #isolation,
                                _ body: (Self) async throws -> Result) async rethrows -> Result {
        var next = self
        next[keyPath: key] = value
        return try await body(next)
    }
}
