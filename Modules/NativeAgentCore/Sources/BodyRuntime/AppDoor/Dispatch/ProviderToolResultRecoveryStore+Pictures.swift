import Foundation
import MacNerves
import MindCore
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `ProviderToolResultRecoveryStore+Pictures.swift` | Each tool picture, seen or unseen, kept by its ID beside the saved results and for as long, so any later turn can send it, and the screens a step showed the user |

extension LocalToolImage.Sink {
    convenience init(round: LocalToolImage.Round, turn: Turn, dataRoot: URL) {
        let execution = turn.execution
        self.init(round: round, limit: turn.pictureLimit, takesImages: turn.admission?.capabilities?.takesImages == true) { id, picture in
            execution?.notePicture(id)
            do { try ProviderToolResultRecoveryStore.keepPicture(id, picture, dataRoot: dataRoot) }
            catch { nativeLog("[results] picture %@ could not be kept: %@", id, error.localizedDescription) }
        }
    }
}

extension ProviderToolResultRecoveryStore {
    private static let pictureTypes = ["jpg": "image/jpeg", "png": "image/png"]

    private static func pictureURL(_ id: String, _ kind: String, dataRoot: URL) -> URL? {
        guard id.range(of: "^[0-9A-Za-z-]{1,64}$", options: .regularExpression) != nil else { return nil }
        return dataRoot.standardizedFileURL.appendingPathComponent("tool_results/picture-\(id).\(kind)")
    }

    static func isPicture(_ name: String) -> Bool {
        name.range(of: "^picture-[0-9A-Za-z-]{1,64}\\.(jpg|png|sheet)$", options: .regularExpression) != nil
    }

    static func keepMap(_ map: FileSystemActions.PictureSheet.Map, id: String, dataRoot: URL) throws {
        guard let url = pictureURL(id, "sheet", dataRoot: dataRoot) else { throw CocoaError(.fileWriteUnknown) }
        try DurableFiles.writeDataAtomicDurable(JSONEncoder().encode(map), to: url)
    }

    static func sheet(_ id: String, dataRoot: URL) -> FileSystemActions.PictureSheet.Map? {
        guard let url = pictureURL(id, "sheet", dataRoot: dataRoot), let bytes = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(FileSystemActions.PictureSheet.Map.self, from: bytes)
    }

    static func keepPicture(_ id: String, _ picture: LocalToolImage.Picture, dataRoot: URL) throws {
        guard let kind = pictureTypes.first(where: { $0.value == picture.mediaType })?.key,
              let url = pictureURL(id, kind, dataRoot: dataRoot) else { throw CocoaError(.fileWriteUnknown) }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])
        try DurableFiles.writeDataAtomicDurable(picture.data, to: url)
    }

    static func keepSeen(_ id: String, jpeg: Data, dataRoot: URL) throws -> URL {
        guard let url = pictureURL(id, "jpg", dataRoot: dataRoot) else { throw CocoaError(.fileWriteUnknown) }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])
        try DurableFiles.writeDataAtomicDurable(jpeg, to: url)
        return url
    }

    static func picture(_ id: String, dataRoot: URL) -> (bytes: Data, mediaType: String)? {
        for (kind, type) in pictureTypes {
            if let url = pictureURL(id, kind, dataRoot: dataRoot), let bytes = try? Data(contentsOf: url) { return (bytes, type) }
        }
        return nil
    }
}
