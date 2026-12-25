import AppKit
import NativeAgentShared
import SwiftUI
// Blueprint: | `TranscriptFromAbove.swift` | `TranscriptFromAbove`: one chat window's conversation seen from above, in its sittings: how far off it is seen, as the fingers have it or on its way up or down, the sitting being read and the height it is held at, the sittings asked of the body as it rises and kept for the next time, the sitting being opened, up until its words stand, and the way back to the line that was read, by Escape too; whatever takes the reader to a place brings the talk near again |

@MainActor @Observable
final class TranscriptFromAbove: FaceEscapeHolder {
    static let reach: CGFloat = 0.5
    private static let turns: CGFloat = 0.35

    private(set) var sittings: [TalkSitting] = []
    private(set) var isOpen = false
    private(set) var isAbove = false
    private(set) var isSettled = false
    private(set) var distance: CGFloat = 0
    private(set) var height: CGFloat = 0.5
    private(set) var reading: String?
    private(set) var opening = false
    private(set) var takesKeys = false
    @ObservationIgnored weak var controller: TranscriptDocumentController? { didSet { if controller !== oldValue { forget() } } }
    @ObservationIgnored var hasKeys = false
    @ObservationIgnored private var row = Int.max
    @ObservationIgnored private var pulled: CGFloat = 0
    @ObservationIgnored private var inHand = false
    @ObservationIgnored private var stands = false
    @ObservationIgnored private var rises = false
    @ObservationIgnored private var moved = false
    @ObservationIgnored private var home: TranscriptPlace?
    @ObservationIgnored private var asking: Task<Void, Never>?
    @ObservationIgnored private weak var typist: NSResponder?

    func toggle() {
        guard let controller, controller.seenFromAbove else { return }
        if isAbove || rises { _ = closes(); return }
        takesKeys = true
        typist = TranscriptFind.owner(of: controller.textView.window?.firstResponder)
        let middle = (controller.readingTop + controller.readingBottom) / 2
        rise(over: controller.row(at: middle), at: controller.height(of: middle))
        settle(above: true)
    }

    func pull(_ magnification: CGFloat, at y: CGFloat) {
        guard let controller else { return }
        if !inHand { (inHand, pulled) = (true, -distance * Self.reach) }
        pulled += magnification
        if !isOpen {
            guard pulled < 0 else { return }
            rise(over: controller.row(at: y), at: controller.height(of: y))
        }
        distance = min(1, max(0, -pulled / Self.reach))
    }

    func letGoPull() {
        guard inHand else { return }
        inHand = false
        if isOpen { settle(above: distance > Self.turns) }
    }

    func pull(_ magnification: CGFloat, into sitting: TalkSitting, at height: CGFloat, top: CGFloat) {
        if !inHand {
            guard magnification > 1 else { return }
            inHand = true
            enter(sitting, at: height, top: top)
        }
        isSettled = false
        distance = 1 - min(1, max(0, (magnification - 1) / (2 * Self.reach)))
    }

    func letGoSitting() {
        guard inHand else { return }
        inHand = false
        if distance > 1 - Self.turns {
            giveUpOpening()
            settle(above: true)
        } else if !opening { settle(above: false) }
    }

    func press(_ sitting: TalkSitting, at height: CGFloat, top: CGFloat) {
        guard isAbove, !opening else { return }
        enter(sitting, at: height, top: top)
        if !opening { settle(above: false) }
    }

    func listStands(_ now: Bool) {
        stands = now
        if now, rises { settle(above: true) }
    }

    func opened() {
        guard opening else { return }
        opening = false
        if !inHand { settle(above: false) }
    }

    func land() {
        giveUpOpening()
        guard isOpen, !inHand, isAbove || rises || distance > 0 else { return }
        settle(above: false)
    }

    func stay() {
        guard opening else { return }
        opening = false
        if !inHand { settle(above: true) }
    }

    func closes() -> Bool {
        guard isAbove || rises else { return false }
        if moved {
            moved = false
            giveUpOpening()
            controller?.stand(again: home)
        }
        settle(above: false)
        return true
    }

    func forget() {
        guard isOpen || !sittings.isEmpty else { return }
        end()
        distance = 0
        sittings = []
    }

    private func giveUpOpening() {
        guard opening else { return }
        opening = false
        controller?.forgetReveal()
    }

    private func rise(over row: Int, at height: CGFloat) {
        guard let controller, !isOpen else { return }
        (self.row, self.height, home, moved) = (row, height, controller.atEnd ? nil : controller.topPlace(), false)
        reading = TalkSitting.read(at: row, in: sittings)?.id
        isOpen = true
        controller.hover(atViewPoint: nil)
        asking?.cancel()
        asking = Task { [weak self] in
            do {
                let sittings = try await controller.sittings()
                guard !Task.isCancelled else { return }
                self?.take(sittings)
            } catch {
                guard !Task.isCancelled, let self else { return }
                asking = nil
                controller.showToast(error.localizedDescription)
                if sittings.isEmpty { settle(above: false) }
            }
        }
    }

    private func take(_ next: [TalkSitting]) {
        guard isOpen else { return }
        asking = nil
        guard !next.isEmpty else {
            sittings = []
            if isAbove { inHand = false }
            controller?.showToast("Nothing has been said here yet.")
            return settle(above: false)
        }
        guard next != sittings else { return }
        let first = sittings.isEmpty
        if first || !moved { reading = TalkSitting.read(at: row, in: next)?.id }
        if first, inHand { NativeAgentMotion.show(.arrived) { sittings = next } } else { sittings = next }
    }

    private func enter(_ sitting: TalkSitting, at height: CGFloat, top: CGFloat) {
        self.height = height
        guard let controller, sitting.id != reading || moved else { return }
        (reading, moved) = (sitting.id, true)
        if sitting.id == sittings.last?.id {
            controller.goToLatest()
        } else {
            opening = true
            controller.open(sitting.id, under: top)
        }
    }

    private func settle(above wanted: Bool) {
        guard !inHand else { return }
        let above = wanted && (asking != nil || !sittings.isEmpty)
        rises = above && !stands
        guard !rises else { return }
        isAbove = above
        isSettled = false
        NativeAgentMotion.show(.moved) { distance = above ? 1 : 0 } settled: { [weak self] in self?.settled(above: above) }
        controller?.noteSight()
    }

    private func settled(above: Bool) {
        guard isAbove == above, !inHand, !rises else { return }
        if above { isSettled = true } else { end() }
    }

    private func end() {
        asking?.cancel()
        asking = nil
        let typed = takesKeys && hasKeys ? typist : nil
        (isOpen, isAbove, isSettled, opening, takesKeys, rises, inHand, moved) = (false, false, false, false, false, false, false, false)
        (reading, home, typist) = (nil, nil, nil)
        if let typed { controller?.textView.window?.makeFirstResponder(typed) }
    }
}
