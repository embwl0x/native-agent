import Foundation
import NativeAgentShared
// Blueprint: | `PhoneSenseHistory+SetupCheck.swift` | When the phone last found its sense setup unchanged, kept beside the setup it speaks of |

extension PhoneSenseHistory {
    private static let checkWrittenEvery: TimeInterval = freshFor / 3

    static let checkPath = "mobile/sense-setup-check.json"
    public static func setupCheckURL(_ root: URL) -> URL { root.appendingPathComponent(checkPath) }

    private static func savedCheck(_ root: URL) -> Kept<PhoneSenseSetupCheck?> { .at(setupCheckURL(root), empty: nil, form: .json()) }

    public static func setupCheckedAt(_ root: URL, setups: [PhoneSenseEvent]) -> Date? {
        guard let check = try? savedCheck(root).read(.startOver) else { return nil }
        return check.revision == PhoneSenseSetupCheck.revision(of: setups) ? check.at : nil
    }

    public static func confirmedAt(_ setup: PhoneSenseEvent, checkedAt: Date?) -> Date { max(setup.timestamp, checkedAt ?? setup.timestamp) }

    package static func confirmSetup(_ metadata: [String: String]?, dataRoot: URL, now: Date = Date()) throws {
        guard let check = PhoneSenseSetupCheck(metadata: metadata), check.at <= now.addingTimeInterval(60) else { return }
        let setups = Latest(try read(dataRoot)).orderedSetups
        guard !setups.isEmpty, check.revision == PhoneSenseSetupCheck.revision(of: setups) else { return }
        if let saved = setupCheckedAt(dataRoot, setups: setups), check.at < saved.addingTimeInterval(checkWrittenEvery) { return }
        try savedCheck(dataRoot).edit(.startOver) { $0 = check }
    }
}
