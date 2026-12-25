// Blueprint: | `TranscriptBlock+MessageActions.swift` | Structural admission for transcript message actions |

extension TranscriptBlock {
    public var allowsMessageActions: Bool {
        switch kind {
        case .foldHeadline, .foldDetail, .change, .gap, .attachment(.settings): false
        default: true
        }
    }
}
