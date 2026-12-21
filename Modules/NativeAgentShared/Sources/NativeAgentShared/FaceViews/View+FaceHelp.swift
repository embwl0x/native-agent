import SwiftUI
// Blueprint: | `View+FaceHelp.swift` | A face view's tooltip on the Mac, always attached so its words can change without changing the view's identity; nothing on the phone |

extension View {
    @ViewBuilder func faceHelp(_ words: String?) -> some View {
        #if os(macOS)
        help(words ?? "")
        #else
        self
        #endif
    }
}
