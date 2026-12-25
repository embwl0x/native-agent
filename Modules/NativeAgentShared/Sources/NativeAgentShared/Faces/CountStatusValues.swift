import Foundation
// Blueprint: | `CountStatusValues.swift` | `CountStatusValues`: health, capture, download and notice facts drawn through the counts slot |

public struct CountStatusValues: FaceValue {
    public var health: RuntimeHealth?
    public var capture: ActivityCaptureFace?
    public var download: EmbeddingDownloadFace?
    public var toastQueues: [UUID: [SystemToast]] = [:]

    public init() {}
}

public struct ActivityCaptureFace: FaceValue {
    public enum Availability: FaceValue {
        case reading
        case available
        case unavailable(String)
    }

    public let isCapturing: Bool
    public let capturesTitles: Bool
    public let availability: Availability

    public init(isCapturing: Bool, capturesTitles: Bool, availability: Availability) {
        self.isCapturing = isCapturing
        self.capturesTitles = capturesTitles
        self.availability = availability
    }
}

public struct EmbeddingDownloadStatus: FaceValue {
    public var phase = "Not started"
    public var completed: Int64 = 0
    public var total: Int64 = 0
    public var running = false
    public var available = false
    public var installedRelease: String?
    public var cleanupFailure: String?

    public init() {}
}

public struct EmbeddingDownloadFace: FaceValue {
    public let status: EmbeddingDownloadStatus
    public let activating: Bool

    public init(status: EmbeddingDownloadStatus, activating: Bool) {
        self.status = status
        self.activating = activating
    }
}
