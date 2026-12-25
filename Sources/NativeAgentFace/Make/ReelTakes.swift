import Foundation
import NativeAgentShared
// Blueprint: | `ReelTakes.swift` | `ReelTakes`: a film's file and the files its takes stand at, opened together and held open for as long as anything plays or draws them, told apart by what each file is; and the one video they make, written beside what else leaves by hand and used again while nothing in it changed |

final class ReelTakes: Sendable {
    let reel: URL
    let files: [String: URL]
    let stamps: [String: String]
    private let scoped: [URL]

    private init(_ reel: FaceResourceAccess.Opened, _ takes: [String: FaceResourceAccess.Opened]) {
        self.reel = reel.url
        files = takes.mapValues { $0.url }
        stamps = takes.mapValues { (try? ThingOpening.revision(of: $0.url)) ?? $0.url.path }
        scoped = ([reel] + takes.values).filter { $0.scoped }.map { $0.url }
    }

    deinit { for url in scoped { url.stopAccessingSecurityScopedResource() } }

    @concurrent static func opened(_ made: MakePreviewFace) async throws -> ReelTakes {
        guard let document = made.resources.first else {
            throw PartCallError(code: "preview_not_shared", message: "I did not share this film's file with the window, so I can't show it.")
        }
        let reel = try await FaceResourceAccess.resolve(document)
        var takes: [String: FaceResourceAccess.Opened] = [:]
        for grant in made.resources.dropFirst() { takes[grant.name] = try? await FaceResourceAccess.resolve(grant) }
        return ReelTakes(reel, takes)
    }

    @concurrent func read() async throws -> Reel {
        let read = Reel(try await BoardFile.read(reel))
        if let fault = read.fault { throw BoardDocument.Unreadable(message: fault) }
        return read
    }

    @concurrent func film(called name: String) async throws -> URL {
        let reel = try await read(), stand = stamps.sorted { $0.key < $1.key }.map { $0.key + " " + $0.value }
        let folder = FileManager.default.temporaryDirectory
            .appending(path: "NativeAgent-Look/" + SHA256Hex.of(Data(([reel.document.text] + stand).joined(separator: "\n").utf8)), directoryHint: .isDirectory)
        let file = folder.appending(path: name)
        guard !FileManager.default.fileExists(atPath: file.path) else { return file }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let making = folder.appending(path: "." + UUID().uuidString + "." + Reel.leavesAs)
        defer { try? FileManager.default.removeItem(at: making) }
        try await ReelFilm.made(reel, takes: files).write(to: making)
        do { try FileManager.default.moveItem(at: making, to: file) } catch CocoaError.fileWriteFileExists {}
        return file
    }
}
