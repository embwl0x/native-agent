import Foundation
import UniformTypeIdentifiers
import NativeAgentShared
import PersistenceCore
// Blueprint: | `MacScreenViewTextRedaction+Captions.swift` | What can be a caption in the accessibility tree, readable text, a field's own label or a group's title and never a file's name, and which nodes stand before it as values |

extension MacScreenViewTextRedaction {
    public struct CaptionKinds: Sendable, Equatable {
        public let secret: Bool
        public let cvv: Bool
        public let seed: Bool
        let piece: Bool
        public static let none = CaptionKinds()
        public var any: Bool { secret || cvv || seed }

        init(secret: Bool = false, cvv: Bool = false, seed: Bool = false, piece: Bool = false) {
            self.secret = secret
            self.cvv = cvv
            self.seed = seed
            self.piece = piece
        }

        init(caption: String?) {
            guard let caption else { self = .none; return }
            self.init(secret: looksLikeSecretLabel(caption), cvv: isCardVerificationLabel(caption), seed: isSeedPhraseLabel(caption))
            if any, Self.isFileName(caption) { self = .none }
        }

        private static func isFileName(_ text: String) -> Bool {
            let ending = (text.trimmingCharacters(in: .whitespacesAndNewlines) as NSString).pathExtension
            return !ending.isEmpty && UTType(filenameExtension: ending)?.isDeclared == true
        }

        func merged(with other: CaptionKinds) -> CaptionKinds {
            CaptionKinds(secret: secret || other.secret, cvv: cvv || other.cvv, seed: seed || other.seed, piece: piece || other.piece)
        }

        func asPiece() -> CaptionKinds { CaptionKinds(secret: secret, cvv: cvv, seed: seed, piece: true) }

        func reason(for text: String) -> String? {
            guard any, text.trimmedNonEmpty != nil else { return nil }
            if cvv, piece || isShortCodeValue(text) { return "labeled_cvv" }
            if seed, piece || isRecoveryPhrase(text, labeled: true) { return "labeled_recovery_phrase" }
            if secret, piece || isLabeledSecretValue(text) { return "labeled_secret_nearby" }
            return nil
        }
    }

    public struct NodeSecretContext: Sendable {
        let named: [[Int]: CaptionKinds]
        public static let empty = NodeSecretContext(named: [:])

        func caption(at path: [Int]) -> CaptionKinds { named[path] ?? .none }

        func caption(for text: String, of node: MacAXNode) -> CaptionKinds {
            let words = text.trimmedNonEmpty, value = node.attributes.value.trimmedNonEmpty
            let isOwnLabel = words == node.attributes.title.trimmedNonEmpty && words != value
                && (value != nil || CaptionReach.fieldRoles.contains(node.attributes.role))
            return isOwnLabel ? .none : caption(at: node.path)
        }
    }

    public static func nodeSecretContext(_ nodes: [MacAXNode]) -> NodeSecretContext {
        let captions = nodes.compactMap { node -> CaptionReach.Caption? in
            let attributes = node.attributes
            let group = attributes.role == "AXGroup"
            guard group || CaptionReach.readableRoles.contains(attributes.role), !node.path.isEmpty,
                  let frame = attributes.frame, frame.w > 0, frame.h > 0 else { return nil }
            let kinds = CaptionKinds(caption: attributes.title).merged(with: group ? .none : CaptionKinds(caption: attributes.value))
            guard kinds.any else { return nil }
            return CaptionReach.Caption(path: node.path, frame: frame, title: group ? attributes.title.trimmedNonEmpty : nil, group: group, kinds: kinds)
        }
        guard !captions.isEmpty else { return .empty }
        return NodeSecretContext(named: CaptionReach(nodes).named(by: captions))
    }

    struct CaptionReach {
        struct Caption {
            let path: [Int], frame: MacAXFrame, title: String?, group: Bool, kinds: CaptionKinds
        }
        struct Value {
            let path: [Int], box: CaptionBox, item: [Int]?, said: Bool
        }
        static let readableRoles = MacScreenViewBuilder.textRoles.subtracting(["AXValueIndicator"])
        static let fieldRoles = MacAXAttributeRead.placeholderRoles.union(["AXSecureTextField"])
        private static let controlRoles = MacPerceptionCompiler.controlRoles
        private static let listRoles: Set<String> = ["AXOutline", "AXTable", "AXList", "AXCollection", "AXGrid", "AXBrowser"]
        private static let termListSubroles: Set<String> = ["AXDescriptionList", "AXDefinitionList"]

        private struct Place {
            var inControl = false, inField = false, item: [Int]?
        }

