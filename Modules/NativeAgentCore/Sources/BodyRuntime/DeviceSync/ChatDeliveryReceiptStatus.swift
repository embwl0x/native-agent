// Blueprint: | `ChatDeliveryReceiptStatus.swift` | Saved outbound receipt vocabulary, including pre-dispatch refusal, and delivery confirmation. |

/// Receipts describe only observed Mac boundaries; phone fetch, display and acknowledgement require signed return evidence.
enum ChatDeliveryReceiptStatus: String, Sendable {
    case failedBeforeDispatch = "failed_before_dispatch"
    case dispatchReserved = "dispatch_reserved"
    case submissionUnknown = "submission_unknown"
    /// CloudKit accepted the outbound record, but iOS has not acknowledged it.
    case acceptedByTransport = "accepted_by_transport"
    case deliveredToMac = "delivered_to_mac"
    case confirmedByPeer = "confirmed_by_peer"
    var deliveryConfirmed: Bool {
        switch self {
        case .failedBeforeDispatch, .dispatchReserved, .submissionUnknown, .acceptedByTransport:
            return false
        case .deliveredToMac, .confirmedByPeer:
            return true
        }
    }
}
