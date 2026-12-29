import Foundation
import NativeAgentShared
import CryptoKit
import PersistenceCore
// Blueprint: | `ChromeExtensionFiles.swift` | `ChromeExtensionFiles`; Registered/shipped identity and executable digest, and whether a file they were read from has moved since. |

struct ChromeExtensionFiles {
    private var bundled: (url: URL, revision: NSDictionary, key: String, id: String, version: String)?
    private var seen = Seen()

    struct Seen {
        fileprivate var stamps: [URL: SnapshotTailOpLog.FileStamp?] = [:]

        mutating func insert(_ url: URL) {
            guard !stamps.keys.contains(url) else { return }
            stamps.updateValue(SnapshotTailOpLog.fileStamp(url), forKey: url)
        }
    }

    var watchedPaths: Set<URL> { Set(seen.stamps.keys) }
    var moved: Bool { seen.stamps.contains { $0.value == nil || SnapshotTailOpLog.fileStamp($0.key) != $0.value } }

    static func components(_ version: String) -> [Int]? {
        let parts = version.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...4).contains(parts.count) else { return nil }
        var result: [Int] = []
        for part in parts {
            guard !part.isEmpty, part.allSatisfy({ $0.isASCII && $0.isNumber }),
                  let number = Int(part), (0...65535).contains(number) else { return nil }
            result.append(number)
        }
        return result + Array(repeating: 0, count: 4 - result.count)
    }

    static func isOlder(_ version: String, than other: String) -> Bool {
        guard let left = components(version), let right = components(other) else { return false }
        return left.lexicographicallyPrecedes(right)
    }

    static func object(_ url: URL) throws -> [String: Any] {
        guard let value = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any] else {
            throw ChromeControlRuntimeError.connectionUnavailable("Chrome extension files unavailable: invalid JSON object at \(url.path).")
        }
        return value
    }

    static func version(_ object: [String: Any], path: String) throws -> String {
        guard let value = object["version"] as? String, components(value) != nil else {
            throw ChromeControlRuntimeError.connectionUnavailable("Chrome extension files unavailable: invalid manifest version at \(path).")
        }
        return value
    }

    mutating func read() throws -> (path: String, diskVersion: String, shippedVersion: String, code: String?) {
        seen = Seen()
        let root = InstallPaths.current.chromeManifest.deletingLastPathComponent().deletingLastPathComponent()
        seen.insert(root.appendingPathComponent("Local State"))
        guard let resources = Bundle.main.resourceURL else {
            throw ChromeControlRuntimeError.connectionUnavailable("NativeAgent's shipped Chrome manifest is unavailable.")
        }
        let bundledURL = resources.appendingPathComponent("NativeAgentChrome/manifest.json")
        seen.insert(bundledURL)
        let revision = try FileManager.default.attributesOfItem(atPath: bundledURL.path) as NSDictionary
        let shipped: (url: URL, revision: NSDictionary, key: String, id: String, version: String)
        if let bundled, bundled.url == bundledURL, bundled.revision == revision {
            shipped = bundled
        } else {
            bundled = nil
            let manifest = try Self.object(bundledURL)
            let version = try Self.version(manifest, path: bundledURL.path)
            guard let key = manifest["key"] as? String, let bytes = Data(base64Encoded: key) else {
                throw ChromeControlRuntimeError.connectionUnavailable("NativeAgent's shipped Chrome manifest has no valid extension identity key.")
            }
            let alphabet = Array("abcdefghijklmnop")
            let id = SHA256.hash(data: bytes).prefix(16).map {
                String(alphabet[Int($0 >> 4)]) + String(alphabet[Int($0 & 15)])
            }.joined()
            shipped = (bundledURL, revision, key, id, version)
            bundled = shipped
        }
        let state = try Self.object(root.appendingPathComponent("Local State"))
        guard let profile = state["profile"] as? [String: Any], let profiles = profile["info_cache"] as? [String: Any] else {
            throw ChromeControlRuntimeError.connectionUnavailable("Chrome's profile inventory is unavailable at \(root.path).")
        }
        var paths = Set<String>()
        for name in profiles.keys.sorted() {
            guard !name.isEmpty, !name.contains("/"), name != ".", name != ".." else {
                throw ChromeControlRuntimeError.connectionUnavailable("Chrome's profile inventory contains an invalid folder.")
            }
            let profileURL = root.appendingPathComponent(name, isDirectory: true)
            for filename in ["Preferences", "Secure Preferences"] {
                let url = profileURL.appendingPathComponent(filename)
                seen.insert(url)
                guard FileManager.default.fileExists(atPath: url.path) else { continue }
                let prefs = try Self.object(url)
                guard let extensions = prefs["extensions"] as? [String: Any],
                      let settings = extensions["settings"] as? [String: Any],
                      let entry = settings[shipped.id] as? [String: Any] else { continue }
                guard let path = entry["path"] as? String, path.hasPrefix("/") else {
                    throw ChromeControlRuntimeError
                        .connectionUnavailable("Chrome's registered extension folder is not an absolute unpacked path (\(url.path)).")
                }
                paths.insert(URL(fileURLWithPath: path).standardizedFileURL.path)
            }
        }
        guard paths.count == 1, let path = paths.first else {
            throw ChromeControlRuntimeError.connectionUnavailable(
                "Chrome's registered extension folder is \(paths.isEmpty ? "missing" : "ambiguous: " + paths.sorted().joined(separator: ", ")).")
        }
        let manifestURL = URL(fileURLWithPath: path).appendingPathComponent("manifest.json")
        seen.insert(manifestURL)
        let manifest = try Self.object(manifestURL)
        guard manifest["key"] as? String == shipped.key else {
            throw ChromeControlRuntimeError.connectionUnavailable("Chrome's extension manifest identity differs from NativeAgent's at \(path).")
        }
        return (path: path, diskVersion: try Self.version(manifest, path: manifestURL.path), shippedVersion: shipped.version,
                code: Self.codeDigest(folder: URL(fileURLWithPath: path), manifest: manifest, seen: &seen))
    }

    static func codeDigest(folder: URL, manifest: [String: Any], seen: inout Seen) -> String? {
        var queue = ["manifest.json"]
        if let background = manifest["background"] as? [String: Any], let worker = background["service_worker"] as? String { queue.append(worker) }
        let reader = "src/page-reader.json"
        queue.append(reader)
        guard let imports = try? NSRegularExpression(pattern: #"from\s*["'](\.{1,2}/[^"']+\.js)["']|import\s*["'](\.{1,2}/[^"']+\.js)["']"#) else { return nil }
        var files: [String: Data] = [:]
        var walked = Set<String>()
        while !queue.isEmpty {
            let path = queue.removeFirst()
            guard walked.insert(path).inserted else { continue }
            seen.insert(folder.appendingPathComponent(path))
            guard let bytes = try? Data(contentsOf: folder.appendingPathComponent(path)) else { continue }
            files[path] = bytes
            if path == reader {
                guard let scripts = try? JSONDecoder().decode([String].self, from: bytes), !scripts.isEmpty,
                      scripts.allSatisfy({ $0.wholeMatch(of: /src\/page-agent(?:\+[a-z-]+)?\.js/) != nil }) else { return nil }
                queue += scripts
            }
            guard path.hasSuffix(".js"), let source = String(data: bytes, encoding: .utf8) else { continue }
            let directory = path.lastIndex(of: "/").map { String(path[...$0]) } ?? ""
            for match in imports.matches(in: source, range: NSRange(source.startIndex..., in: source)) {
                let range = match.range(at: 1).location != NSNotFound ? match.range(at: 1) : match.range(at: 2)
                guard let swiftRange = Range(range, in: source),
                      let resolved = URL(string: String(source[swiftRange]), relativeTo: URL(string: "http://x/" + directory)) else { continue }
                queue.append(String(resolved.standardized.path.dropFirst()))
            }
        }
        guard files.count == walked.count else { return nil }
        var hasher = SHA256()
        for path in files.keys.sorted() {
            hasher.update(data: Data((path + "\n").utf8))
            hasher.update(data: files[path]!)
            hasher.update(data: Data("\n".utf8))
        }
        return SHA256Hex.encode(hasher.finalize().prefix(8))
    }
}
