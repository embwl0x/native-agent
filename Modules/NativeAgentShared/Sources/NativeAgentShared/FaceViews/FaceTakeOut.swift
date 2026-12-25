import SwiftUI
// Blueprint: | `FaceTakeOut.swift` | A row taken out of the page it is on, to stand by itself: `FaceTakeOut`, what the window that can hold it does as a row is lifted, let go or taken out from its menu (`faceTakesOut`, absent where nothing can hold one); the row's address (`FaceRowAct.address`), the page, item or conversation it opens, else its own place on the page that draws it (`faceRowsPage`, none inside an opened item or past the first page of a list), and none for a row that answers an approval or for Trust; and the lift itself (`FaceRowLift`), one drag past `FaceTakeOut.slop`, lifted once and over however it ends, on a row with no control to drag instead |

@MainActor public final class FaceTakeOut {
    public static let slop: CGFloat = 8
    let lift: @MainActor (String, String) -> Void
    let drop: @MainActor () -> Void
    let stand: @MainActor (String, String) -> Void

    public init(lift: @escaping @MainActor (String, String) -> Void, drop: @escaping @MainActor () -> Void, stand: @escaping @MainActor (String, String) -> Void) {
        self.lift = lift
        self.drop = drop
        self.stand = stand
    }
}

public extension EnvironmentValues {
    @Entry var faceTakesOut: FaceTakeOut? = nil
    @Entry var faceRowsPage: String? = nil
}

extension FaceRowAct {
    func address(on page: String?) -> String? {
        guard !FaceFence.keepsMain(row), page != "trust" else { return nil }
        if let open = row.open, let link = FaceLink(open) {
            switch link {
            case .page("trust", _): return nil
            case .page, .chat: return open
            case .message, .approval, .card, .dream, .url, .letter, .internetAccounts: break
            }
        }
        guard let page, scope == nil else { return nil }
        return "page:" + page + "/" + row.id
    }
}

struct FaceRowLift: ViewModifier {
    let act: FaceRowAct
    let on: Bool
    @Environment(\.faceTakesOut) private var takesOut
    @Environment(\.faceRowsPage) private var page
    @GestureState private var lifted = false

    func body(content: Content) -> some View {
        let address = on && takesOut != nil && !act.row.containsRow { $0.control != nil } ? act.address(on: page) : nil
        content.simultaneousGesture(DragGesture(minimumDistance: FaceTakeOut.slop).updating($lifted) { _, lifted, _ in
            guard !lifted, let address else { return }
            lifted = true
            takesOut?.lift(address, act.row.title)
        }.onEnded { _ in takesOut?.drop() }, isEnabled: lifted || address != nil)
    }
}
