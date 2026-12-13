import Darwin
import Foundation
import Synchronization
// Blueprint: | `NativeAgentPublicSafety.swift` | Resolve public-safe mode, completed onboarding and neutral-organism admission |

public enum NativeAgentPublicSafety {
    public static let publicSafeModeEnvironmentKey = "NATIVEAGENT_PUBLIC_SAFE_MODE"
    package static let completionIntentPath = "onboarding/pending-completion.json"
    package static let resetIntentPath = "onboarding/pending-reset.json"
    package static let completionMarkerPath = ".onboarded"

    private static let completionMarkerPrefix = "completed_at="
    private static let onboardingEvidence = Mutex(())
    private static let completionTimestamp: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        return formatter
    }()

    public static func isPublicSafeMode(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        resourcesURL: URL? = Bundle.main.resourceURL,
        bundleURL: URL = Bundle.main.bundleURL
    ) -> Bool {
        if let raw = environment[publicSafeModeEnvironmentKey]?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           !raw.isEmpty {
            return ["1", "true", "yes", "on"].contains(raw)
        }

        guard let resourcesURL else { return false }
        let fm = FileManager.default
        if fm.fileExists(atPath: resourcesURL.appendingPathComponent("REPO_PATH").path) {
            return false
        }
        guard bundleURL.pathExtension == "app" else { return false }
        return fm.fileExists(atPath: resourcesURL.appendingPathComponent("VERSION").path)
    }

    public static func hasCompletedOnboarding(dataRoot: URL) -> Bool {
        (try? checkedOnboardingCompletion(dataRoot: dataRoot)) == true
    }

    package static func checkedOnboardingCompletion(dataRoot: URL) throws -> Bool {
        try onboardingEvidence.withLock { _ in
            for pending in [completionIntentPath, resetIntentPath] {
                if try onboardingEntryExists(at: dataRoot.appendingPathComponent(pending)) { return false }
            }
            return try hasCompletionMarker(at: dataRoot.appendingPathComponent(completionMarkerPath))
        }
    }

    package static func publishOnboardingIntent(_ publish: () throws -> Void) rethrows {
        try onboardingEvidence.withLock { _ in try publish() }
    }

    package static func onboardingEntryExists(at path: URL) throws -> Bool {
        var info = stat()
        if unsafe lstat(path.path, &info) == 0 { return true }
        let code = errno
        if code == ENOENT { return false }
        throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
    }

    package static func completionMarkerBody(at date: Date = Date()) -> String {
        completionMarkerPrefix + completionTimestamp.string(from: date) + "\n"
    }

    private static func hasCompletionMarker(at path: URL) throws -> Bool {
        let fd = unsafe open(path.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        if fd < 0 {
            let code = errno
            if code == ENOENT { return false }
            throw markerError(at: path, detail: POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO).localizedDescription)
        }
        defer { unsafe close(fd) }
        var info = stat()
        guard unsafe fstat(fd, &info) == 0 else {
            let code = errno
            throw markerError(at: path, detail: POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO).localizedDescription)
        }
        guard info.st_mode & S_IFMT == S_IFREG else { throw markerError(at: path, detail: "Expected a regular file.") }
        return true
    }

    private static func markerError(at path: URL, detail: String) -> CocoaError {
        CocoaError(.fileReadUnknown, userInfo: [NSFilePathErrorKey: path.path,
            NSLocalizedDescriptionKey: "Could not verify setup completion at \(path.path). \(detail)"])
    }

    public static func shouldForceNeutralOrganism(
        dataRoot: URL,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        resourcesURL: URL? = Bundle.main.resourceURL,
        bundleURL: URL = Bundle.main.bundleURL
    ) -> Bool {
        isPublicSafeMode(environment: environment, resourcesURL: resourcesURL, bundleURL: bundleURL)
            && !hasCompletedOnboarding(dataRoot: dataRoot)
    }
}
