import DeskCore
import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `Parts+Schedule.swift` | The clock's own reading of a part's or sense's schedule wake: checked before it is on, each part's declared to the clock on its own, and the next time promised only once the clock holds it |

extension Parts {
    static let schedulePrefix = "schedule:"

    static func nextWake(_ signal: String, after date: Date = Date(), zone: TimeZone = .current) throws -> (rhythm: JSONValue, next: Date) {
        let expression = String(signal.dropFirst(schedulePrefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
        let given: [String: JSONValue] = ["type": .string("cron"), "expression": .string(expression)]
        do {
            let next = try SchedulerJobNormalizer.checkedNextOccurrence(given, after: date, zone: zone)
            guard let rhythm = try SchedulerJobNormalizer.rhythm(.object(given), zone: zone) else {
                throw PartError.invalid("the clock did not accept its rhythm.")
            }
            return (rhythm, next)
        } catch {
            throw PartError.invalid("wake \(signal) names no time the clock can keep: \(error.localizedDescription) "
                + "Write schedule:<minute hour day month weekday>, such as schedule:0 9 * * 1-5 for 9 AM on weekdays in the Mac's time zone.")
        }
    }

    static func checkedWakes(_ signals: [String]) throws -> [(wake: String, next: Date)] {
        try signals.filter { $0.hasPrefix(schedulePrefix) }.map { ($0, try nextWake($0).next) }
    }

    static func scheduleReceipt(_ id: String, _ signals: [String], in receipt: [String: JSONValue], dataRoot: URL) async -> [String: JSONValue] {
        let declared = signals.filter { $0.hasPrefix(schedulePrefix) }
        guard !declared.isEmpty else { return receipt }
        await declareTimes(dataRoot: dataRoot)
        var receipt = receipt, words = [string(receipt, "detail")].compactMap { $0 }
        let held: [(wake: String, next: Date)]
        do { held = try await scheduledWakes(id, dataRoot: dataRoot).filter { declared.contains($0.wake) } }
        catch {
            receipt["next_wakes_error"] = .string(error.localizedDescription)
            receipt["detail"] = .string((words + ["When it next wakes is unknown: the clock did not read."]).joined(separator: " "))
            return receipt
        }
        let missing = declared.filter { signal in !held.contains { $0.wake == signal } }
        if let first = held.map({ $0.next }).min() {
            receipt["next_wakes"] = nextWakes(held)
            words.append("It next wakes " + wakeWords(first) + ".")
        }
        if !missing.isEmpty {
            receipt["not_on_clock"] = .array(missing.map(JSONValue.string))
            words.append("The clock does not hold \(missing.joined(separator: ", ")), so nothing wakes it then; its page says why.")
        }
        receipt["detail"] = .string(words.joined(separator: " "))
        return receipt
    }

    static func declareTimes(dataRoot root: URL) async {
        let clock = OneClock.at(root), zone = TimeZone.current
        var declared: [OneClock.Time] = [], unread: String?
        do { declared = try await clock.times(owner: "part") } catch { unread = error.localizedDescription }
        let files: [AbilityStore.File]
        do { files = try AbilityStore(dataRoot: root).files(includeProposals: false) }
        catch { return nativeLog("[wake] schedules stay as the clock holds them: abilities do not read (%@)", error.localizedDescription) }
        var wanted: Set<String> = []
        for file in files {
            for signal in file.wakes where signal.hasPrefix(schedulePrefix) {
                let id = "part:\(file.id):\(signal.dropFirst(schedulePrefix.count))"
                do {
                    let time = try nextWake(signal, zone: zone)
                    wanted.insert(id)
                    if let unread { throw PartError.invalid("the clock did not read: " + unread) }
                    if !declared.contains(where: { $0.id == id }) {
                        try await clock.declare(.init(id: id, rhythm: time.rhythm, next: time.next, zone: zone,
                                                      payload: .object(["part": .string(file.id), "signal": .string(signal)])))
                    }
                } catch { nativeLog("[wake] the clock does not hold %@ for %@: %@", signal, file.id, error.localizedDescription) }
            }
        }
        for time in declared where !wanted.contains(time.id) {
            do { try await clock.withdraw(time.id) }
            catch { nativeLog("[wake] %@ stays on the clock with nothing to wake: %@", time.id, error.localizedDescription) }
        }
        if wanted != Set(declared.map(\.id)) { NotificationCenter.default.post(name: AbilityStore.lastRunDidChange, object: nil) }
    }

    static func nextWakes(_ wakes: [(wake: String, next: Date)]) -> JSONValue {
        .array(wakes.map { .object(["wake": .string($0.wake), "at": .string(NativeTimestampFormat.plainZulu($0.next))]) })
    }

    static func wakeWords(_ date: Date) -> String { date.formatted(date: .abbreviated, time: .shortened) }

    static func scheduledWakes(_ id: String, dataRoot: URL) async throws -> [(wake: String, next: Date)] {
        try await OneClock.at(dataRoot).times(owner: "part").compactMap { time in
            let payload = time.payload?.objectValue
            guard payload?["part"] == .string(id), let signal = payload?["signal"]?.stringValue else { return nil }
            return (signal, time.next)
        }
    }
}
