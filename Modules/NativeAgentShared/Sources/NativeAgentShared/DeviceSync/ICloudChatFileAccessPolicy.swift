import Foundation

// Blueprint: | `ICloudChatFileAccessPolicy.swift` | `ICloudChatFileAccessPolicy.Mode`, `normalized`: invalid modes stay refused; a saved ceiling is read in one place (`Ceiling(saved:)`), and written back as it was read; the `asked` mark older records carry holds nothing |

public enum ICloudChatFileAccessPolicy {
    public enum Mode: String, CaseIterable, Sendable {
        case auto, readOnly = "read_only", workspace, full, none

        public init?(_ rawValue: String) {
            self.init(rawValue: rawValue.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
        }
    }

    public static let acceptedIDs = Set(Mode.allCases.map(\.rawValue))

    public struct Ceiling: Codable, Sendable, Equatable {
        public private(set) var saved: [String]
        public var modes: [String] { saved.filter { $0 != Self.noLongerAsked } }

        public init(_ mode: String? = nil) {
            saved = mode.flatMap { $0 == Self.noLongerAsked ? nil : [Mode($0)?.rawValue ?? $0] } ?? []
        }

        public init?(saved: [String]) {
            let known = saved.map { $0 == Self.noLongerAsked ? $0 : Mode($0)?.rawValue }
            guard !known.contains(nil) else { return nil }
            self.saved = Array(Set(known.compactMap(\.self))).sorted()
        }

        private static let noLongerAsked = "asked"

        private enum CodingKeys: String, CodingKey { case saved = "modes" }
        public init(from decoder: any Decoder) throws {
            do {
                let value = try decoder.singleValueContainer()
                saved = Ceiling(try value.decode(String.self)).saved
                return
            } catch DecodingError.typeMismatch(_, _) {}
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            guard let read = Ceiling(saved: try fields.decode([String].self, forKey: .saved)) else {
                throw DecodingError.dataCorruptedError(forKey: .saved, in: fields,
                    debugDescription: "The file-access ceiling contains an unrecognized mode.")
            }
            self = read
        }

        public var invalidMode: String? { modes.first { Mode($0) == nil } }
        public var readOnly: Bool { modes.contains(Mode.readOnly.rawValue) }
        public var noPathfulReads: Bool { modes.contains(Mode.none.rawValue) }
        public var workspace: Bool { modes.contains(Mode.workspace.rawValue) }
        public var signatureMaterial: String { saved.map { "\($0.utf8.count):\($0)" }.joined() }
        public var mode: String? {
            if let invalidMode { return invalidMode }
            if noPathfulReads { return Mode.none.rawValue }
            if readOnly { return Mode.readOnly.rawValue }
            return modes.first
        }

        public func intersecting(_ other: Self) -> Self {
            var ceiling = self
            ceiling.saved = Array(Set(modes + other.modes)).sorted()
            return ceiling
        }

        public func holds(_ other: Self) -> Bool {
            !modes.isEmpty && !other.modes.isEmpty && invalidMode == nil && other.invalidMode == nil
                && (!other.readOnly || readOnly) && (!other.workspace || workspace || readOnly) && (!other.noPathfulReads || noPathfulReads)
        }
    }

    public static func normalized(_ rawValue: String) -> String {
        Mode(rawValue)?.rawValue ?? rawValue
    }
}
