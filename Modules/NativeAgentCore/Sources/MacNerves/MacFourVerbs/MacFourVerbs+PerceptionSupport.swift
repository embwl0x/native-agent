import Foundation
import NativeAgentCore
import PersistenceCore
// Blueprint: | `MacFourVerbs+PerceptionSupport.swift` | `MacFourVerbs`: shared rendering/targeting `partition` and `supplementalDuplicateIndex` |

extension MacFourVerbs {
    static func partition(
        _ percept: MacLookPercept
    ) -> (rows: [MacLookAffordance], controls: [MacLookAffordance]) {
        let containers = percept.landmarks
            .filter { MacScreenRender.controlContainerKinds.contains($0.kind) }
            .map(\.path)
        func insideContainer(_ path: [Int]) -> Bool {
            containers.contains { container in
                container.count < path.count && path.starts(with: container)
            }
        }
        var rows: [MacLookAffordance] = []
        var controls: [MacLookAffordance] = []
        for affordance in percept.affordances {
            let isControl = !MacScreenRender.contentRowRoles.contains(affordance.role)
                && (MacPerceptionCompiler.controlRoles.contains(affordance.role)
                    || insideContainer(affordance.path))
            if isControl { controls.append(affordance) } else { rows.append(affordance) }
        }
        return (rows, controls)
    }

    static func supplementalDuplicateIndex(
        _ candidate: MacFourVerbsSupplementalTarget, among targets: [ActTarget]
    ) -> Int? {
        let display = candidate.label?.display.map(normalize)
        func matches(_ existing: ActTarget) -> Bool {
            func sameLabel() -> Bool { display != nil && display == existing.label.map(normalize) }
            if let path = candidate.sourceAXPath, let other = existing.sourceAXPath, path != other {
                let shorter = path.count < other.count ? path : other
                let longer = path.count < other.count ? other : path
                return display?.isEmpty == false && candidate.enabled == existing.enabled
                    && !candidate.physicalOnly && !existing.physicalOnly
                    && !shorter.isEmpty && longer.count - shorter.count <= 2 && longer.starts(with: shorter)
                    && displayKinds.contains(candidate.kind) && displayKinds.contains(existing.kind)
                    && (itemKinds.contains(candidate.kind) || itemKinds.contains(existing.kind))
                    && framesOverlap(candidate.frame, existing.frame) && sameLabel()
            }
            guard candidate.kind == existing.kind else { return false }
            if candidate.sourceAXPath == nil || existing.sourceAXPath == nil,
               candidate.physicalOnly || existing.physicalOnly { return sameLabel() }
            guard let frame = existing.frame else { return sameLabel() }
            return framesOverlap(candidate.frame, frame) && (display == nil || existing.label == nil || sameLabel())
        }
        var match: Int?
        for index in targets.indices where matches(targets[index]) {
            guard match == nil else { return nil }
            match = index
        }
        return match
    }

    private static let itemKinds: Set<String> = ["row", "cell", "item"]
    private static let displayKinds = itemKinds.union(["text"])

    static func framesOverlap(_ lhs: MacAXFrame, _ rhs: MacAXFrame?) -> Bool {
        guard let rhs, lhs.w > 0, lhs.h > 0, rhs.w > 0, rhs.h > 0 else { return false }
        let left = max(lhs.x, rhs.x)
        let top = max(lhs.y, rhs.y)
        let right = min(lhs.x + lhs.w, rhs.x + rhs.w)
        let bottom = min(lhs.y + lhs.h, rhs.y + rhs.h)
        guard right > left, bottom > top else { return false }
        let intersection = (right - left) * (bottom - top)
        let smaller = min(lhs.w * lhs.h, rhs.w * rhs.h)
        return smaller > 0 && intersection / smaller >= 0.65
    }


    static func object(_ value: JSONValue?) -> [String: JSONValue] { value?.objectValue ?? [:] }

    static func array(_ value: JSONValue?) -> [JSONValue] { value?.arrayValue ?? [] }
    static func string(_ value: JSONValue?) -> String? { value?.stringValue }
    static func int(_ value: JSONValue?) -> Int64? { value?.integerValue }
    static func number(_ value: JSONValue?) -> Double? { value?.numberValue(coercingStrings: false, finiteOnly: true) }
    static func bool(_ value: JSONValue?) -> Bool? { value?.boolValue }

    static func frame(_ value: JSONValue?) -> MacAXFrame? {
        let value = object(value)
        guard let x = number(value["x"]), let y = number(value["y"]),
              let w = number(value["w"]), let h = number(value["h"]),
              w > 0, h > 0 else { return nil }
        return MacAXFrame(x: x, y: y, w: w, h: h)
    }

    static func path(_ value: JSONValue?) -> [Int] {
        array(value).compactMap { int($0).map(Int.init) }
    }

}
