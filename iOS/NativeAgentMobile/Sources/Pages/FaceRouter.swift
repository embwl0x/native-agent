import NativeAgentShared
import SwiftUI
// Blueprint: | `FaceRouter.swift` | Shell link handling for faced pages: a page pushes onto the one in front, anything else goes through the room |

struct FaceRouter {
    var visit: @MainActor (PhoneReach.Place) -> String?

    @MainActor func follow(_ link: String) -> String? { visit(PhoneReach.place(link)) }

    @MainActor func open(_ link: String, push: (MobileFaceDestination) -> Void) {
        let destination = PhoneReach.place(link)
        if case .thing(let thing) = destination, let page = thing.pushed { push(page) }
        else if let words = visit(destination) { SystemToastCenter.shared.push(info: words) }
    }
}

extension EnvironmentValues {
    @Entry var faceRouter = FaceRouter { _ in "This opens on your Mac." }
}
