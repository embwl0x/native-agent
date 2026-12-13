import ApplicationServices
import Foundation
import PersistenceCore
import SenseCore
// Blueprint: | `MacScreenViewTextRedaction+Masks.swift` | Inspect native AX fields and establish checked secret-mask coverage |

extension MacScreenViewTextRedaction {
    public static func inspectSecretFields(source: any MacAXElementSource, root: MacAXElementRef,
        deadline: Date, context: MacOperationContext) throws -> [MacAXNode] {
        try context.holding(\.readDeadline, deadline) { context in
            let bounds = source.attributes(of: root, context: context)?.frame
            let snapshot = MacAccessibilityReader.walk(source: source, root: root, limits: .whole,
                read: { ref, context in try source.checkedMaskingAttributes(of: ref, context: context) }, deadline: deadline, stopAtCut: true,
                skipping: { ref, context in bounds.map { source.liesWhollyOutside(ref, bounds: $0, context: context) } ?? false }, context: context)
            guard !snapshot.truncated || context.seesAsPerson else {
                throw SenseFailure(code: "redaction_coverage_unavailable",
                    message: "AX inspection was cut: \(snapshot.truncationReasons.joined(separator: ", ")). "
                    + snapshot.readFailures.joined(separator: "; "))
            }
            guard !snapshot.nodes.isEmpty else { throw SenseFailure(code: "redaction_coverage_unavailable", message: "AX inspection returned no nodes.") }
            for node in snapshot.nodes where !context.seesAsPerson {
                let attributes = node.attributes
                guard MacScreenViewBuilder.isMarkable(attributes)
                    || MacScreenViewBuilder.textRoles.contains(attributes.role)
                    || attributes.title != nil || attributes.value != nil || !attributes.attributeGaps.isEmpty else { continue }
                guard let frame = attributes.frame,
                      frame.w >= 0 && frame.h >= 0,
                      [frame.x, frame.y, frame.w, frame.h].allSatisfy(\.isFinite) else {
                    throw SenseFailure(code: "redaction_coverage_unavailable",
                        message: "Secret masking element at path \(node.path) (\(attributes.role)) has unreadable AXPosition/AXSize: no finite frame.")
                }
            }
            return snapshot.nodes
        }
    }
    public static func secretFrames(
        nodes: [MacAXNode],
        geometry: MacScreenViewGeometry,
        deadline: Date,
        strict: Bool = false,
        context: MacOperationContext
    ) -> [MacAXFrame]? {
        if context.seesAsPerson { return [] }
        let context = nodeSecretContext(nodes)
        let names = MacScreenViewBuilder.LabelIndex(nodes)
        guard Date() < deadline else { return nil }
        let unread = nodes.filter { node in
            let gaps = node.attributes.attributeGaps.filter { gap in
                !(gap.hasPrefix(kAXDescriptionAttribute + ":") && node.attributes.value.map { !couldBeCaptionedSecret($0) } == true)
            }
            return !gaps.isEmpty && (MacAXAttributeRead.textValueRoles.contains(node.attributes.role)
                || gaps.contains { $0.hasPrefix("AXTitle:") })
        }
        var frames: [MacAXFrame] = []
        for node in nodes {
            guard Date() < deadline else { return nil }
            let attributes = node.attributes
            guard let frame = attributes.frame, frame.w > 0, frame.h > 0,
                  !strict || [frame.x, frame.y, frame.w, frame.h].allSatisfy(\.isFinite) else {
                if strict, attributes.title != nil || attributes.value != nil
                    || attributes.queryFields?.values.contains(where: { $0.stringValue != nil }) == true { return nil }
                continue
            }
            guard strict || geometry.intersects(frame) else { continue }
            if strict, attributes.queryFields?["redacted"] == .bool(true) {
                frames.append(frame)
                continue
            }
            let enclosing = enclosingKinds(forNodeAt: frame, path: node.path, among: context.enclosingCaptions)
            func withheld(_ text: String?, under label: String?) -> Bool {
                guard let text else { return false }
                if case .object = redactedNodeString(text, valueChars: MacAXLimits.hardValueChars, frame: frame,
                    under: label, enclosing: enclosing, context: context) { return true }
                return false
            }
            let control = MacScreenViewBuilder.isMarkable(attributes)
            let name = control ? MacScreenViewBuilder.inferLabel(for: node, in: names).label : attributes.title
            let underUnread = unread.contains { other in
                guard other.path != node.path else { return true }
                guard let caption = other.attributes.frame else { return true }
                return isStrictAncestor(other.path, of: node.path)
                    || (MacLookHandle.contentIdentityRoles.contains(attributes.role) && isStrictAncestor(node.path, of: other.path))
                    || labelDistance(caption, forValueAt: frame, proximity: proximityPoints) != nil
            }
            if underUnread || withheld(name, under: nil) || withheld(attributes.value, under: name)
                || (control && MacScreenViewBuilder.isSecretField(role: attributes.role, subrole: attributes.subrole,
                        label: name, value: attributes.value)) {
                frames.append(frame)
            }
        }
        return frames
    }
    static func labelDistance(_ label: MacAXFrame, forValueAt value: MacAXFrame, proximity: Double) -> Double? {
        guard label.w > 0, label.h > 0, value.w > 0, value.h > 0 else { return nil }
        let sameRow = label.y < value.y + value.h && label.y + label.h > value.y
        let toTheLeft = label.x + label.w <= value.x + 1
        if sameRow, toTheLeft {
            let distance = value.x - (label.x + label.w)
            return distance >= 0 && distance <= proximity ? distance : nil
        }
        let above = label.y + label.h <= value.y + 1
        let horizontallyOverlapping = label.x < value.x + value.w && label.x + label.w > value.x
        if above, horizontallyOverlapping {
            let distance = value.y - (label.y + label.h)
            return distance >= 0 && distance <= proximity ? distance : nil
        }
        return nil
    }
}
