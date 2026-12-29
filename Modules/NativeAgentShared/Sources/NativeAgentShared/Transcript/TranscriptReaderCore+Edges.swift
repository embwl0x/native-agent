import Foundation
import CoreGraphics
import SwiftUI
#if canImport(AppKit)
import AppKit
#else
import UIKit
#endif
// Blueprint: | `TranscriptReaderCore+Edges.swift` | Put a grip over the actual selectable quantity on either screen and reserve the same space below its paragraph throughout exploration |

final class AnswerEdgeFragment: TranscriptFragment {
    var room: CGFloat = 0
    override var bottomMargin: CGFloat { room }
}

extension TranscriptReaderCore {
    struct EdgeHosts {
        var grips: [TranscriptPlatformView] = []
        var cases: TranscriptPlatformView?
        var views: [TranscriptPlatformView] { grips + (cases.map { [$0] } ?? []) }
    }

    public var edgeViews: [TranscriptPlatformView] { edgeHosts.values.flatMap(\.views) }

    func clearEdges() {
        for view in edgeViews { view.removeFromSuperview() }
        edgeHosts.removeAll()
        edgeLooks.removeAll()
        edgeBlocks.removeAll()
        folds.edgeRoom.removeAll()
    }

    func followEdge(_ block: TranscriptBlock) {
        if block.answerEdge != nil { edgeBlocks.insert(block.id) }
        else if !edgeBlocks.isEmpty { edgeBlocks.remove(block.id) }
    }

    func forgetChangedEdges() {
        for (id, look) in edgeLooks where knownBlock(id)?.answerEdge != look.edge {
            edgeHosts.removeValue(forKey: id)?.views.forEach { $0.removeFromSuperview() }
            edgeLooks[id] = nil
            folds.edgeRoom[id] = nil
        }
    }

    private func edgeLook(_ block: TranscriptBlock) -> AnswerEdgeLook? {
        guard let edge = block.answerEdge, live?.messageID != block.messageID, !hiddenLive.contains(block.id) else { return nil }
        if let look = edgeLooks[block.id], look.edge == edge { return look }
        let look = AnswerEdgeLook(edge, at: block, reader: self)
        edgeLooks[block.id] = look
        return look
    }

    public func showChange(_ point: AnswerEdge.Crossing, in block: TranscriptBlock) -> Bool {
        guard let look = edgeLook(block), look.edge.contains(point) else { return false }
        look.select(point)
        return true
    }

    func reserveCases(_ id: String, open: Bool) {
        guard let at = index[id], lengths[at] > 0 else { return }
        let range = NSRange(location: start(at), length: lengths[at])
        keepingPlace(editStart: at, removed: 0, inserted: 0, follows: false) {
            #if os(macOS)
            folds.edgeRoom[id] = open ? 144 : nil
            #else
            folds.edgeRoom[id] = open ? max(188, UIFont.preferredFont(forTextStyle: .subheadline).lineHeight * 8) : nil
            #endif
            content.performEditingTransaction {
                storage.beginEditing()
                storage.edited(.editedAttributes, range: range, changeInLength: 0)
                storage.endEditing()
            }
            layOutDocument(fromBlock: at)
            layout.textViewportLayoutController.layoutViewport()
        }
        continueDocumentLayout()
        placeHostedViews()
    }

    public func revealCases(_ id: String) {
        guard let at = index[id], let height = folds.edgeRoom[id], let frame = blockFrame(at),
              let bottom = revealBottom else { return }
        let end = frame.maxY + textOrigin.y
        let shift = min(end - height - readingTop, max(0, end - bottom))
        guard abs(shift) > 1 else { return }
        moving { shiftScroll(by: shift) }
        didMove()
    }

    public func placeEdges(in view: TranscriptPlatformView, below top: TranscriptPlatformView? = nil) {
        guard !edgeBlocks.isEmpty || !edgeHosts.isEmpty else { return }
        let visible = Set(shown.blocks[viewportPositions].compactMap { block -> String? in
            guard block.answerEdge != nil, live?.messageID != block.messageID, !hiddenLive.contains(block.id) else { return nil }
            return block.id
        })
        for id in edgeHosts.keys where !visible.contains(id) {
            edgeHosts.removeValue(forKey: id)?.views.forEach { $0.removeFromSuperview() }
        }
        for id in visible {
            guard let at = index[id], let look = edgeLook(shown.blocks[at]),
                  lengths[at] >= NSMaxRange(look.edge.grip),
                  let from = location(at: start(at) + look.edge.grip.location),
                  let to = location(at: start(at) + NSMaxRange(look.edge.grip)),
                  let range = NSTextRange(location: from, end: to) else { continue }
            var frames: [CGRect] = []
            layout.enumerateTextSegments(in: range, type: .standard, options: .rangeNotRequired) { _, segment, _, _ in
                if segment.width > 0 { frames.append(segment) }
                return true
            }
            var hosts = edgeHosts[id] ?? EdgeHosts()
            while hosts.grips.count > frames.count { hosts.grips.removeLast().removeFromSuperview() }
            for (index, frame) in frames.enumerated() {
                if index == hosts.grips.count {
                    hosts.grips.append(hostEdge(AnswerEdgeGrip(look: look).accessibilityHidden(index > 0), in: view, below: top))
                }
                let rect = frame.offsetBy(dx: textOrigin.x, dy: textOrigin.y)
                if hosts.grips[index].frame != rect { hosts.grips[index].frame = rect }
            }
            if let height = folds.edgeRoom[id], let frame = blockFrame(at),
               let style = unsafe storage.attribute(.paragraphStyle, at: start(at), effectiveRange: nil) as? NSParagraphStyle {
                let width = layout.textContainer?.size.width ?? frame.width
                let rect = CGRect(x: style.firstLineHeadIndent + textOrigin.x, y: frame.maxY + textOrigin.y - height,
                                  width: max(1, width - style.firstLineHeadIndent + style.tailIndent), height: height)
                if hosts.cases == nil { hosts.cases = hostEdge(AnswerEdgeCases(look: look), in: view, below: top) }
                if hosts.cases?.frame != rect { hosts.cases?.frame = rect }
            } else {
                hosts.cases?.removeFromSuperview()
                hosts.cases = nil
            }
            edgeHosts[id] = hosts
        }
    }

    private func hostEdge(_ body: some View, in view: TranscriptPlatformView, below top: TranscriptPlatformView?) -> TranscriptPlatformView {
        #if canImport(AppKit)
        let host = NSHostingView(rootView: body)
        host.sizingOptions = []
        if let top, unsafe top.superview === view { view.addSubview(host, positioned: .below, relativeTo: top) }
        else { view.addSubview(host) }
        #else
        let host = UIHostingConfiguration { body }.margins(.all, 0).makeContentView()
        host.backgroundColor = .clear
        view.addSubview(host)
        #endif
        return host
    }
}
