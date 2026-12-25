import SwiftUI
// Blueprint: | `FaceWordTitle.swift` | Bounded one-line titles, whole titles at accessibility sizes, a title that holds the words Find is looking for drawn whole with them washed, and full accessibility labels |

struct FaceWordTitle: View {
    let title: String
    var whole = false
    var finds = ""
    var named: [PartFace.Named]?
    @Environment(\.dynamicTypeSize) private var textSize
    @Environment(\.findMarks) private var found

    var body: some View {
        if whole || textSize.isAccessibilitySize || FaceFound.opens(title, finds, found, .title) {
            FaceWords(words: title, named: named, field: "title", finds: finds).fixedSize(horizontal: false, vertical: true)
        } else {
            FaceWords(words: String(title.prefix(400)), named: named, field: "title", finds: finds).lineLimit(1).truncationMode(.tail)
                .accessibilityLabel(Text(title))
        }
    }
}
