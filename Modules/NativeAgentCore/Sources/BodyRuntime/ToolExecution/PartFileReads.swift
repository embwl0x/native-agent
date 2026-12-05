import Darwin
import Foundation
import MacNerves
import PersistenceCore
import SenseCore
// Blueprint: | `PartFileReads.swift` | Enforce declared file reach and report file-read failures |

package enum PartFileReads {
    static func admitted(_ given: JSONValue?, readPaths: [String], permissions: Set<PartReachGrant>, dataRoot: URL) throws -> URL {
        guard case .string(let raw)? = given, !raw.isEmpty else { throw SenseFailure(code: "bad_input", message: "path names the file to read.") }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        func expanded(_ path: String, under home: String) -> String { path == "~" ? home : path.hasPrefix("~/") ? home + path.dropFirst(1) : path }
        let url = NativeAgentWorkspaceRoot.canonicalFileURL(URL(fileURLWithPath: expanded(raw, under: home)))
        guard raw.hasPrefix("/") || raw.hasPrefix("~/"), permissions.contains(.flag(.computerFiles)) else {
            throw SenseFailure(code: "undeclared_path", message: "A file read takes an absolute or ~/ path and computer_files reach.")
        }
        let parts = url.pathComponents
        let syntax = CharacterSet(charactersIn: "*?[\\")
        let literalHome = home.unicodeScalars.reduce(into: "") { spelling, scalar in
            if syntax.contains(scalar) { spelling.append("\\") }
            spelling.unicodeScalars.append(scalar)
        }
        let covered = readPaths.contains { entry in
            let pattern = URL(fileURLWithPath: expanded(entry, under: literalHome), isDirectory: false).standardized.pathComponents
            let literal = pattern.prefix { $0.rangeOfCharacter(from: syntax) == nil }
            let prefixURL = URL(fileURLWithPath: NSString.path(withComponents: Array(literal)))
            let prefix = NativeAgentWorkspaceRoot.canonicalFileURL(prefixURL).pathComponents
            let rest = pattern.dropFirst(literal.count)
            guard prefix.count + rest.count <= parts.count, zip(prefix, parts).allSatisfy({ $0.utf8.elementsEqual($1.utf8) }) else { return false }
            return zip(rest, parts.dropFirst(prefix.count)).allSatisfy { fnmatch($0, $1, 0) == 0 }
        }
        guard covered else {
            throw SenseFailure(code: "undeclared_path", message: "\(url.path) is not under this part's readPaths; declare it in reach.readPaths.")
        }
        guard try !MacControlSensitivePathFence.isCredentialPath(url, dataRoot: dataRoot) else {
            throw SenseFailure(code: "source_denied", message: "A part cannot read credentials or the admission signing key.")
        }
        return url
    }

    /// The failed read owns the cause; a later existence probe cannot turn an I/O error into absence.
    static func reading(_ url: URL, _ error: Error) -> SenseFailure {
        let ns = error as NSError, underlying = ns.userInfo[NSUnderlyingErrorKey] as? NSError
        let denied = ns.domain == NSCocoaErrorDomain && [NSFileReadNoPermissionError, NSFileWriteNoPermissionError].contains(ns.code)
            || ns.domain == NSPOSIXErrorDomain && [Int(EPERM), Int(EACCES)].contains(ns.code)
            || underlying.map { $0.domain == NSPOSIXErrorDomain && [Int(EPERM), Int(EACCES)].contains($0.code) } == true
        if denied {
            return SenseFailure(code: "not_permitted",
                message: "macOS did not let NativeAgent read \(url.path). It may need Full Disk Access. Nothing was read.",
                remedy: MacFourVerbsReply.permissionRemedy("privacy:fullDiskAccess", name: "Full Disk Access"))
        }
        let missing = ns.domain == NSCocoaErrorDomain && [NSFileReadNoSuchFileError, NSFileNoSuchFileError].contains(ns.code)
            || ns.domain == NSPOSIXErrorDomain && ns.code == Int(ENOENT)
            || underlying.map { $0.domain == NSPOSIXErrorDomain && $0.code == Int(ENOENT) } == true
        if missing {
            return SenseFailure(code: "not_found", message: "\(url.path) does not exist.",
                remedy: VerifiedPath.missingReadEvidence(url)["remedy"])
        }
        return SenseFailure(code: "read_failed", message: "Could not read \(url.path): \(error.localizedDescription). Nothing was read.")
    }
}
