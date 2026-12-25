import DeskCore
import Foundation
import MacNerves
import MindCore
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `ChromeWall.swift` | A page only the user can answer: its one card, found by the address it stands in front of and settled when Chrome says it is past |

enum ChromeWall {
    static let source = "chrome"

    static func key(_ address: URL) -> String { "wall:" + String(SHA256Hex.of(Data(address.absoluteString.utf8)).prefix(16)) + ":" }

    static func standing(dataRoot: URL) async throws -> [Experience] {
        try await ForPerson.at(dataRoot).matters(from: source).filter { $0.id.hasPrefix("wall:") && DeskNeedsUser.isOpen($0) }
    }

    static func settlePassed(_ chrome: ChromeControlRuntime, dataRoot: URL) async {
        do {
            for card in try await standing(dataRoot: dataRoot) {
                guard await chrome.wallIsPast(card.id) else { continue }
                try await ForPerson.at(dataRoot).answered(card.id, evidence: .init(source: source, id: card.id))
            }
        } catch { nativeLog("[chrome-wall] a passed wall's card is still open: %@", error.localizedDescription) }
    }

    static func card(_ id: String, site: String, tab: String, needs: String) -> Matter {
        Matter(id: id, form: .ask, from: source, title: "\(site) needs you at the Mac",
               summary: "In Chrome, in the tab \(tab.isEmpty ? "I left open" : "“\(tab)”"): \(needs). I go on by myself once the page I need opens there, "
                   + "or when you close what I left open for it or dismiss this.",
               symbol: "globe")
    }
}
