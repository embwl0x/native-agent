import PersistenceCore
// Blueprint: | `DeliveryEntry.swift` | One retained reply delivery by destination and standing |

struct DeliveryEntry: DoorAnswer {
    let id: String
    let agent: String
    var agentName: String? = nil
    let deliveryOutcome: String
    var source: String?
    var recoveryNote: String?
    var deliveryUpdatedAt: String?

    init(_ row: ReplyReceipt, whole: Bool) {
        id = row.id
        agent = row.agent
        deliveryOutcome = row.standing.rawValue
        guard whole else { return }
        source = row.source
        recoveryNote = row.restored ? DataRootLife.stoppedReason : row.cause ?? "\(Asked.relativePath), record \(row.key)"
        deliveryUpdatedAt = row.updated
    }
}
