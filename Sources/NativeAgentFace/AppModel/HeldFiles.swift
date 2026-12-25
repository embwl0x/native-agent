import Foundation
import NativeAgentShared
import OSLog
// Blueprint: | `HeldFiles.swift` | `HeldFiles`: the window's own files under the data root (`WindowPicture`), each written whole or not at all, and whether it landed said to the line that asked (`HeldLine`); one that cannot be read is as if it were not there |

final class HeldFiles: Sendable {
    enum Change: Sendable {
        case value(any Encodable & Sendable)
        case bytes(Data)
        case gone
        case only(Set<String>, newest: Int)
    }

    let paths: WindowPicture
    private let log = Logger(subsystem: "NativeAgent", category: "WindowPicture")

    init(dataRoot: URL) { paths = WindowPicture(dataRoot: dataRoot) }

    @concurrent func land(_ change: Change, at url: URL) async throws {
        do {
            switch change {
            case .value(let value): try write(JSONEncoder().encode(value), to: url)
            case .bytes(let data): try write(data, to: url)
            case .gone: try WindowPicture.remove(url)
            case .only(let names, let newest): try Self.keep(only: names, newest: newest, in: url)
            }
        } catch {
            log.error("\(url.lastPathComponent, privacy: .public): \(error.localizedDescription, privacy: .private)")
            throw error
        }
    }

    private func write(_ bytes: Data, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try bytes.write(to: url, options: .atomic)
    }

    func read<Value: Decodable>(_ type: Value.Type, at url: URL) -> Value? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        do { return try JSONDecoder().decode(type, from: data) } catch {
            log.error("unreadable \(url.lastPathComponent, privacy: .public)")
            return nil
        }
    }

    @concurrent func reading<Value: Decodable & Sendable>(_ type: Value.Type, at url: URL) async -> Value? { read(type, at: url) }

    func children(of folder: URL) -> [URL] {
        (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
    }

    @concurrent func newest(_ count: Int, in folder: URL) async -> [URL] {
        Array(((try? Self.dated(folder)) ?? []).prefix(count))
    }

    private static func dated(_ folder: URL) throws -> [URL] {
        guard FileManager.default.fileExists(atPath: folder.path) else { return [] }
        return try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])
            .map { (url: $0, at: try $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate ?? .distantPast) }
            .sorted { $0.at > $1.at }.map(\.url)
    }

    private static func keep(only names: Set<String>, newest: Int, in folder: URL) throws {
        let files = try dated(folder)
        let kept = files.filter { names.contains($0.deletingPathExtension().lastPathComponent) }.prefix(newest)
        let staying = Set(kept)
        for file in files where !staying.contains(file) { try WindowPicture.remove(file) }
    }
}
