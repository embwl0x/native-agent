import Foundation
// Blueprint: | `UpdatePresentationEvent.swift` | Update prompt, progress and result payload |

public enum UpdatePresentationEvent: Codable, Sendable, Equatable {
    case permission(request: Data)
    case checking
    case found(item: Data, state: Data)
    case releaseNotes(Data)
    case releaseNotesFailed(detail: String)
    case notFound(error: Data)
    case failed(error: Data)
    case downloading
    case expectedLength(UInt64)
    case receivedLength(UInt64)
    case extracting
    case extractionProgress(Double)
    case ready
    case installing(applicationTerminated: Bool)
    case installed(relaunched: Bool)
    case dismiss, focus
}
