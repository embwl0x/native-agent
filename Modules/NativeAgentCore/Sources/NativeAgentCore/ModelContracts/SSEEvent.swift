import Foundation
// Blueprint: | `SSEEvent.swift` | Framed server-sent event |

public struct SSEEvent: Sendable, Equatable {
    public let event: String?
    public let payload: Data
    public var data: String { String(decoding: payload, as: UTF8.self) }
    package var isDone: Bool { payload.elementsEqual("[DONE]".utf8) }

    public init(event: String?, data: String) {
        self.event = event
        payload = Data(data.utf8)
    }

    init(event: String?, payload: Data) {
        self.event = event
        do {
            _ = try UTF8Span(validating: payload.span)
            self.payload = payload
        } catch {
            self.payload = Data(String(decoding: payload, as: UTF8.self).utf8)
        }
    }
}
