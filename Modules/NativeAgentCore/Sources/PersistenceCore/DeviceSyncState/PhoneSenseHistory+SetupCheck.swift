import Foundation
import NativeAgentShared
// Blueprint: | `PhoneSenseHistory+SetupCheck.swift` | When the phone last found its sense setup unchanged, kept beside the setup it speaks of |

extension PhoneSenseHistory {
    private static let checkWrittenEvery: TimeInterval = freshFor / 3

    static let checkPath = "mobile/sense-setup-check.json"
    public static func setupCheckURL(_ root: URL) -> URL { root.appendingPathComponent(checkPath) }

    private struct Checks: Codable, Equatable, Sendable {
        var devices: [String: PhoneSenseSetupCheck]?
    }

    private static func savedCheck(_ root: URL) -> Kept<Checks> { .at(setupCheckURL(root), empty: Checks(), form: .json()) }

    public static func setupCheckedAt(_ root: URL, setups: [PhoneSenseEvent]) -> Date? {
        guard let device = setups.first?.device, let check = try? savedCheck(root).read(.startOver).devices?[device] else { return nil }
        return check.revision == PhoneSenseSetupCheck.revision(of: setups) ? check.at : nil
    }

    public static func confirmedAt(_ setup: PhoneSenseEvent, checkedAt: Date?) -> Date { max(setup.timestamp, checkedAt ?? setup.timestamp) }

    package static func confirmSetup(_ metadata: [String: String]?, device: String, dataRoot: URL, now: Date = Date()) throws {
        guard let check = PhoneSenseSetupCheck(metadata: metadata), check.at <= now.addingTimeInterval(60) else { return }
        let events = try read(dataRoot)
        let setups = Latest(events, device: device).orderedSetups
        guard !setups.isEmpty, check.revision == PhoneSenseSetupCheck.revision(of: setups) else { return }
        if let saved = setupCheckedAt(dataRoot, setups: setups), check.at < saved.addingTimeInterval(checkWrittenEvery) { return }
        let devices = Set(events.compactMap(\.device))
        try savedCheck(dataRoot).edit(.startOver) { saved in
            var current = saved.devices?.filter { devices.contains($0.key) } ?? [:]
            current[device] = check
            saved.devices = current
        }
    }
}
