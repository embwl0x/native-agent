import Foundation
import QuartzCore
import SwiftUI
#if canImport(AppKit)
import AppKit
public typealias TranscriptPlatformView = NSView
public typealias TranscriptHostingController<Root: View> = NSHostingController<Root>
#else
import UIKit
public typealias TranscriptPlatformView = UIView
public typealias TranscriptHostingController<Root: View> = UIHostingController<Root>
#endif

// Blueprint: | `TranscriptAttachmentHosts.swift` | `TranscriptAttachmentHosts`, `TranscriptAttachmentFrame`: one retained hosted view per attachment block, measured at the column width (a drag of the window's edge keeps each last measured height and measures once when it ends), placed over its paragraph while it is on screen, its box told as it comes into and goes out of sight (`sighted`), a change of height while in sight eased where its box asks for it or its reader turned it here (`turning`, over once its own new height stands), (`grow`, stepped by the reader that owns the motion, the view cut at the room it has so far, and at its full height at once when it goes out of sight), and out of the window's tree once the document lets its paragraph go, a block of a known height hosted only when it is first on screen, and the self-measuring root it draws in |

@MainActor
open class TranscriptAttachmentHosts<Box: AnyObject, Root: View> {
    public typealias Host = TranscriptHostingController<Root>

    public final class Entry {
        public var ref: TranscriptAttachmentRef
        public let role: String
        public let box: Box
        public let host: Host
        public let attachment: TranscriptAttachment
        var measuredWidth: CGFloat = 0
        var size: CGSize

        init(ref: TranscriptAttachmentRef, role: String, box: Box, host: Host, attachment: TranscriptAttachment) {
            self.ref = ref
            self.role = role
            self.box = box
            self.host = host
            self.attachment = attachment
            size = attachment.bounds.size
        }
    }

    public var sizesChanged: (_ blockIDs: Set<String>, _ relaid: Bool) -> Void = { _, _ in }
    public var growthBegins: () -> Bool = { false }
    public var readingTop: () -> CGFloat = { 0 }
    public private(set) var turning: (blockID: String, byTop: Bool, then: (() -> Void)?)?
    public private(set) var columnWidth: CGFloat = 0
    private var entries: [String: Entry] = [:]
    private var asleep: [String: (ref: TranscriptAttachmentRef, role: String, attachment: TranscriptAttachment)] = [:]
    private var mounted: Set<ObjectIdentifier> = []
    private var visible: Set<String> = []
    private var pending: Set<String> = []
    private var measureScheduled = false
    private var isDragged = false
    private var growing: [String: (from: CGFloat, since: CFTimeInterval)] = [:]

    public init() {}

    public func retained(blockID: String, ref: TranscriptAttachmentRef, role: String, rebind: (Box) -> Void,
                         make: (_ resized: @escaping () -> Void) -> (box: Box, host: Host)) -> NSTextAttachment {
        if let entry = entries[blockID] {
            if entry.ref != ref {
                entry.ref = ref
                rebind(entry.box)
                remeasure(blockID)
            } else if unsafe entry.host.view.superview == nil, bringCurrent(entry.box) || entry.measuredWidth != columnWidth {
                measure(entry)
            }
            return entry.attachment
        }
        let made = make { [weak self] in self?.remeasure(blockID) }
        let entry = Entry(ref: ref, role: role, box: made.box, host: made.host,
                          attachment: asleep.removeValue(forKey: blockID)?.attachment ?? TranscriptAttachment(blockID: blockID))
        entries[blockID] = entry
        measure(entry)
        return entry.attachment
    }

    public func sleeping(blockID: String, ref: TranscriptAttachmentRef, role: String, height: CGFloat) -> NSTextAttachment? {
        guard entries[blockID] == nil else { return nil }
        let attachment = asleep[blockID]?.attachment ?? TranscriptAttachment(blockID: blockID)
        attachment.bounds = CGRect(x: 0, y: 0, width: max(1, columnWidth), height: height)
        asleep[blockID] = (ref, role, attachment)
        return attachment
    }

    open func wake(blockID: String, ref: TranscriptAttachmentRef, role: String) {}

    private func wakeSleepers(among blockIDs: some Sequence<String>) {
        let changed = blockIDs.filter { blockID in
            guard let sleeper = asleep[blockID] else { return false }
            let size = sleeper.attachment.bounds.size
            wake(blockID: blockID, ref: sleeper.ref, role: sleeper.role)
            return sleeper.attachment.bounds.size != size
        }
        guard !changed.isEmpty else { return }
        Task { @MainActor [weak self] in self?.sizesChanged(Set(changed), true) }
    }

