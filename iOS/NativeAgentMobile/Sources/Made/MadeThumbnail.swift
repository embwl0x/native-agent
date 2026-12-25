import NativeAgentShared
import QuickLookThumbnailing
import UIKit
// Blueprint: | `MadeThumbnail.swift` | The small size of a thing whose file is already on this phone, drawn from the file itself |

enum MadeThumbnail {
    @MainActor static func image(_ thing: MadeThing, preview: ChatAttachmentSummary?) async -> UIImage? {
        if let shown = await preview?.decodedPicture() { return shown }
        guard let pairing = iCloudSyncEngine.shared.pairingFingerprint,
              let file = await MadeShelf.shared.held(thing, pairing: pairing, opening: false, source: preview?.source ?? .current)?.file else { return nil }
        let request = QLThumbnailGenerator.Request(fileAt: file, size: CGSize(width: 320, height: 256), scale: 2, representationTypes: .thumbnail)
        return try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request).uiImage
    }
}
