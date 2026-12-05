// Blueprint: | `ChatToolSessionContext.swift` | Tool session context and reply routing with destination and inline-card eligibility |

public enum ChatToolSessionContext {
    public struct ReplyRoute: Sendable, Equatable {
        public let surface: String
        public let destinationId: String?
        public let threadId: String?
        public let sourceKey: String?
        public let replyTo: String?
        public let correlationId: String?
        public let requesterUserId: String?

        public init(
            surface: String,
            destinationId: String? = nil,
            threadId: String? = nil,
            sourceKey: String? = nil,
            replyTo: String? = nil,
            correlationId: String? = nil,
            requesterUserId: String? = nil
        ) {
            self.surface = surface
            self.destinationId = destinationId
            self.threadId = threadId
            self.sourceKey = sourceKey
            self.replyTo = replyTo
            self.correlationId = correlationId
            self.requesterUserId = requesterUserId
        }

        public var stringFields: [String: String] {
            ["surface": surface, "destinationId": destinationId, "threadId": threadId,
             "sourceKey": sourceKey, "replyTo": replyTo, "correlationId": correlationId,
             "requesterUserId": requesterUserId].compactMapValues { $0 }
        }

        /// Only Mac and iPhone routes draw cards; other routes need prose. Check the route because bridges can use the chat surface.
        public var rendersInlineCards: Bool {
            switch surface.lowercased() {
            case "chat", "app", "ios": true
            default: false
            }
        }
    }


}
