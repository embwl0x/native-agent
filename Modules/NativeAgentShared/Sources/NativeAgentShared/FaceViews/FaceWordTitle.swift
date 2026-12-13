import SwiftUI
// Blueprint: | `FaceWordTitle.swift` | Bounded one-line titles and full accessibility labels |

struct FaceWordTitle: View {
    let title: String
    var whole = false

    var body: some View {
        if whole {
            Text(title).fixedSize(horizontal: false, vertical: true)
        } else {
            Text(title.prefix(400)).lineLimit(1).truncationMode(.tail)
                .accessibilityLabel(Text(title))
        }
    }
}