    public func refresh(columnWidth: CGFloat, only blocks: Set<String>? = nil, _ refresh: (_ entry: Entry, _ blockID: String) -> Bool) {
        let resized = columnWidth != self.columnWidth
        self.columnWidth = columnWidth
        if let blocks, !resized {
            for block in blocks {
                if let entry = entries[block], refresh(entry, block) { remeasure(block) }
            }
            return
        }
        for (blockID, entry) in entries {
            if refresh(entry, blockID) || resized && visible.contains(blockID) {
                remeasure(blockID)
            }
        }
    }

    public func follow(columnWidth: CGFloat, dragged: Bool) {
        guard columnWidth > 0 else { return }
        self.columnWidth = columnWidth
        isDragged = dragged
        for entry in visibleEntries where entry.measuredWidth != columnWidth {
            if dragged {
                let filled = entry.size.width >= entry.measuredWidth
                entry.attachment.bounds.size.width = filled ? columnWidth : min(entry.size.width, columnWidth)
            } else { measure(entry) }
        }
    }

    public func dragEnded() {
        guard isDragged else { return }
        isDragged = false
        for blockID in visible where entries[blockID].map({ $0.measuredWidth != columnWidth }) == true { pending.insert(blockID) }
        schedulePending()
    }

    public func box(_ blockID: String) -> Box? { entries[blockID]?.box }

    public func ref(_ blockID: String) -> TranscriptAttachmentRef? { entries[blockID]?.ref }

    public func view(_ blockID: String) -> TranscriptPlatformView? { entries[blockID]?.host.view }

    public func turns(_ blockID: String, seeking: Bool = false, then: (() -> Void)? = nil) {
        turning = (blockID, seeking || view(blockID).map { $0.frame.minY >= readingTop() - 1 } ?? true, then)
    }

    private func turned(_ blockID: String) {
        guard let turn = turning, turn.blockID == blockID, growing[blockID] == nil else { return }
        turning = nil
        turn.then?()
    }

    public var visibleEntries: [Entry] { visible.compactMap { entries[$0] } }

    open func bringCurrent(_ box: Box) -> Bool { false }

    public func hosts(_ view: TranscriptPlatformView?) -> Bool {
        var ancestor = view
        while let current = ancestor {
            if mounted.contains(ObjectIdentifier(current)) { return true }
            ancestor = unsafe current.superview
        }
        return false
    }

    public var shownViews: [TranscriptPlatformView] {
        visibleEntries.compactMap { $0.host.view }.sorted { $0.frame.minY < $1.frame.minY }
    }

    public func setAside(_ blockIDs: Set<String>) {
        for blockID in blockIDs {
            guard let entry = entries[blockID] else { continue }
            unmount(blockID, entry)
        }
    }

    private func unmount(_ blockID: String, _ entry: Entry) {
        endGrowth(blockID, entry)
        if visible.remove(blockID) != nil { sighted(entry.box, false) }
#if canImport(AppKit)
        mounted.remove(ObjectIdentifier(entry.host.view))
        entry.host.view.removeFromSuperview()
#else
        entry.host.willMove(toParent: nil)
        if let view = entry.host.view {
            mounted.remove(ObjectIdentifier(view))
            view.removeFromSuperview()
        }
        entry.host.removeFromParent()
#endif
    }

    public func forget(_ blockIDs: Set<String>) {
        for blockID in blockIDs {
            asleep.removeValue(forKey: blockID)
            growing[blockID] = nil
            if turning?.blockID == blockID { turning = nil }
            guard let entry = entries.removeValue(forKey: blockID) else { continue }
            unmount(blockID, entry)
            released(entry.box)
        }
        pending.subtract(blockIDs)
    }

    private func endGrowth(_ blockID: String, _ entry: Entry) {
        guard growing.removeValue(forKey: blockID) != nil, entry.attachment.bounds.height != entry.size.height else { return }
        entry.attachment.bounds.size.height = entry.size.height
        Task { @MainActor [weak self] in
            self?.sizesChanged([blockID], false)
            self?.turned(blockID)
        }
    }

    open func released(_ box: Box) {}

    open func sighted(_ box: Box, _ inSight: Bool) {}

    open func easesGrowth(of box: Box) -> Bool { false }

    public func grow(_ progress: (_ since: CFTimeInterval) -> CGFloat) -> Bool {
        var moved: Set<String> = [], ended: [String] = []
        for (blockID, growth) in growing {
            let reached = progress(growth.since)
            if reached >= 1 {
                growing[blockID] = nil
                ended.append(blockID)
            }
            guard let entry = entries[blockID] else { continue }
            let height = reached >= 1 ? entry.size.height : (growth.from + (entry.size.height - growth.from) * reached).rounded()
            guard height != entry.attachment.bounds.height else { continue }
            entry.attachment.bounds.size.height = height
            moved.insert(blockID)
        }
        if !moved.isEmpty { sizesChanged(moved, false) }
        for blockID in ended { turned(blockID) }
        return !growing.isEmpty
    }

