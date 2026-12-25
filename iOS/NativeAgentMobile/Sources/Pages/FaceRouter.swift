import NativeAgentShared
import SwiftUI
// Blueprint: | `FaceRouter.swift` | Shell link handling for faced pages: a page pushes onto the one in front, anything else goes through the room |

struct FaceRouter {
    var follow: (String) -> String?

    @MainActor func open(_ link: String, push: (MobileFaceDestination) -> Void) {
        if case .thing(let thing) = PhoneReach.place(link), let page = thing.pushed { push(page) }
        else if let words = follow(link) { SystemToastCenter.shared.push(info: words) }
    }
}

extension EnvironmentValues {
    @Entry var faceRouter = FaceRouter { _ in "This opens on your Mac." }
}
