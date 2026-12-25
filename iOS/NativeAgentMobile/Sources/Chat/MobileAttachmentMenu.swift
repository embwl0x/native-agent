import Foundation
import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers
// Blueprint: | `MobileAttachmentMenu.swift` | Phone camera, photo and file choices and their presentations, each returning to the draft that opened it |

struct MobileAttachmentMenu: View {
    let box: ChatBox

    var body: some View {
        Menu {
            if UIImagePickerController.isSourceTypeAvailable(.camera) {
                Button { box.choose(.camera) } label: {
                    Label("Camera", systemImage: "camera")
                }
            }
            Button { box.choose(.photos) } label: {
                Label("Photos", systemImage: "photo")
            }
            Button { box.choose(.files) } label: {
                Label("Files", systemImage: "doc")
            }
        } label: {
            Image(systemName: box.isPreparing ? "hourglass" : "plus")
                .font(.system(size: 18, weight: .regular))
                .foregroundStyle(AlivePalette.secondary)
                .frame(width: 44, height: 44)
                .contentShape(Circle())
        }
        .disabled(!box.ready || box.photos.count + box.files.count >= ChatBox.most)
        .accessibilityLabel("Add attachments")
    }
}

struct MobileAttachmentPresentation: View {
    let box: ChatBox
    let transcript: MobileTranscriptHandle
    let picker: ChatBox.AttachmentPicker

    var body: some View {
        let anchor = Color.clear.allowsHitTesting(false)
        switch picker.source {
        case .files:
            anchor.fileImporter(isPresented: showing, allowedContentTypes: [.data], allowsMultipleSelection: true) { result in
                box.receive(.files(result), from: picker)
            }
        case .camera:
            anchor.fullScreenCover(isPresented: showing, onDismiss: { transcript.controller?.visibilityChanged() }) {
                PhoneCamera { photo in
                    showing.wrappedValue = false
                    if let photo { box.receive(.camera(photo, Date()), from: picker) }
                }
                .ignoresSafeArea()
            }
        case .photos:
            anchor.photosPicker(
                isPresented: showing,
                selection: Binding(get: { picker.selection }, set: { items in
                    picker.selection = items
                    box.receive(.photos(items), from: picker)
                }),
                maxSelectionCount: picker.maximum,
                matching: .images
            )
        }
    }

    private var showing: Binding<Bool> {
        Binding(get: { box.picker === picker && box.presented == picker.source }, set: { visible in
            if !visible, box.picker === picker { box.presented = nil }
        })
    }
}
