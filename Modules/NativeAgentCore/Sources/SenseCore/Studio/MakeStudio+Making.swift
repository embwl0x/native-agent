import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `MakeStudio+Making.swift` | What a picture was made from: the pictures used (ref and version, or file), the settings asked for and what came out, and where each of those pictures is now |

extension MakeStudio {
    public struct Making: Codable, Sendable, Equatable {
        public struct Source: Codable, Sendable, Equatable {
            public var ref: String?
            public var version: Int?
            public var file: String?
            public init(ref: String? = nil, version: Int? = nil, file: String? = nil) {
                self.ref = ref; self.version = version; self.file = file
            }
        }
        public struct Settings: Codable, Sendable, Equatable {
            public var size: String?
            public var quality: String?
            public var format: String?
            public var background: String?
            public var action: String?
            public init(size: String? = nil, quality: String? = nil, format: String? = nil, background: String? = nil, action: String? = nil) {
                self.size = size; self.quality = quality; self.format = format; self.background = background; self.action = action
            }
        }
        public struct Outcome: Codable, Sendable, Equatable {
            public var size: String?
            public var format: String?
            public var unmet: [String]?
            public init(size: String? = nil, format: String? = nil, unmet: [String]? = nil) {
                self.size = size; self.format = format; self.unmet = unmet
            }
        }
        public var sources: [Source]?
        public var asked: Settings?
        public var came: Outcome?
        public init(sources: [Source]? = nil, asked: Settings? = nil, came: Outcome? = nil) {
            self.sources = sources; self.asked = asked; self.came = came
        }
    }

    package func sources(_ references: [(file: URL, bytes: Data)]) -> [Making.Source] {
        guard !references.isEmpty else { return [] }
        let folder = NativeAgentWorkspaceRoot.canonicalFileURL(generatedImages)
        let files = references.map { NativeAgentWorkspaceRoot.canonicalFileURL($0.file) }
        var sources = files.map { file -> Making.Source in
            if let made = try? piece(at: file) { return .init(ref: made.ref, version: made.version.n) }
            return .init(file: file.path)
        }
        let generated = files.indices.filter { files[$0].deletingLastPathComponent().path == folder.path }
        guard !generated.isEmpty else { return sources }
        var matches: [Int: [Making.Source]] = [:]
        for ref in (try? shelfRefs()) ?? [] {
            guard let meta = try? readMeta(ref) else { continue }
            for index in generated {
                let bytes = references[index].bytes
                for version in meta.versions where version.filename == files[index].lastPathComponent {
                    let kept = url(ref, version)
                    guard let size = try? kept.resourceValues(forKeys: [.fileSizeKey]).fileSize, size == bytes.count,
                          (try? Data(contentsOf: kept)) == bytes else { continue }
                    matches[index, default: []].append(.init(ref: ref, version: version.n))
                }
            }
        }
        for (index, found) in matches where found.count == 1 { sources[index] = found[0] }
        return sources
    }

    public func file(of source: Making.Source) throws -> URL? {
        let file: URL
        if let ref = source.ref {
            guard let version = try readMeta(ref)?.versions.first(where: { $0.n == source.version }) else { return nil }
            if let name = version.filename, Self.imageTypes.contains((name as NSString).pathExtension.lowercased()) {
                let original = generatedImages.appendingPathComponent(name)
                if FileManager.default.fileExists(atPath: original.path),
                   FileManager.default.contentsEqual(atPath: original.path, andPath: url(ref, version).path) { return original }
            }
            file = try checkedFile(ref, version)
        } else if let path = source.file { file = URL(fileURLWithPath: path) } else { return nil }
        return FileManager.default.fileExists(atPath: file.path) ? file : nil
    }

    public func called(_ source: Making.Source) -> String {
        if let ref = source.ref {
            guard let meta = try? readMeta(ref) else { return "version \(source.version ?? 0) of a picture that is no longer in Make" }
            return "version \(source.version ?? 0) of " + name(meta)
        }
        return (source.file as NSString?)?.lastPathComponent ?? "a picture"
    }

    private var generatedImages: URL { dataRoot.appendingPathComponent("generated_images", isDirectory: true) }

    func told(_ making: Making) -> PieceMaking {
        let pictures = making.sources?.map { source in
            var used = PiecePicture(name: called(source), ref: source.ref, version: source.version)
            do {
                if let file = try self.file(of: source) { used.path = file.path } else { used.gone = true }
            } catch { used.unreadable = error.localizedDescription }
            return used
        }
        return PieceMaking(pictures: pictures?.isEmpty == false ? pictures : nil, size: making.asked?.size, quality: making.asked?.quality,
            format: making.asked?.format, background: making.asked?.background, action: making.asked?.action, cameOutSize: making.came?.size,
            cameOutFormat: making.came?.format, notAsAsked: making.came?.unmet.flatMap { $0.isEmpty ? nil : $0 })
    }
}
