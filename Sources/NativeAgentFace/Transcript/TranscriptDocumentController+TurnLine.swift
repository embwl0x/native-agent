import AppKit
import Foundation
import NativeAgentShared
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
        if shows != turnLineShown {
            turnLineShown = shows
            if shows { placeTurnLine() }
            host.passes = !shows
            updateTurnLineActivity()
            NSAnimationContext.runAnimationGroup { context in
                context.duration = NativeAgentMotion.standardDuration
                host.animator().alphaValue = shows ? 1 : 0
            }
        }
        let reserved = shows ? turnLineReport.height : 0
        if reserved != turnLineHeight {
            turnLineHeight = reserved
            if !pendingOpen { keepingPlace(editStart: lengths.count, removed: 0, inserted: 0) {} }
        }
        placeTurnLine()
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
