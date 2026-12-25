import Foundation
import NativeAgentCore
import Synchronization
// Blueprint: | `SettledDocuments.swift` | `SettledDocuments`: the documents one turn's model was given, each with the row it came on. Their short forms are written there once, when the exchange settles |

final class SettledDocuments: NativeAgentCore.TurnPart, Sendable {
    static let unset: SettledDocuments? = nil

    struct Document: Sendable {
        let runID: String
        let whole: String
        let short: String
    }

    private let delivered = Mutex<[Document]>([])

    func deliver(_ document: Document) {
        delivered.withLock { held in
            if !held.contains(where: { $0.runID == document.runID }) { held.append(document) }
        }
    }

    func settle(sessionID: String, dataRoot: URL) async {
        let documents = delivered.withLock { held in
            defer { held = [] }
            return held
        }
        for document in documents { await SentTurnContext.settle(document, sessionID: sessionID, dataRoot: dataRoot) }
    }
}
