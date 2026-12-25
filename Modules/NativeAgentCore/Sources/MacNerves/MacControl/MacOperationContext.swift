import Foundation
import Darwin
import CoreGraphics
import ApplicationServices
import Synchronization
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
    var seat: MacSeat?
    private let ownWindows = MacLiveWindows()
    var liveWindows: MacLiveWindows { seat?.live ?? ownWindows }
    var readsUntil: Date? { readDeadline ?? wallDate }
    package var phoneWriteAppend: Bool?
    var inputStartCounts = (requested: 0, recovery: 0)
    var actBegan: TimeInterval?
    var session: String?
    var holdsAcrossCalls = false
    var axSession: MacControl.AXSession?
    var axTargets: MacAXTargets?
    var capture: MacSightCaptureBinding?
    var actSight: MacFourVerbs.SightCarry?
    package var actAfter: MacFourVerbs.ActAfter?
    package var actWindow: MacAXWindowIdentity?
    var actStepNumber: Int?
    var sentInput: MacFourVerbs.SentInput?
    var movement: MacFourVerbs.Movement?
    var reaching = false
    var keyBurst: MacFourVerbs.KeyBurst?
    var attentionSight: (@Sendable (MacOperationContext) async -> String?)?
    package var observingActResult = false
    var defersActPicture = false
    package var picturedLater = false
    var structuralOnlyActRead = false
    package var opportunisticActPixels = false
    package func confirmedWindowImage() async -> (image: CGImage?, capture: MacImageCapture?) {
        guard let capture, let picture = capture.picture else { return (nil, nil) }
        return (await capture.isCurrent() ? picture.image : nil, picture.capture)
    }
    var textRestore: MacTextRestore?
    var textDeedStop: URL?
    public var frameSource = "direct"
    public var batchFrames: [String: MacLookFrame]?
    var batchImages: [String: (id: String, geometry: MacScreenViewGeometry)]?
    var nativeSurfaceApp: String?
    var nativeSurfaceLabel: String?
    var typedJustBefore: String?
    var afterOwnStep = false
    var sightedHandWindow: MacAXWindowIdentity?
    var pointerPath: MacFourVerbs.PointerPath?
    var keyFocus: MacFourVerbs.KeyFocus?
    var holdsActSerial = false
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

    package func startingAct() -> Self {
        with(\.actBegan, ProcessInfo.processInfo.systemUptime)
    }

    func deliveringInput(toSystem: Bool) -> Self? {
        if toSystem || seat == nil { return actWindow == nil ? with(\.seat, nil) : nil }
        return self
    }

    var actsBehind: Bool { seat?.behind ?? background }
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

    func recording(_ record: @escaping @Sendable () -> Void) {
        if let capture { capture.hold(record) } else { record() }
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
