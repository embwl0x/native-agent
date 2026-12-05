// Blueprint: | `TranscriptBlock+MessageActions.swift` | Structural admission for transcript message actions |

extension TranscriptBlock {
    public var allowsMessageActions: Bool {
        switch kind {
        case .foldHeadline, .foldDetail, .gap: false
        default: true
        }
    }
}
