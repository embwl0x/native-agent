import DeskCore
import Foundation
import IOKit.ps
import NativeAgentCore
import PersistenceCore
import SenseCore
// Blueprint: | `BodyAwake.swift` | The body's own activity: for the app's life it is never napped and the Mac may still sleep; while a piece of work with an aim is going the Mac stays awake and the screen may sleep. Weighed again when the Desk is published, the unattended switch changes and any turn opens or closes, however it ended; each change is a beat that says what for, how long and on which power, and Diagnostics shows them |

actor BodyAwake {
    static let shared = BodyAwake()
    struct DidChange: BodySignal {}
    struct Change: Sendable {
        let at: Date
        let words: String
    }
    struct Hold: Sendable, Equatable {
        let work: [String]
        let onBattery: Bool

        var words: String { work.formatted(.list(type: .and)) + ", " + BodyAwake.power(onBattery) }
    }

    private static let organ = "body_awake"
    private static let shownChanges = 12
    private var life: (any NSObjectProtocol)?
    private var activity: (any NSObjectProtocol)?
    private var desk: (state: DeskState, root: URL)?
    private let weighing = LatestRead()
    private var hold: (kept: Hold, since: Date)?
    private var changes: [Change] = []

    var standing: (hold: Hold?, since: Date?, changes: [Change]) { (hold?.kept, hold?.since, changes) }

    func begin(dataRoot: URL) async {
        guard life == nil else { return }
        life = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep, reason: "The agent is running")
        await recall(dataRoot)
        for await _ in ChatTurnSteering.turnMoves(dataRoot: dataRoot) { await weigh() }
    }

    func keep(_ state: DeskState, dataRoot: URL) async {
        desk = (state, dataRoot)
        await weigh()
    }

    private func weigh() async {
        guard let desk else { return }
        _ = await weighing.read({ await Self.goingOn(desk.state, dataRoot: desk.root) }, publish: { settle($0) })
    }

    private static func goingOn(_ state: DeskState, dataRoot: URL) async -> [String] {
        let going = await WorkInHand.going(state, dataRoot: dataRoot, at: Date())
        let live = Set(ChatTurnSteering.liveSessions(dataRoot: dataRoot))
        let asked = going.filter { $0.step?.owedToPerson == true || live.contains($0.workSession) }
        if !asked.isEmpty || going.isEmpty { return asked.map(\.plainTitle) }
        let running = going.filter { !$0.isOwnWork || OwnWork.current == .whenever }
        guard !running.isEmpty else { return [] }
        return await UnattendedWork.allowed(dataRoot: dataRoot) ? running.map(\.plainTitle) : []
    }

    private func settle(_ work: [String]) {
        guard !work.isEmpty else {
            guard let held = hold else { return }
            if let activity { ProcessInfo.processInfo.endActivity(activity) }
            (activity, hold) = (nil, nil)
            let lasted = Duration.seconds(Date().timeIntervalSince(held.since)).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .wide, maximumUnitCount: 2))
            return note(.nothing, "This Mac may sleep again after " + lasted + " awake, " + Self.power(Self.onBattery) + ".")
        }
        let kept = Hold(work: work, onBattery: Self.onBattery)
        guard kept != hold?.kept else { return }
        if activity == nil { activity = ProcessInfo.processInfo.beginActivity(options: .userInitiated, reason: "Work is going") }
        hold = (kept, hold?.since ?? Date())
        note(.worked, "Keeping this Mac awake for " + kept.words + ".")
    }

    private func note(_ outcome: OrganPulse.Outcome, _ words: String) {
        changes = Array(([Change(at: Date(), words: words)] + changes).prefix(Self.shownChanges))
        OrganJudge.beat(Self.organ, outcome, note: words)
        NotificationCenter.default.post(DidChange())
    }

    private func recall(_ dataRoot: URL) async {
        let kept: [(outcome: String?, change: Change)]
        do {
            kept = try await ExperienceStore.at(dataRoot).details(.init(sources: ["body"], subjects: ["organ:" + Self.organ], kinds: ["beat"],
                                                                        limit: Self.shownChanges, newestFirst: true)).compactMap { detail in
                guard case .object(let row) = try JSONValue.parse(detail.row), let words = row["note"]?.stringValue else { return nil }
                return (row["outcome"]?.stringValue, Change(at: detail.at, words: words))
            }
        } catch { return nativeLog("What kept this Mac awake before could not be read: %@", error.localizedDescription) }
        let unended = changes.isEmpty && kept.first?.outcome == OrganPulse.Outcome.worked.rawValue
        changes = Array((changes + kept.map(\.change)).prefix(Self.shownChanges))
        if unended { note(.nothing, "This Mac may sleep again: the app closed while it was kept awake.") }
    }

    fileprivate static func power(_ onBattery: Bool) -> String { onBattery ? "on battery" : "on the charger" }

    static var onBattery: Bool {
        guard let snapshot = unsafe IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let source = unsafe IOPSGetProvidingPowerSourceType(snapshot)?.takeUnretainedValue() else { return false }
        return source as String == kIOPSBatteryPowerValue
    }
}
