import CoreGraphics
import UIKit
// Blueprint: | `ComposerUITextView.swift` | UIKit editor width, and the one word that its height changed: a letter that leaves the height alone lays out nothing around it |

final class ComposerUITextView: UITextView {
    var onLayoutWidth: ((CGFloat) -> Void)?
    var measuredFont: UIFont?
    private var lastLayoutWidth: CGFloat = 0

    override func invalidateIntrinsicContentSize() {
        if font != measuredFont { heightChanged() }
    }

    func heightChanged() { super.invalidateIntrinsicContentSize() }

    override func layoutSubviews() {
        super.layoutSubviews()
        let width = bounds.width
        if width > 0, width != lastLayoutWidth {
            lastLayoutWidth = width
            onLayoutWidth?(width)
        }
    }
}
