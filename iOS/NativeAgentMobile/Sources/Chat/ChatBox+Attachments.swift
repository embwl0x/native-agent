import Foundation
import NativeAgentShared
import PhotosUI
import SwiftUI
import UIKit
// Blueprint: | `ChatBox+Attachments.swift` | The draft chosen before permission or selection holds the preparation and takes the finished attachments, even while another conversation is open |

extension ChatBox {
    enum AttachmentSource { case camera, photos, files }

    @MainActor final class AttachmentPicker {
        let target: Destination
        let source: AttachmentSource
        let previous: [(id: String, item: PhotosPickerItem)]
        let maximum: Int
        var selection: [PhotosPickerItem]
        var answered = false

        init(_ source: AttachmentSource, target: Destination, photos: [PendingPhotoAttachment], count: Int) {
            self.source = source
            self.target = target
            previous = photos.compactMap { photo in photo.pickerItem.map { (photo.id, $0) } }
            selection = previous.map { $0.item }
            maximum = max(1, ChatBox.most - count + previous.count)
        }
    }

    enum Choice {
        case files(Result<[URL], Error>)
        case camera(UIImage, Date)
        case photos([PhotosPickerItem])
    }

    private static let tooMany = "I can attach up to four photos or documents at a time."

    private static func failure(_ error: Error, photo: Bool = false) -> String {
        let issue = error as NSError
        if issue.domain == "ChatAttachment" { return issue.localizedDescription }
        let words = photo ? "I couldn’t load this photo. Open it in Photos and try again." : "I couldn’t load the file. Check that it opens in Files."
        return PhoneNoticeCauses.shared.noted(words, cause: "\(issue.domain) \(issue.code)")
    }

    private static func notice(_ problems: [(name: String, reason: String)]) -> String {
        let grouped = Dictionary(grouping: problems, by: { $0.reason })
        return grouped.map { reason, entries in
            let names = entries.map(\.name).filter { !$0.isEmpty }
            return names.isEmpty ? reason : names.formatted(.list(type: .and)) + " — " + reason
        }.sorted().joined(separator: "\n")
    }

    func choose(_ source: AttachmentSource) {
        guard let target = destination() else { return }
        choose(source, for: target)
    }

    func choose(_ source: AttachmentSource, for target: Destination) {
        guard let place = resolve(target), presented == nil, target.draft.preparing == nil else { return }
        let count = store.draft(in: place)?.attachments.count ?? 0
        guard count < Self.most else { store.errorBanner = Self.tooMany; return }
        let choice = AttachmentPicker(source, target: target, photos: target.draft === draft ? photos : [], count: count)
        picker = choice
        guard source == .camera else {
            presented = source
            return
        }
        Task {
            let allowed = await PhoneCamera.allowed()
            guard picker === choice, resolve(target) != nil else { return }
            guard allowed else {
                store.errorBanner = "I can't use the camera until you allow it in iPhone Settings."
                return
            }
            presented = .camera
        }
    }

    func receive(_ result: Choice, from picker: AttachmentPicker) {
        let target = picker.target
        guard !picker.answered else { return }
        picker.answered = true
        guard let place = resolve(target) else { return }
        let count = store.draft(in: place)?.attachments.count ?? 0
        if case .files(.success(let urls)) = result, urls.count + count > Self.most {
            store.errorBanner = Self.tooMany
            return
        }
        target.draft.preparing = picker.source
        Task {
            defer { target.draft.preparing = nil }
            var files: [MultimodalAttachment] = []
            var photos: [PendingPhotoAttachment] = []
            var removed: Set<String> = []
            var problems: [(name: String, reason: String)] = []
            switch result {
            case .files(let selection):
                do {
                    let urls = try selection.get()
                    let reads = await Task.detached(priority: .userInitiated) {
                        urls.map { url in Result { try MobileChatAttachmentPreparation.fileAttachment(from: url) } }
                    }.value
                    for (url, read) in zip(urls, reads) {
                        switch read {
                        case .success(let file): files.append(file)
                        case .failure(let error): problems.append((url.lastPathComponent, Self.failure(error)))
                        }
                    }
                } catch {
                    problems.append(("", Self.failure(error)))
                }
            case .camera(let image, let moment):
                let prepared = await Task.detached(priority: .userInitiated) {
                    image.jpegData(compressionQuality: 0.95).flatMap { try? MobileChatAttachmentPreparation.picture($0, takenAt: moment) }.flatMap {
                        MobileChatAttachmentPreparation.pendingPhoto($0, name: "iphone-photo.jpg")
                    }
                }.value
                if let (attachment, thumbnail) = prepared {
                    photos.append(PendingPhotoAttachment(id: attachment.id, attachment: attachment, thumbnail: thumbnail))
                } else {
                    problems.append(("", "I couldn’t prepare the photo you took for chat."))
                }
            case .photos(let items):
                removed = Set(picker.previous.compactMap { items.contains($0.item) ? nil : $0.id })
                for (index, item) in items.enumerated() where !picker.previous.contains(where: { $0.item == item }) {
                    do {
                        guard let source = try await item.loadTransferable(type: Data.self),
                              let prepared = try await Task.detached(priority: .userInitiated, operation: {
                                  try MobileChatAttachmentPreparation.pendingPhoto(MobileChatAttachmentPreparation.picture(source),
                                                                                  name: "iphone-photo-\(index + 1).jpg")
                              }).value else {
                            problems.append(("Photo \(index + 1)", "I couldn’t open this photo. Try another copy."))
                            continue
                        }
                        let (attachment, thumbnail) = prepared
                        photos.append(PendingPhotoAttachment(id: attachment.id, attachment: attachment, thumbnail: thumbnail, pickerItem: item))
                    } catch {
                        problems.append(("Photo \(index + 1)", Self.failure(error, photo: true)))
                    }
                }
            }
            edit(target, adding: photos, files: files) { kept in
                let remaining = kept.attachments.filter { !removed.contains($0.id) }
                guard remaining.count + photos.count + files.count <= Self.most else {
                    store.errorBanner = Self.tooMany
                    return
                }
                kept.attachments = remaining + photos.map(\.attachment) + files
                if !problems.isEmpty { store.errorBanner = Self.notice(problems) }
            }
        }
    }
}
