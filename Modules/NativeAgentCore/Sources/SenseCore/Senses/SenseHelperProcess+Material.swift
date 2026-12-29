import Foundation
import Darwin
import PersistenceCore
import NativeAgentCore
import NativeAgentShared
// Blueprint: | `SenseHelperProcess+Material.swift` | Bounded file and package material conversion for the existing sense helper |

extension SenseHelperProcess {
    nonisolated static func materialWire(_ material: SenseMaterial, dataRoot: URL, source: any SenseSourceProvider,
                                        watch: Bool = false) async throws -> (JSONValue, Data?) {
        let (value, file) = try await Task.detached(priority: .utility) { try materialValue(material, dataRoot: dataRoot, watch: watch) }.value
        if let file {
            await (source as? any SenseFileReadReporting)?.didReadFile(path: file.path, bytes: file.bytes, version: file.version, data: file.data)
        }
        return (value, file?.data)
    }

    private nonisolated static func materialValue(
        _ material: SenseMaterial,
        dataRoot: URL,
        watch: Bool
    ) throws -> (JSONValue, (path: String, bytes: Int, version: String, data: Data)?) {
        switch material {
        case .accessibility(let tree): return (.object(["kind": .string("accessibility"), "tree": tree]), nil)
        case .file(let path, let bytes, let captured):
            try SenseSandboxProfile.requirePublicPath(path, dataRoot: dataRoot,
                personaRoot: PersistenceCore.defaultPersonaRoot(dataRoot: dataRoot))
            let requested = URL(fileURLWithPath: path)
            let url = watch ? requested : requested.resolvingSymlinksInPath()
            let data: Data
            let sourceBytes: Int
            if let captured {
                data = captured; sourceBytes = bytes
            } else {
                guard let attrs = try VerifiedPath.entryMetadata(url) else {
                    throw SenseFailure(code: "source_unavailable", message: "Sense file material is unavailable.")
                }
                let type = attrs.st_mode & S_IFMT
                if type == S_IFDIR,
                   SenseMaterial.packageExtensions.contains(url.pathExtension.lowercased()) {
                    let package = try packageArchive(url, dataRoot: dataRoot)
                    data = package.data; sourceBytes = package.bytes
                } else {
                    guard type == S_IFREG else {
                        throw SenseFailure(code: "source_unavailable", message: "Sense file material must be a regular file or document package.")
                    }
                    data = try boundedFile(url, dataRoot: dataRoot)
                    sourceBytes = data.count
                }
            }
            let version = "sha256:" + SHA256Hex.of(data)
            return (.object(["kind": .string("file"), "path": .string(url.path), "bytes": .int(Int64(data.count)),
                "version": .string(version)]),
                (path: url.path, bytes: sourceBytes, version: version, data: data))
        case .pageSnapshot(let snapshot): return (.object(["kind": .string("page"), "snapshot": snapshot]), nil)
        case .text(let text): return (.object(["kind": .string("text"), "text": .string(text)]), nil)
        }
    }

    private nonisolated static func boundedFile(_ url: URL, dataRoot: URL) throws -> Data {
        let fd: Int32
        do { fd = try VerifiedPath.open(url, flags: O_RDONLY | O_NONBLOCK) }
        catch let failure as VerifiedPath.Failure {
            throw SenseFailure(code: "source_unavailable", message: "Sense file material could not open: \(failure.message).")
        }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var attrs = stat()
        var path = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        guard unsafe fstat(fd, &attrs) == 0, (attrs.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG),
              unsafe fcntl(fd, F_GETPATH, &path) == 0 else {
            throw SenseFailure(code: "source_denied", message: "Sense file material must remain a regular file.")
        }
        let openedPath = String(decoding: path.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
        try SenseSandboxProfile.requirePublicPath(openedPath, dataRoot: dataRoot,
            personaRoot: PersistenceCore.defaultPersonaRoot(dataRoot: dataRoot))
        let data = try handle.read(upToCount: SenseMaterial.maximumFileBytes + 1) ?? Data()
        guard data.count <= SenseMaterial.maximumFileBytes else {
            throw SenseFailure(code: "input_limit", message: "Sense file material exceeds 16 MiB.")
        }
        var after = stat()
        guard unsafe fstat(fd, &after) == 0, attrs.st_size == after.st_size,
              attrs.st_mtimespec.tv_sec == after.st_mtimespec.tv_sec, attrs.st_mtimespec.tv_nsec == after.st_mtimespec.tv_nsec,
              attrs.st_ctimespec.tv_sec == after.st_ctimespec.tv_sec, attrs.st_ctimespec.tv_nsec == after.st_ctimespec.tv_nsec,
              data.count == Int(after.st_size) else {
            throw SenseFailure(code: "file_changed", message: "Sense file material changed during the read.")
        }
        return data
    }

    private nonisolated static func packageArchive(_ root: URL, dataRoot: URL) throws -> (data: Data, bytes: Int) {
        let files = try ExistingCornersSourceProvider.packageManifest(root).filter(\.isFile).map(\.url)
        var archive = StoredZip(), totalBytes = 0
        for url in files.sorted(by: { $0.path < $1.path }) {
            let name = NativeAgentWorkspaceRoot.relativePath(url.path, under: root.path)!
            guard name.utf8.count <= Int(UInt16.max), !name.isEmpty,
                  url.resolvingSymlinksInPath().path == url.path else {
                throw SenseFailure(code: "source_denied", message: "Sense document package member changed while reading.")
            }
            let bytes = try boundedFile(url, dataRoot: dataRoot)
            totalBytes += bytes.count
            archive.add(name, bytes)
            guard archive.count <= SenseMaterial.maximumFileBytes else {
                throw SenseFailure(code: "input_limit", message: "Sense document package exceeds 16 MiB of ZIP material.")
            }
        }
        return (archive.closed(), totalBytes)
    }
}
