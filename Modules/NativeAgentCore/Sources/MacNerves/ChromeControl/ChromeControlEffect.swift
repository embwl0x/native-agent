// Blueprint: | `ChromeControlEffect.swift` | Chrome relay effect vocabulary and driver and effect admission rules |

public enum ChromeControlEffect: String, Sendable, CaseIterable {
    case attach
    case reloadExtension = "extension.reload"
    case closeTab = "tab.close"
    case handOver = "tab.hand_over"
    case navigate
    case snapshot = "page.snapshot.read"
    case look = "page.look"
    case preview = "page.preview"
    case holdForm = "page.form.hold"
    case releaseForm = "page.form.release"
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

    var requiresEffectTimeAuthorization: Bool { self != .attach && self != .releaseForm }

    var mayChangeExternalState: Bool {
        switch self {
        case .attach, .snapshot, .look, .preview, .wait, .holdForm, .releaseForm: false
        default: true
        }
    }

    var actsOnPage: Bool { mayChangeExternalState || self == .holdForm }

    var requiresDriver: Bool { mayChangeExternalState && self != .reloadExtension }

    var movesConversation: Bool {
        switch self {
        case .navigate, .click, .fill, .type, .select, .keypress, .setChecked, .doubleClick, .drag: true
        case .attach, .reloadExtension, .closeTab, .handOver, .snapshot, .look, .preview, .holdForm, .releaseForm, .wait, .scroll, .media: false
        }
    }
}
