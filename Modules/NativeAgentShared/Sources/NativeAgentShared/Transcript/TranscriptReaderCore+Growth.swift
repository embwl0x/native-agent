import Foundation
import QuartzCore

// Blueprint: | `TranscriptReaderCore+Growth.swift` | A shown view, or a table turned to its other look, changing height in the document: its room opens or closes on the door's own ease (`growthEased`), one step per display frame, each step holding the reader's place (`keepingPlace`); at once under Reduce Motion or while its window is not drawn |

extension TranscriptReaderCore {
    public func growthBegins() -> Bool {
        guard !revealsAtOnce else { return false }
        if growthLink == nil {
            guard let link = displayLink(target: self, selector: #selector(stepGrowth(_:))) else { return false }
            link.add(to: .main, forMode: .common)
            growthLink = link
        }
        return true
    }

    @objc func stepGrowth(_ link: CADisplayLink) {
        if revealsAtOnce { return finishGrowth() }
        guard !growAttachments({ growthEased(since: $0) }) else { return }
        stopGrowth()
    }

    public func finishGrowth() {
        guard growthLink != nil else { return }
        _ = growAttachments { _ in 1 }
        stopGrowth()
    }

    public func stopGrowth() {
        growthLink?.invalidate()
        growthLink = nil
    }
}
