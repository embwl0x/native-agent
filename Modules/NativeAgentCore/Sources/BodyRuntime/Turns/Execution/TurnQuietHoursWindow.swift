import SenseCore
import Foundation
import PersistenceCore
import NativeAgentCore
// Blueprint: | `TurnQuietHoursWindow.swift` | Read local quiet hours with checked input |


public struct TurnQuietHoursWindow: Sendable, Equatable {
    public let startHour: Int
    public let endHour: Int

    public init?(startHour: Int, endHour: Int) {
        guard (0...23).contains(startHour), (0...23).contains(endHour),
              startHour != endHour else { return nil }
        self.startHour = startHour
        self.endHour = endHour
    }

    public func contains(hour: Int) -> Bool {
        if startHour < endHour { return hour >= startHour && hour < endHour }
        return hour >= startHour || hour < endHour
    }

    public func end(after date: Date) -> Date? {
        var components = DateComponents()
        components.hour = endHour; components.minute = 0; components.second = 0
        return Calendar.current.nextDate(after: date, matching: components, matchingPolicy: .nextTime)
    }

    public static func checkedRead(dataRoot: URL) throws -> TurnQuietHoursWindow? {
        do {
            let window = try readPreferences(dataRoot: dataRoot)
            RepairOwed.settle(dataRoot, operation: "clock.quiet_hours", evidence: .init(source: "user_prefs.json", id: "quiet_hours"))
            return window
        } catch {
            reportUnavailable(error, dataRoot: dataRoot)
            throw error
        }
    }

    public static func write(_ window: TurnQuietHoursWindow?, dataRoot: URL) throws {
        let url = dataRoot.appendingPathComponent("user_prefs.json")
        try CredentialFileLock.withLock(url) {
            let read = Result { try preferences(at: url) }
            var root = (try? read.get()) ?? [:]
            let validation = Result { _ = try quietHours(read.get()) }
            root["quiet_hours"] = window.map { .object(["start": .int(Int64($0.startHour)), "end": .int(Int64($0.endHour))]) }
            let bytes = try JSONValue.object(root).serializedData(pretty: true)
            try DurableFiles.writeDataAtomicDurable(bytes, to: url, replacingDamaged: (try? validation.get()) == nil)
        }
        RepairOwed.settle(dataRoot, operation: "clock.quiet_hours", evidence: .init(source: "user_prefs.json", id: "quiet_hours"))
    }

    private static func readPreferences(dataRoot: URL) throws -> TurnQuietHoursWindow? {
        let url = dataRoot.appendingPathComponent("user_prefs.json")
        return try quietHours(preferences(at: url))
    }

    private static func preferences(at url: URL) throws -> [String: JSONValue] {
        do {
            guard case .object(let root) = try JSONValue.parse(Data(contentsOf: url)) else {
                throw unavailable("The preferences are not an object.")
            }
            return root
        } catch let error as CocoaError where error.isFileAbsent { return [:] }
        catch let error as ToolFailureError { throw error }
        catch { throw unavailable(error.localizedDescription) }
    }

    private static func quietHours(_ root: [String: JSONValue]) throws -> TurnQuietHoursWindow? {
        guard let value = root["quiet_hours"] else { return nil }
        guard case .object(let quiet) = value,
              let start = intValue(quiet["start"]), let end = intValue(quiet["end"]),
              let window = TurnQuietHoursWindow(startHour: start, endHour: end) else {
            throw unavailable("quiet_hours requires distinct integer start/end hours from 0 through 23.")
        }
        return window
    }

    private static func unavailable(_ reason: String) -> ToolFailureError {
        ToolFailureError("Quiet hours are unavailable: \(reason) Set them again with quiet_hours.set, or quiet_hours.clear, so held deliveries can be decided.",
            effects: .none, owner: "user_prefs.json", code: "quiet_hours_unavailable", recovery: .repair)
    }

    private static func reportUnavailable(_ error: Error, dataRoot: URL) {
        RepairOwed.owe(dataRoot, id: UUID().uuidString, kind: .run, operation: "clock.quiet_hours",
            owner: "user_prefs.json", words: error.localizedDescription,
            nextCall: ToolFailureError.call("app", ["action": .string("quiet_hours.clear")]))
    }

    private static func intValue(_ raw: JSONValue?) -> Int? {
        guard case .int(let value)? = raw else { return nil }
        return Int(exactly: value)
    }
}
