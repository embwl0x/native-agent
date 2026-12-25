import DeskCore
import MacNerves
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
import Foundation
import ProviderRouting
import MindCore
// Blueprint: | `AppActions+BrowserGroup.swift` | Browser action declarations |

extension AppActions {
    static func browserGroup() throws -> [AppAction] {
        try [
        .hosted("browser.status", "browser", answers: BrowserStatus.self, read: true),
        .hosted("browser.open_url", "browser", answers: BrowserRead.self),
        .hosted("browser.read_text", "browser", answers: BrowserRead.self, read: true),
        .hosted("browser.read_links", "browser", answers: BrowserRead.self, read: true),
        .hosted("browser.screenshot", "browser", answers: BrowserRead.self),
        .hosted("browser.chrome_setup", "browser", answers: ChromeStatus.self),
        .hosted("browser.chrome_status", "browser", answers: ChromeStatus.self, read: true),
        .hosted("browser.chrome_snapshot", "browser", answers: ChromePage.self, read: true, looked: ["captured_at", "snapshot_id"]),
    ] + ToolNameAliases.chromeVerbs.filter { $0 != "snapshot" }.map {
        try AppAction.hosted("browser.chrome_" + $0, "browser", answers: chromeAnswers($0), read: $0 == "wait" || $0 == "look")
    }
    }

    private static func chromeAnswers(_ verb: String) -> any DoorAnswer.Type {
        switch verb {
        case "look": ChromePage.self
        case "hand_over": TabHandedOver.self
        case "reload_extension": ChromeReloaded.self
        default: ChromeActed.self
        }
    }
}