    public func place(_ frames: [String: CGRect], in textView: TranscriptPlatformView, below top: TranscriptPlatformView? = nil) {
        wakeSleepers(among: frames.keys)
        for blockID in visible where frames[blockID] == nil {
            visible.remove(blockID)
            guard let entry = entries[blockID] else { continue }
            endGrowth(blockID, entry)
            entry.host.view.isHidden = true
            sighted(entry.box, false)
        }
        for (blockID, laid) in frames {
            guard let entry = entries[blockID] else { continue }
            var frame = laid
            if growing[blockID] != nil { frame.size.height = min(laid.height, entry.size.height) }
#if canImport(AppKit)
            let view = entry.host.view
#else
            guard let view = entry.host.view else { continue }
#endif
            if visible.insert(blockID).inserted {
                if bringCurrent(entry.box) { remeasure(blockID) }
                sighted(entry.box, true)
            }
            if unsafe view.superview !== textView {
                mounted.insert(ObjectIdentifier(view))
#if canImport(AppKit)
                if let top, unsafe top.superview === textView { textView.addSubview(view, positioned: .below, relativeTo: top) }
                else { textView.addSubview(view) }
#else
                if let parent = Self.viewController(of: textView), entry.host.parent !== parent {
                    entry.host.willMove(toParent: nil)
                    entry.host.removeFromParent()
                    parent.addChild(entry.host)
                    textView.addSubview(view)
                    entry.host.didMove(toParent: parent)
                } else {
                    textView.addSubview(view)
                }
#endif
            }
            if view.frame != frame { view.frame = frame }
            if view.isHidden { view.isHidden = false }
            if entry.measuredWidth != columnWidth { remeasure(blockID) }
        }
    }

#if !canImport(AppKit)
    private static func viewController(of view: UIView) -> UIViewController? {
        var responder: UIResponder? = view.next
        while let current = responder {
            if let controller = current as? UIViewController { return controller }
            responder = current.next
        }
        return nil
    }
#endif

    private func remeasure(_ blockID: String) {
        pending.insert(blockID)
        schedulePending()
    }

    private func schedulePending() {
        guard !isDragged, !pending.isEmpty, !measureScheduled else { return }
        measureScheduled = true
        Task { @MainActor [weak self] in self?.measurePending() }
    }

    private func measurePending() {
        measureScheduled = false
        guard !isDragged else { return }
        let blockIDs = pending
        pending = []
        let relaid = blockIDs.contains { entries[$0].map { $0.measuredWidth != columnWidth } == true }
        let changed = blockIDs.filter { blockID in
            guard let entry = entries[blockID] else { return false }
            return measure(entry)
        }
        if !changed.isEmpty { sizesChanged(changed, relaid) }
        for blockID in blockIDs { turned(blockID) }
    }

    @discardableResult
    private func measure(_ entry: Entry) -> Bool {
        guard columnWidth > 0 else { return false }
        let settled = entry.measuredWidth == columnWidth, blockID = entry.attachment.blockID
        entry.measuredWidth = columnWidth
        let fit = entry.host.sizeThatFits(in: CGSize(width: columnWidth, height: .greatestFiniteMagnitude))
        let size = CGSize(width: min(fit.width.rounded(.up), columnWidth), height: fit.height.rounded(.up))
        guard size != entry.size || growing[blockID] == nil && entry.attachment.bounds.size != size else { return false }
        entry.size = size
        let turns = turning?.blockID == blockID && turning?.then == nil
        if settled, visible.contains(blockID), turns || easesGrowth(of: entry.box), growthBegins() {
            growing[blockID] = (entry.attachment.bounds.height, CACurrentMediaTime())
            entry.attachment.bounds.size.width = size.width
            return false
        }
        growing[blockID] = nil
        entry.attachment.bounds = CGRect(origin: .zero, size: size)
        return true
    }
}

public struct TranscriptAttachmentFrame<Content: View>: View {
    private let resized: () -> Void
    private let content: Content

    public init(resized: @escaping () -> Void, @ViewBuilder content: () -> Content) {
        self.resized = resized
        self.content = content()
    }

    public var body: some View {
        content
            .fixedSize(horizontal: false, vertical: true)
            .onGeometryChange(for: CGSize.self) { $0.size } action: { _ in resized() }
            .frame(minHeight: 0, alignment: .top)
    }
}
