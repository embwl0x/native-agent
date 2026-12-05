import Foundation
// Blueprint: | `FaceThreadLine.swift` | Thread line speaker, text and receipt |

public struct FaceThreadLine: Codable, Sendable, Equatable {
    public var id: String
    public var speaker: String
    public var text: String
    public var date: Date?
    public var session: String?
    public var receipt: String?
    public var failure: WireFailure?
    public init(id: String, speaker: String, text: String, date: Date?, session: String?, receipt: String?, failure: WireFailure?) {
        self.id = id
        self.speaker = speaker
        self.text = text
        self.date = date
        self.session = session
        self.receipt = receipt
        self.failure = failure
    }
}
