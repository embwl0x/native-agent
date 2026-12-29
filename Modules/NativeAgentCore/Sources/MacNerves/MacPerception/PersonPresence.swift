import Foundation
import NativeAgentShared
import PersistenceCore

// Blueprint: | `PersonPresence.swift` | One Mac/phone presence; phone departure arms physical return, missing phone evidence stays unknown |
public enum PersonPresence {
    public static let phoneFreshFor = PhoneSenseHistory.freshFor
    public struct Reading: Sendable {
        public let line: String
        public let transition: (here: Bool, since: Date)?
    }

    package static func firstMovement(in events: [PhoneSenseEvent], after lastPersonInput: Date) -> PhoneSenseEvent? {
        events.compactMap { event -> (Date, PhoneSenseEvent)? in
            guard let began = event.movementBeganAt, began > lastPersonInput else { return nil }
            return (began, event)
        }.min { $0.0 < $1.0 }?.1
    }

    public static func read(dataRoot: URL, now: Date = Date()) -> Reading {
        let mac = MacPersonInput.presence()
        let lastPersonInput = MacPersonInput.lastInput
        var transition = MacPersonInput.presenceChange()
        var lines = [mac.here ? "at the computer (Mac input, \(Int(mac.seconds))s ago)"
            : "away from computer \(Int(mac.seconds / 60))m (Mac input)"]
        do {
            let observations = try PhoneSenseHistory.read(dataRoot)
            let crossings = try PhonePlaceHistory.read(dataRoot)
            let newest = (crossings.map(\.timestamp) + observations.map(\.timestamp)).max()
            func clock(_ date: Date) -> String { date.formatted(.iso8601) }
            func fresh(_ date: Date) -> Bool { (0...phoneFreshFor).contains(now.timeIntervalSince(date)) }
            let devices = Set(observations.filter { fresh($0.timestamp) }.compactMap(\.device)
                + crossings.filter { fresh($0.timestamp) }.compactMap(\.device))
            let history = PhoneSenseHistory.Latest(observations, device: devices.count == 1 ? devices.first : nil)
            guard devices.count <= 1, let device = history.device else {
                if devices.count > 1 { lines.append("phone unknown (several phones reporting)") }
                else if let newest { lines.append("phone unknown (last report \(clock(newest)))") }
                else { lines.append("phone unknown as of \(clock(now)) (never reported)") }
                return Reading(line: lines.joined(separator: "; "), transition: transition)
            }
            let senses = observations.filter { $0.device == device }
            let place = crossings.filter { $0.device == device }.max { $0.timestamp < $1.timestamp }
            if let place {
                lines.append(
                    """
                        phone \(place.transition == .left ? "left" : "at") \(String(reflecting: place.name)) at \(clock(place.timestamp)) (phone \
                        place\(fresh(place.timestamp) ? "" : ", last observation"))
                        """)
            }
            let latest = history.readings
            for source in PhoneSenseEvent.Source.allCases where source != .location {
                guard let event = latest[source], fresh(event.timestamp) else { continue }
                lines.append(PhoneSenseHistory.observationLine(event, now: now))
            }
            let latestSetup = history.orderedSetups
            let setupCheckedAt = PhoneSenseHistory.setupCheckedAt(dataRoot, setups: latestSetup)
            let needsSetup = latestSetup.filter { !($0.setup?.missing.isEmpty ?? false) }.map { setup in
                setup.source.title + (fresh(PhoneSenseHistory.confirmedAt(setup, checkedAt: setupCheckedAt)) ? ""
                    : " (when last reported, current setup unconfirmed)")
            }
            if !needsSetup.isEmpty {
                lines.append(
                    """
                        phone setup missing for \(needsSetup.joined(separator: ", ")); read app {page:\"pairing\",item:\"phone-senses\"} \
                        for the missing steps and phone senses guide
                        """)
            } else if latestSetup.count < PhoneSenseEvent.Source.allCases.count {
                lines.append("phone sense setup not fully reported; open the paired phone app, then read app {page:\"pairing\",item:\"phone-senses\"}")
            }
            let firstMovement = Self.firstMovement(in: senses, after: lastPersonInput)?.movementBeganAt
            if let settled = transition, !settled.here, let firstMovement, firstMovement < settled.since {
                transition = (false, firstMovement)
            }
            if let last = (senses.map(\.timestamp) + [place?.timestamp].compactMap { $0 }).max() {
                if !fresh(last) {
                    lines.append("phone unknown since \(clock(last)) (app {page:\"pairing\",item:\"phone-senses\"} reads last observations)")
                }
            }
            else { lines.append("phone unknown as of \(clock(now)) (never reported)") }
            if let motion = latest[.motion], fresh(motion.timestamp),
               let onset = motion.movementBeganAt, onset > lastPersonInput,
               let began = firstMovement, began <= onset {
                transition = (false, transition.flatMap { !$0.here ? min($0.since, began) : nil } ?? began)
                MacPersonInput.observeReturn(after: began)
                lines.append("away from computer inferred from phone \(motion.reportedValue)")
            }
            if history.setups[.charging]?.setup?.enabled != false, history.setups[.motion]?.setup?.enabled != false,
               let charging = latest[.charging], charging.value == "charging", charging.localNight == true,
               fresh(charging.timestamp), let motion = latest[.motion], motion.value == "stationary", motion.supportsPresenceInference, fresh(motion.timestamp),
               !mac.here {
                lines.append("probably asleep (inference: phone charging, phone stationary, phone-local night)")
            }
        } catch {
            lines.append("phone unknown (evidence unreadable: \(error.localizedDescription))")
        }
        return Reading(line: lines.joined(separator: "; "), transition: transition)
    }
}
