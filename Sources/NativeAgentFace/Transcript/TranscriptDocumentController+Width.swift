import AppKit
import NativeAgentShared
// Blueprint: | `TranscriptDocumentController+Width.swift` | The transcript's column width, text size and insets. A live resize lays only what shows; letting go restyles the rest once. |

extension TranscriptDocumentController {
    func changeContainerWidth(_ width: CGFloat, _ change: () -> Void) {
        let live = scrollView.inLiveResize
        if width.rounded() != containerWidth.rounded() { forgetFits() }
        let band = viewportBand(wide: !live)
        keepingPlace(editStart: lengths.count, removed: 0, inserted: 0) {
            change()
            containerWidth = width
            attachments.follow(columnWidth: replyWidth, dragged: live)
            if let band { refit(band) }
            layoutOffset = 0
        }
        layout.textViewportLayoutController.layoutViewport()
        textView.needsDisplay = true
        placeHostedViews()
        if live {
            widthRestyleOwed = true
        } else {
            drawSent(appModel?.chatSent[sessionID] ?? [])
            continueDocumentLayout()
        }
        guard !widthRestylePending else { return }
        widthRestylePending = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.widthRestylePending = false
            if !self.scrollView.inLiveResize { self.restyleForWidth() }
        }
    }

    func liveResizeEnded() {
        guard widthRestyleOwed else { continueDocumentLayout(); return }
        settleWidth()
    }

    func settleWidth() {
        widthRestyleOwed = false
        attachments.dragEnded()
        continueDocumentLayout()
        restyleForWidth()
    }

    func restyleForWidth() {
        if let environment {
            attachments.update(hostedData, environment: environment, columnWidth: replyWidth)
        }
        drawSent(appModel?.chatSent[sessionID] ?? [])
    }

    func requestRestyle() {
        guard let print else { return }
        if widthRestyleOwed, !scrollView.inLiveResize { return settleWidth() }
        guard Double(scale) != lastGeometry?.scale else { return }
        let next = geometry
        guard next.viewportHeight.isFinite, next.viewportHeight > 0 else { return }
        lastGeometry = next
        print.resize(next)
    }

    func setInsets(top: CGFloat, bottom: CGFloat) {
        let insets = scrollView.contentInsets, room = finding.room
        guard insets.top != top + room || insets.bottom != bottom else { return }
        keepingPlace(editStart: lengths.count, removed: 0, inserted: 0) {
            scrollView.contentInsets = NSEdgeInsets(top: top + room, left: 0, bottom: bottom, right: 0)
            scrollView.updateFade()
        }
    }

    func scaleChanged() {
        let next = TranscriptTextScale.scale
        guard next != scale else { return }
        scale = next
        turnLineBox.scale = next
        drawSent(appModel?.chatSent[sessionID] ?? [])
        requestRestyle()
    }
}