        private let nodes: [MacAXNode]
        private let indexByPath: [[Int]: Int]
        private var places: [[Int]: Place] = [:]
        private var values: [Value] = []
        private var textsByItem: [[Int]: Set<String>] = [:]

        init(_ nodes: [MacAXNode]) {
            self.nodes = nodes
            indexByPath = Dictionary(nodes.indices.map { (nodes[$0].path, $0) }, uniquingKeysWith: { first, _ in first })
            for node in nodes { places[node.path] = place(of: node.path) }
            values = nodes.compactMap(value)
            for value in values {
                if value.said, let item = value.item { textsByItem[item, default: []].insert(value.box.text) }
            }
        }

        func named(by captions: [Caption]) -> [[Int]: CaptionKinds] {
            var named: [[Int]: CaptionKinds] = [:]
            for caption in captions {
                guard let place = places[caption.path], !place.inControl, !place.inField, !caption.group || place.item != caption.path else { continue }
                let reached = values.filter { reaches($0, from: caption, in: place.item) }
                let names = captionNames(caption.kinds, at: caption.group ? nil : caption.frame, among: reached.map(\.box))
                for (index, kinds) in names { named[reached[index].path] = kinds.merged(with: named[reached[index].path] ?? .none) }
                let hidden = names.filter { $0.value.reason(for: reached[$0.key].box.text) != nil }.map { reached[$0.key] }
                    .sorted { MacPerceptionCompiler.pathIsBefore($0.path, $1.path) }
                let whole = hidden.map(\.box.text).joined().filter { !$0.isWhitespace }
                for value in hidden {
                    for (path, text) in repeating(value, whole: whole) {
                        let kinds = caption.kinds.reason(for: text) == nil ? caption.kinds.asPiece() : caption.kinds
                        named[path] = kinds.merged(with: named[path] ?? .none)
                    }
                }
            }
            return named
        }

        private func value(_ node: MacAXNode) -> Value? {
            let attributes = node.attributes
            guard let place = places[node.path], !place.inField, let frame = attributes.frame, frame.w > 0, frame.h > 0 else { return nil }
            let field = Self.fieldRoles.contains(attributes.role)
            let published = attributes.value.trimmedNonEmpty
            let text = published ?? (field ? nil : attributes.title.trimmedNonEmpty) ?? ""
            guard field || !text.isEmpty && !Self.isProse(text) else { return nil }
            let readable = Self.readableRoles.contains(attributes.role)
            let worded = readable || published != nil || Self.controlRoles.contains(attributes.role)
                || MacLookHandle.contentIdentityRoles.contains(attributes.role)
            let said = field || readable && !place.inControl || worded && isLabeledSecretValue(text) && text.contains(where: \.isNumber)
            guard said || published != nil && !place.inControl else { return nil }
            return Value(path: node.path, box: CaptionBox(frame: frame, text: text, field: field), item: place.item, said: said)
        }

        private func place(of path: [Int]) -> Place {
            for depth in path.indices.reversed() {
                let above = Array(path.prefix(depth))
                guard let index = indexByPath[above] else { continue }
                let attributes = nodes[index].attributes
                var place = places[above] ?? Place()
                if Self.controlRoles.contains(attributes.role) { place.inControl = true }
                if Self.fieldRoles.contains(attributes.role) { place.inField = true }
                if Self.listRoles.contains(attributes.role), !Self.termListSubroles.contains(attributes.subrole ?? "") {
                    place.item = Array(path.prefix(depth + 1))
                }
                return place
            }
            return Place()
        }

        private func reaches(_ value: Value, from caption: Caption, in item: [Int]?) -> Bool {
            guard value.path != caption.path, !value.path.starts(with: caption.path) || caption.group,
                  !caption.path.starts(with: value.path) else { return false }
            if caption.group, !value.path.starts(with: caption.path) || value.box.text == caption.title { return false }
            if value.item == item { return true }
            guard let own = value.item, own.starts(with: item ?? []) else { return false }
            return !value.box.field && textsByItem[own]?.count == 1
        }

        private func repeating(_ value: Value, whole: String) -> [([Int], String)] {
            nodes.compactMap { node in
                guard node.path != value.path, let text = node.attributes.value.trimmedNonEmpty ?? node.attributes.title.trimmedNonEmpty else { return nil }
                let repeats = node.path.starts(with: value.path) && value.box.text.contains(text)
                    || value.path.starts(with: node.path) && text.filter { !$0.isWhitespace }.contains(whole)
                return repeats ? (node.path, text) : nil
            }
        }

        private static func isProse(_ text: String) -> Bool {
            text.count > maxLabelChars && text.contains(where: \.isWhitespace) && !isRecoveryPhrase(text, labeled: true)
        }
    }
}
