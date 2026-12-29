import CoreGraphics
import Foundation
import Synchronization
import NativeAgentCore
import PersistenceCore
// Blueprint: | `MacSightCaptureBinding.swift` | `MacSightCaptureBinding`: what one look holds from its first read to its last: the window from the moment it is picked, its page as the walk met it, the walk, the native targets, the masked picture, what it will record once its window has passed and whether they are all still current |

final class MacSightCaptureBinding: Sendable {

    struct Observation: Sendable {
        let capturedAt: Date
        let inputFocus: MacAXWindowIdentity.Focus?
        let handoffGeneration: UInt64
    }

    let frameID: String
    private struct State {
        var validate: (@Sendable () async -> Bool)?
        var read: (read: MacAXRead, seam: [String: JSONValue])?
        var compiledPercept: MacLookPercept?
        var axSessions: [ObjectIdentifier: MacControl.AXSession] = [:]
        var root: MacAXNativeElementIdentity?
        var sightedWindow: MacAXWindowIdentity?
        var picture: (image: CGImage, capture: MacImageCapture?)?
        var viewID: String?
        var answerRead = false
        var observation: Observation?
        var nativeTargets: [[Int]: MacFourVerbs.NativeTarget] = [:]
        var page: MacWindowPage?
        var records: [@Sendable () -> Void] = []
    }
    private let state = Mutex(State())
    func axSession(for owner: ObjectIdentifier) -> MacControl.AXSession? {
        state.withLock { $0.axSessions[owner] }
    }
    func retainAXSession(_ session: MacControl.AXSession) -> MacControl.AXSession {
        state.withLock { state in
            if let held = state.axSessions[session.owner] { return held }
            state.axSessions[session.owner] = session
            return session
        }
    }
    let file: MacFourVerbs.FileLanding?
    init(frameID: String, file: MacFourVerbs.FileLanding? = nil) {
        self.frameID = frameID
        self.file = file
    }
    var walked: (read: MacAXRead, seam: [String: JSONValue])? {
        get { state.withLock { $0.read } }
        set { state.withLock { $0.read = newValue; $0.compiledPercept = nil } }
    }
    var percept: MacLookPercept? {
        get { state.withLock { $0.compiledPercept } }
        set { state.withLock { $0.compiledPercept = newValue } }
    }
    var root: MacAXNativeElementIdentity? {
        get { state.withLock { $0.root } }
        set { state.withLock { $0.root = newValue } }
    }
    func startOver() {
        state.withLock { $0 = State(axSessions: $0.axSessions) }
    }
    func hold(_ record: @escaping @Sendable () -> Void) {
        state.withLock { $0.records.append(record) }
    }
    func publish() {
        let records = state.withLock { state in
            defer { state.records = [] }
            return state.records
        }
        for record in records { record() }
    }
    var window: MacAXWindowIdentity? {
        get { state.withLock { $0.sightedWindow } }
        set { state.withLock { $0.sightedWindow = newValue } }
    }
    var answerRead: Bool {
        get { state.withLock { $0.answerRead } }
        set { state.withLock { $0.answerRead = newValue } }
    }
    var nativeTargets: [[Int]: MacFourVerbs.NativeTarget] {
        get { state.withLock { $0.nativeTargets } }
        set { state.withLock { $0.nativeTargets = newValue } }
    }
    var page: MacWindowPage? {
        get { state.withLock { $0.page } }
        set { state.withLock { $0.page = newValue } }
    }
    var observation: Observation? {
        get { state.withLock { $0.observation } }
        set { state.withLock { $0.observation = newValue } }
    }
    var viewID: String? {
        get { state.withLock { $0.viewID } }
        set { state.withLock { $0.viewID = newValue } }
    }
    var picture: (image: CGImage, capture: MacImageCapture?)? {
        get { state.withLock { $0.picture } }
        set { state.withLock { $0.picture = newValue } }
    }
    var maskedImage: CGImage? { picture?.image }
    func confirm(validate: @escaping @Sendable () async -> Bool = { true }) {
        state.withLock { $0.validate = validate }
    }
    func isCurrent() async -> Bool {
        let check = state.withLock { $0.validate }
        return await check?() ?? false
    }
}
