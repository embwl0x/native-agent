import AppKit
import Foundation
import NativeAgentShared
import QuartzCore
import SwiftUI

// Blueprint: | `TranscriptDocumentController+TurnLine.swift` | The turn line's place in the document: hosted below the last paragraph for the whole running turn, its height part of the document's end, ticking only while its window is on screen |

extension TranscriptDocumentController {
    func mountTurnLine(environment: EnvironmentValues) {
        guard !quiet, presentation == "conversation", let appModel else { return }
        let box = turnLineBox
        if box.sessionID != sessionID { box.sessionID = sessionID }
        if box.scale != scale { box.scale = scale }
        if box.environment == nil || TranscriptTurnLineBox.Traits(environment) != box.traits {
            box.traits = TranscriptTurnLineBox.Traits(environment)
            box.environment = environment
        }
        if turnLineHost == nil {
            box.report = { [weak self] report in self?.turnLineReported(report) }
            let host = TranscriptTurnLineHost(rootView: TranscriptTurnLineRoot(box: box, appModel: appModel))
            host.sizingOptions = []
            host.safeAreaRegions = []
            host.alphaValue = 0
            textView.addSubview(host)
            turnLineHost = host
        }
        updateTurnLineActivity()
    }

    func forgetTurnLine() {
        turnLineHeight = 0
        turnLineShown = false
        turnLineHost?.passes = true
        turnLineHost?.alphaValue = 0
        turnLineEase = nil
        turnLineLink?.invalidate()
        turnLineLink = nil
        updateTurnLineActivity()
    }

    func hostsTurnLine(_ view: NSView) -> Bool {
        view === turnLineHost && turnLineShown
    }

    func isTurnLine(_ view: NSView) -> Bool {
        view === turnLineHost
    }

    private func turnLineReported(_ report: TranscriptTurnLine.Report) {
        guard report != turnLineReport else { return }
        turnLineReport = report
        refreshTurnLine()
    }

    func refreshTurnLine() {
        guard let host = turnLineHost else { return }
        let shows = turnLineReport.session == sessionID && turnLineReport.shown
        let turned = shows != turnLineShown
        if turned {
            turnLineShown = shows
            if shows { placeTurnLine() }
            host.passes = !shows
            updateTurnLineActivity()
        }
        let reserved = shows ? turnLineReport.height : 0
        if turned || reserved != (turnLineEase?.to ?? turnLineHeight) {
            turnLineEase = (turnLineHeight, reserved, host.alphaValue, CACurrentMediaTime())
            if turnLineLink == nil, !revealsAtOnce, let link = displayLink(target: self, selector: #selector(stepTurnLine(_:))) {
                link.add(to: .main, forMode: .common)
                turnLineLink = link
            }
            stepTurnLine(nil)
        }
        placeTurnLine()
    }

    @objc func stepTurnLine(_ link: CADisplayLink?) {
        guard let ease = turnLineEase, let host = turnLineHost else { return }
        let elapsed = revealsAtOnce ? 1 : min(1, (CACurrentMediaTime() - ease.start) / NativeAgentMotion.standardDuration)
        let t = CGFloat(elapsed * elapsed * (3 - 2 * elapsed))
        host.alphaValue = ease.alpha + ((turnLineShown ? 1 : 0) - ease.alpha) * t
        let height = ease.from + (ease.to - ease.from) * t
        if elapsed >= 1 {
            turnLineEase = nil
            turnLineLink?.invalidate()
            turnLineLink = nil
        }
        guard height != turnLineHeight else { return }
        turnLineHeight = height
        if !pendingOpen { keepingPlace(editStart: lengths.count, removed: 0, inserted: 0) {} }
    }

    func placeTurnLine() {
        guard let host = turnLineHost, turnLineShown else { return }
        let origin = textView.textContainerOrigin
        let top = lastFragmentFrame(ensuringLayout: false).map { $0.maxY + origin.y } ?? origin.y
        let frame = NSRect(x: origin.x, y: top, width: containerWidth, height: max(1, turnLineReport.height))
        if host.frame != frame { host.frame = frame }
    }

    func updateTurnLineActivity() {
        let window = textView.window
        let onScreen = window.map { $0.isVisible && $0.occlusionState.contains(.visible) } ?? false
        let active = pageVisible && onScreen && turnLineShown
        if turnLineBox.active != active { turnLineBox.active = active }
    }

    @objc func turnLineWindowChanged(_ note: Notification) {
        guard let window = note.object as? NSWindow, window === textView.window else { return }
        updateTurnLineActivity()
    }
}
