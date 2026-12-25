import SwiftUI
// Blueprint: | `FaceRowNote.swift` | `FaceRowNotes`: what the window itself has to say under a row, one owner handed to a face's rows by reference so no row draws again when nothing is said; `FaceRowNote`: that line inside the row's own insets, or for a flow of pills once on its own line under them |

@MainActor public final class FaceRowNotes {
    let note: @MainActor (PartFace.Row) -> AnyView?

    public init(_ note: @escaping @MainActor (PartFace.Row) -> AnyView?) { self.note = note }
}

extension EnvironmentValues {
    @Entry public var faceRowNotes: FaceRowNotes? = nil
}

struct FaceRowNote: View {
    let rows: [PartFace.Row]
    var insets = EdgeInsets()
    @Environment(\.faceRowNotes) private var notes

    var body: some View {
        if let note { note.padding(insets) }
    }

    private var note: AnyView? {
        guard let notes else { return nil }
        for row in rows {
            if let note = notes.note(row) { return note }
        }
        return nil
    }
}
