import CoreGraphics
import Foundation
import ImageIO
import MacNerves
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import Synchronization
import UniformTypeIdentifiers
// Blueprint: | `StepSights.swift` | What one step showed the user, for its saved row: each screen preview published to the user while it ran, a file on disk, a picture it opened, and the pictures and files it made |

public final class StepSights: Sendable {
    private static let held = 6
    private let dataRoot: URL
    private let screens = Mutex<[String: [JSONValue]]>([:])

    public init(dataRoot: URL) { self.dataRoot = dataRoot }

    static func watching(_ turn: Turn) -> Turn {
        guard let sights = turn.stepSights, let publish = turn.screenPreview, let step = turn.invocationID else { return turn }
        return turn.with(\.screenPreview, { update in
            if let image = update.image { sights.keep(image, caption: update.caption, step: step) }
            await publish(update)
        })
    }

    private func keep(_ image: CGImage, caption: String?, step: String) {
        let bytes = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(bytes, UTType.jpeg.identifier as CFString, 1, nil) else { return }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.75] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return }
        let data = bytes as Data, id = "seen-" + String(SHA256Hex.of(data).prefix(40))
        do {
            let file = try ProviderToolResultRecoveryStore.keepSeen(id, jpeg: data, dataRoot: dataRoot)
            let sight = Self.item(id: id, file: file, mime: "image/jpeg", name: caption ?? "Screen", bytes: data.count)
            screens.withLock { screens in
                var kept = (screens[step] ?? []).filter { $0.objectValue?["id"] != .string(id) }
                kept.append(sight)
                screens[step] = Array(kept.suffix(Self.held))
            }
        } catch { nativeLog("[results] a step's screen could not be kept: %@", error.localizedDescription) }
    }

    private func taken(by step: String) -> [JSONValue] { screens.withLock { $0[step] ?? [] } }

    static func shown(turn: Turn, step: String, tool: String, input: [String: JSONValue], result: JSONValue, generated: [JSONValue]) -> [JSONValue] {
        var paths = generated.compactMap { $0.objectValue?["path"]?.nonblankString }
        paths += ChatWrittenFileArtifacts.fileChanges(in: result, tool: tool).compactMap(\.path)
        if result.objectValue?["image_pixels"] == .bool(true), ["read_file", "files.read"].contains(tool), let opened = input["path"]?.nonblankString {
            paths.append(NSString(string: opened).expandingTildeInPath)
        }
        var seen: Set<String> = []
        let files = paths.filter { $0.hasPrefix("/") && seen.insert($0).inserted }.compactMap { path -> JSONValue? in
            let file = URL(fileURLWithPath: path)
            guard let facts = try? file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]), facts.isRegularFile == true else { return nil }
            let mime = UTType(filenameExtension: file.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
            return item(id: String(SHA256Hex.of(Data(path.utf8)).prefix(24)), file: file, mime: mime, name: file.lastPathComponent, bytes: facts.fileSize ?? 0)
        }
        return (turn.stepSights?.taken(by: step) ?? []) + files.prefix(held)
    }

    private static func item(id: String, file: URL, mime: String, name: String, bytes: Int) -> JSONValue {
        .object(["id": .string(id), "type": .string(VerifiedImageRead.imageMIME(forExtension: file.pathExtension) == nil ? "file" : "image"),
                 "mime": .string(mime), "name": .string(name), "byteSize": .int(Int64(bytes)), "path": .string(file.path)])
    }
}

private enum StepSightsPart: NativeAgentCore.TurnPart { static let unset: StepSights? = nil }

extension Turn {
    public var stepSights: StepSights? {
        get { self[StepSightsPart.self] }
        set { self[StepSightsPart.self] = newValue }
    }
}
