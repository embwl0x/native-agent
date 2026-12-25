import SwiftUI
import UIKit
// Blueprint: | `PhoneThingAnchor.swift` | Where a small thing stands on the screen, so that opened whole it grows from there and closed it goes back |

@MainActor final class PhoneThingAnchor {
    weak var view: UIView?

    struct Holder: UIViewRepresentable {
        let anchor: PhoneThingAnchor

        func makeUIView(context: Context) -> UIView {
            let view = UIView()
            view.isUserInteractionEnabled = false
            view.backgroundColor = .clear
            anchor.view = view
            return view
        }

        func updateUIView(_ view: UIView, context: Context) { anchor.view = view }
    }
}

struct PhoneOpens<Label: View>: View {
    let opens: @MainActor (UIView?) -> Void
    let label: Label
    @State private var anchor = PhoneThingAnchor()

    init(_ thing: @escaping @autoclosure @MainActor () -> PhoneThing, @ViewBuilder label: () -> Label) {
        opens = { PhoneRoom.shared.open(thing(), from: $0) }
        self.label = label()
    }

    var body: some View {
        Button { opens(anchor.view) } label: { label.contentShape(Rectangle()) }
            .buttonStyle(.plain)
            .background { PhoneThingAnchor.Holder(anchor: anchor) }
    }
}
