// Blueprint: | `ChromeControlEffect.swift` | Chrome relay effect vocabulary and driver and effect admission rules |

public enum ChromeControlEffect: String, Sendable, CaseIterable {
    case attach
    case reloadExtension = "extension.reload"
    case closeTab = "tab.close"
    case navigate
    case snapshot = "page.snapshot.read"
    case look = "page.look"
    /// Local Screen pane only; never an agent-facing action or image slot.
    case preview = "page.preview"
    case click = "page.element.click"
    case fill = "page.element.fill"
    case type = "page.element.type"
    case select = "page.element.select"
    case keypress = "page.element.keypress"
    case setChecked = "page.element.set_checked"
    case doubleClick = "page.element.double_click"
    case drag = "page.element.drag"
    case wait = "page.wait"
    case scroll = "page.scroll"
    case media = "page.media"

    var requiresEffectTimeAuthorization: Bool { self != .attach }

    var mayChangeExternalState: Bool {
        switch self {
        case .attach, .snapshot, .look, .preview, .wait: false
        default: true
        }
    }

    var requiresDriver: Bool { mayChangeExternalState && self != .reloadExtension }

}
