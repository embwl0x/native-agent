import SwiftUI
// Blueprint: | `FaceRouter.swift` | Shell link handling for faced pages |

struct FaceRouter {
    var follow: (String) -> String?
}

extension EnvironmentValues {
    @Entry var faceRouter = FaceRouter { _ in "This opens on your Mac." }
}
