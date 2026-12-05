import PhotosUI
import SwiftUI
import UniformTypeIdentifiers
// Blueprint: | `MobileAttachmentMenu.swift` | Phone photo, file and paste attachment entry |

struct MobileAttachmentMenu: View {
    @Binding var selectedPhotoItems: [PhotosPickerItem]
    let canAttach: Bool
    let isLoading: Bool
    let maxPhotos: Int
    let onChooseFiles: () -> Void
    @State private var showsPhotosPicker = false

    var body: some View {
        Menu {
            Button { showsPhotosPicker = true } label: {
                Label("Photos", systemImage: "photo")
            }
            Button(action: onChooseFiles) {
                Label("Files", systemImage: "doc")
            }
        } label: {
            Image(systemName: isLoading ? "hourglass" : "plus")
                .font(.system(size: 18, weight: .regular))
                .foregroundStyle(AlivePalette.secondary)
                .frame(width: 44, height: 44)
                .contentShape(Circle())
        }
        .disabled(!canAttach)
        .accessibilityLabel("Add attachments")
        .photosPicker(
            isPresented: $showsPhotosPicker,
            selection: $selectedPhotoItems,
            maxSelectionCount: maxPhotos,
            matching: .images
        )
    }
}
