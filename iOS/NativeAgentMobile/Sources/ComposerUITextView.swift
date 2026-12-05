import CoreGraphics
import UIKit
// Blueprint: | `ComposerUITextView.swift` | UIKit editor width and intrinsic size invalidation |

final class ComposerUITextView: UITextView {
    var onLayoutWidth: ((CGFloat) -> Void)?
    private var lastLayoutWidth: CGFloat = 0

    override func layoutSubviews() {
        super.layoutSubviews()
        let width = bounds.width
        if width > 0, width != lastLayoutWidth {
            lastLayoutWidth = width
            onLayoutWidth?(width)
        }
    }
}
