import Foundation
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

// Blueprint: | `TranscriptAttachmentHosts.swift` | `TranscriptAttachmentHosts`, `TranscriptAttachmentFrame`: one retained hosted view per attachment block, measured at the column width and placed over its paragraph, and the self-measuring root it draws in |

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

        init(ref: TranscriptAttachmentRef, role: String, box: Box, host: Host, attachment: TranscriptAttachment) {
            self.ref = ref
            self.role = role
            self.box = box
            self.host = host
            self.attachment = attachment
        }
    }

    public var sizesChanged: (_ blockIDs: Set<String>) -> Void = { _ in }
    public private(set) var columnWidth: CGFloat = 0
    private var entries: [String: Entry] = [:]
    private var pending: Set<String> = []
    private var measureScheduled = false

    public init() {}

    public func retained(blockID: String, ref: TranscriptAttachmentRef, role: String, rebind: (Box) -> Void,
                         make: (_ resized: @escaping () -> Void) -> (box: Box, host: Host)) -> NSTextAttachment {
        if let entry = entries[blockID] {
            if entry.ref != ref {
                entry.ref = ref
                rebind(entry.box)
                remeasure(blockID)
            }
            return entry.attachment
        }
        let made = make { [weak self] in self?.remeasure(blockID) }
        let entry = Entry(ref: ref, role: role, box: made.box, host: made.host, attachment: TranscriptAttachment(blockID: blockID))
        entries[blockID] = entry
        measure(entry)
        return entry.attachment
    }

    public func refresh(columnWidth: CGFloat, _ refresh: (_ entry: Entry, _ blockID: String) -> Bool) {
        let resized = columnWidth != self.columnWidth
        self.columnWidth = columnWidth
        for (blockID, entry) in entries {
            if refresh(entry, blockID) || resized && shown(entry) {
                remeasure(blockID)
            }
        }
    }

    public func follow(columnWidth: CGFloat) {
        guard columnWidth > 0 else { return }
        self.columnWidth = columnWidth
        for entry in entries.values where shown(entry) { measure(entry) }
    }

    private func shown(_ entry: Entry) -> Bool {
#if canImport(AppKit)
        let view: TranscriptPlatformView? = entry.host.view
#else
        let view = entry.host.viewIfLoaded
#endif
        guard let view else { return false }
        return view.superview != nil && !view.isHidden
    }

    public func hosts(_ view: TranscriptPlatformView?) -> Bool {
        guard let view else { return false }
        return entries.values.contains { view.isDescendant(of: $0.host.view) }
    }

    public func forget(_ blockIDs: Set<String>) {
        for blockID in blockIDs {
#if canImport(AppKit)
            entries[blockID]?.host.view.removeFromSuperview()
            entries[blockID] = nil
#else
            guard let entry = entries.removeValue(forKey: blockID) else { continue }
            entry.host.willMove(toParent: nil)
            entry.host.view.removeFromSuperview()
            entry.host.removeFromParent()
#endif
        }
        pending.subtract(blockIDs)
    }

    public func place(_ frames: [String: CGRect], in textView: TranscriptPlatformView, below top: TranscriptPlatformView? = nil) {
        for (blockID, entry) in entries {
#if canImport(AppKit)
            let view = entry.host.view
#else
            guard let view = entry.host.view else { continue }
#endif
            guard let frame = frames[blockID] else {
                if view.superview != nil, !view.isHidden { view.isHidden = true }
                continue
            }
            if view.superview !== textView {
#if canImport(AppKit)
                if let top, top.superview === textView { textView.addSubview(view, positioned: .below, relativeTo: top) }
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
        guard !measureScheduled else { return }
        measureScheduled = true
        Task { @MainActor [weak self] in self?.measurePending() }
    }

    private func measurePending() {
        measureScheduled = false
        let blockIDs = pending
        pending = []
        let changed = blockIDs.filter { blockID in
            guard let entry = entries[blockID] else { return false }
            return measure(entry)
        }
        if !changed.isEmpty { sizesChanged(changed) }
    }

    @discardableResult
    private func measure(_ entry: Entry) -> Bool {
        guard columnWidth > 0 else { return false }
        entry.measuredWidth = columnWidth
        let fit = entry.host.sizeThatFits(in: CGSize(width: columnWidth, height: .greatestFiniteMagnitude))
        let size = CGSize(width: min(fit.width.rounded(.up), columnWidth), height: fit.height.rounded(.up))
        guard size != entry.attachment.bounds.size else { return false }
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
    }
}
