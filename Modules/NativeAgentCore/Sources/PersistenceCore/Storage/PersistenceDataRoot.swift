import Foundation
import Darwin
// Blueprint: | `PersistenceDataRoot.swift` | Resolve process data roots, checkout stamps, the checkout persona destination and required conversation folders |


private let repoMarkerFiles: [String] = [
    "persona/SOUL.template.md",
    "script/init_persona.sh",
    "Package.swift",
]

private let processDataRoot = resolveDefaultDataRoot()

public func makeConversationFolders(dataRoot: URL) throws {
    for folder in ["chat/messages", "chat/archive/messages", "chat/session_state"] {
        try FileManager.default.createDirectory(at: dataRoot.appendingPathComponent(folder, isDirectory: true), withIntermediateDirectories: true)
    }
}

public func defaultDataRoot() -> URL {
    processDataRoot
}

public func defaultDataRoot(
    fileManager: FileManager = .default,
    environment: [String: String] = ProcessInfo.processInfo.environment
) -> URL {
    resolveDefaultDataRoot(
        fileManager: fileManager,
        environment: environment
    )
}

internal func resolveDefaultDataRoot(
    fileManager: FileManager = .default,
    environment: [String: String] = ProcessInfo.processInfo.environment
) -> URL {
    if let raw = environment["NATIVE_AGENT_DATA_ROOT"], !raw.isEmpty {
        return literalFileURL(raw)
    }

    if let repo = _repoPathStampTarget(fileManager: fileManager) {
        return repo.appendingPathComponent("data", isDirectory: true)
    }

    return applicationSupportDataRoot()
}

public func literalFileURL(_ path: String) -> URL {
    var components = URLComponents()
    components.scheme = "file"
    components.path = path
    return components.url ?? URL(fileURLWithPath: path)
}

public func defaultPersonaRoot(
    dataRoot: URL = defaultDataRoot(),
    fileManager: FileManager = .default
) -> URL {
    if let repo = resolveSandboxRepoRoot(dataRoot: dataRoot, fileManager: fileManager) {
        return repo.appendingPathComponent("persona", isDirectory: true)
    }
    return dataRoot.appendingPathComponent("persona", isDirectory: true)
}

public func missingLaunchRoots(
    dataRoot: URL,
    fileManager: FileManager = .default,
    environment: [String: String] = ProcessInfo.processInfo.environment
) -> [String] {
    var missing: [String] = []
    let envDataRoot = !(environment["NATIVE_AGENT_DATA_ROOT"] ?? "").isEmpty
    let stamp = envDataRoot ? nil : _repoPathStampFile(fileManager: fileManager)
    let tail = fileManager.fileExists(atPath: dataRoot.path) ? "." : ", which does not exist."
    if let stamp, stamp.text.isEmpty {
        missing.append("REPO_PATH (\(stamp.file.path)) is empty or unreadable, so the app would start on \(dataRoot.path)" + tail)
    } else if let stamp,
              !isValidRepoRootDir(dataRoot.deletingLastPathComponent(), fileManager: fileManager) {
        missing.append("""
            REPO_PATH names \(stamp.text), which is not a NativeAgent checkout (missing, or without Package.swift, script/init_persona.sh and \
            persona/SOUL.template.md), so the app would start on \(dataRoot.path)
            """ + tail)
    } else if let stamp, !fileManager.fileExists(atPath: dataRoot.path) {
        missing.append("""
            data/ is missing: REPO_PATH names \(stamp.text), which has no data/ folder, so the app would start on \(dataRoot.path), which does not \
            exist.
            """)
    } else if !fileManager.fileExists(atPath: dataRoot.path) {
        missing.append("The data root \(dataRoot.path) does not exist"
            + (envDataRoot ? " (set by NATIVE_AGENT_DATA_ROOT)." : "."))
    }

    let personaRoot = defaultPersonaRoot(dataRoot: dataRoot, fileManager: fileManager)
    if !fileManager.fileExists(atPath: personaRoot.appendingPathComponent("SOUL.md").path) {
        missing.append("SOUL.md is missing from \(personaRoot.path). The persona would start empty there.")
    }
    return missing
}

public func applicationSupportDataRoot(
    appBundleIdentifier: String? = currentAppBundleIdentifier()
) -> URL {
    let folder = appSupportFolderName(for: appBundleIdentifier)
    return URL.applicationSupportDirectory.appendingPathComponent(folder, isDirectory: true)
}

public let canonicalPublicBundleIdentifier = "io.github.embwl0x.nativeagent.mac"

public func currentAppBundleIdentifier(bundle: Bundle = .main) -> String? {
    guard bundle.bundleURL.pathExtension == "app" else { return nil }
    return bundle.bundleIdentifier
}

func appSupportFolderName(for bundleIdentifier: String?) -> String {
    guard let identifier = bundleIdentifier?
            .trimmingCharacters(in: .whitespacesAndNewlines),
          !identifier.isEmpty,
          identifier != canonicalPublicBundleIdentifier
    else { return "NativeAgent" }
    let safe = identifier.map { $0 == "/" || $0 == ":" ? "-" : $0 }
    return "NativeAgent-" + String(safe)
}

private func _repoPathStampFile(
    fileManager: FileManager
) -> (file: URL, text: String)? {
    var bases: [URL] = []
    if let res = Bundle.main.resourceURL { bases.append(res) }
    bases.append(Bundle.main.bundleURL
        .appendingPathComponent("Contents", isDirectory: true)
        .appendingPathComponent("Resources", isDirectory: true))
    bases.append(Bundle.main.bundleURL)
    for base in bases {
        let stamp = base.appendingPathComponent("REPO_PATH")
        guard fileManager.fileExists(atPath: stamp.path) else { continue }
        let text = fileManager.contents(atPath: stamp.path).flatMap { String(data: $0, encoding: .utf8) }
        return (stamp, text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "")
    }
    return nil
}

private func _repoPathStampTarget(
    fileManager: FileManager
) -> URL? {
    guard let stamp = _repoPathStampFile(fileManager: fileManager) else {
        return nil
    }
    return URL(fileURLWithPath: stamp.text.isEmpty ? "/" : stamp.text).resolvingSymlinksInPath()
}

internal func isValidRepoRootDir(
    _ candidate: URL,
    fileManager: FileManager
) -> Bool {
    for marker in repoMarkerFiles {
        let m = candidate.appendingPathComponent(marker)
        if !fileManager.fileExists(atPath: m.path) { return false }
    }
    return true
}

public func checkoutPersonaDestination(dataRoot: URL, fileManager: FileManager = .default) -> URL? {
    let checkout = dataRoot.deletingLastPathComponent()
    guard repoMarkerFiles.filter({ !$0.hasPrefix("persona/") })
        .allSatisfy({ fileManager.fileExists(atPath: checkout.appendingPathComponent($0).path) }) else { return nil }
    return checkout.appendingPathComponent("persona", isDirectory: true)
}

public func resolveSandboxRepoRoot(
    dataRoot: URL = defaultDataRoot(),
    fileManager: FileManager = .default
) -> URL? {
    let parent = dataRoot.deletingLastPathComponent()
    if parent.path.isEmpty || parent.path == "/" { return nil }
    if parent.lastPathComponent == "Application Support"
        || parent.path.hasSuffix("/Library/Application Support") {
        return nil
    }
    guard isValidRepoRootDir(parent, fileManager: fileManager) else { return nil }
    return parent
}
