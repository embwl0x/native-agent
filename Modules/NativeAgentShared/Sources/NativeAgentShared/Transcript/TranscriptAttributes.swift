import Foundation
#if os(macOS)
import AppKit
#elseif os(iOS)
import UIKit
#endif

// Blueprint: | `TranscriptAttributes.swift` | Transcript attributes preserved by the press and TextKit's native bridge |

public enum TranscriptKey {
    public static let bubbleEdges = NSAttributedString.Key("transcript.bubbleEdges")
    public static let blockID = NSAttributedString.Key("transcript.blockID")
    public static let kind = NSAttributedString.Key("transcript.kind")
    public static let topGap = NSAttributedString.Key("transcript.topGap")
    public static let foldOpens = NSAttributedString.Key("transcript.foldOpens")
    public static let foldGroup = NSAttributedString.Key("transcript.foldGroup")
    public static let tagSymbol = NSAttributedString.Key("transcript.tagSymbol")
    public static let tagLabel = NSAttributedString.Key("transcript.tagLabel")
    public static let tagAutomated = NSAttributedString.Key("transcript.tagAutomated")
    public static let note = NSAttributedString.Key("transcript.note")
    public static let language = NSAttributedString.Key("transcript.language")
    public static let languageFontSize = NSAttributedString.Key("transcript.languageFontSize")
    public static let liveHidden = NSAttributedString.Key("transcript.liveHidden")
    public static let ink = NSAttributedString.Key("transcript.ink")
    public static let underlineInk = NSAttributedString.Key("transcript.underlineInk")
}

public struct TranscriptAttributes: AttributeScope {
#if os(macOS)
    public let appKit: AttributeScopes.AppKitAttributes
#elseif os(iOS)
    public let uiKit: AttributeScopes.UIKitAttributes
#endif
    public let bubbleEdges: BubbleEdges
    public let direction: Direction
    public let blockID: BlockID
    public let kind: Kind
    public let topGap: TopGap
    public let foldOpens: FoldOpens
    public let foldGroup: FoldGroup
    public let tagSymbol: TagSymbol
    public let tagLabel: TagLabel
    public let tagAutomated: TagAutomated
    public let note: Note
    public let language: Language
    public let languageFontSize: LanguageFontSize
    public let ink: Ink
    public let underlineInk: UnderlineInk

    public enum BubbleEdges: AttributedStringKey, ObjectiveCConvertibleAttributedStringKey {
        public typealias Value = Int
        public typealias ObjectiveCValue = NSNumber
        public static let name = "transcript.bubbleEdges"
        public static func objectiveCValue(for value: Int) -> NSNumber { NSNumber(value: value) }
        public static func value(for object: NSNumber) -> Int { object.intValue }
    }

    public enum Direction: AttributedStringKey, ObjectiveCConvertibleAttributedStringKey {
        public typealias Value = [Int]
        public typealias ObjectiveCValue = NSArray
        public static let name = NSAttributedString.Key.writingDirection.rawValue
        public static func objectiveCValue(for value: [Int]) -> NSArray { value as NSArray }
        public static func value(for object: NSArray) throws -> [Int] {
            guard let levels = object as? [Int] else { throw CocoaError(.formatting) }
            return levels
        }
    }

    public enum Ink: AttributedStringKey, ObjectiveCConvertibleAttributedStringKey {
        public typealias Value = String
        public typealias ObjectiveCValue = NSString
        public static let name = "transcript.ink"
        public static func objectiveCValue(for value: String) -> ObjectiveCValue { value as NSString }
        public static func value(for object: ObjectiveCValue) -> String { object as String }
    }

    public enum UnderlineInk: AttributedStringKey, ObjectiveCConvertibleAttributedStringKey {
        public typealias Value = String
        public typealias ObjectiveCValue = NSString
        public static let name = "transcript.underlineInk"
        public static func objectiveCValue(for value: String) -> ObjectiveCValue { value as NSString }
        public static func value(for object: ObjectiveCValue) -> String { object as String }
    }

    public enum LanguageFontSize: AttributedStringKey, ObjectiveCConvertibleAttributedStringKey {
        public typealias Value = Double
        public typealias ObjectiveCValue = NSNumber
        public static let name = "transcript.languageFontSize"
        public static func objectiveCValue(for value: Double) -> NSNumber { NSNumber(value: value) }
        public static func value(for object: NSNumber) -> Double { object.doubleValue }
    }

    public enum BlockID: AttributedStringKey, ObjectiveCConvertibleAttributedStringKey {
        public typealias Value = String
        public typealias ObjectiveCValue = NSString
        public static let name = "transcript.blockID"
        public static func objectiveCValue(for value: String) -> ObjectiveCValue { value as NSString }
        public static func value(for object: ObjectiveCValue) -> String { object as String }
    }

    public enum Kind: AttributedStringKey, ObjectiveCConvertibleAttributedStringKey {
        public typealias Value = String
        public typealias ObjectiveCValue = NSString
        public static let name = "transcript.kind"
        public static func objectiveCValue(for value: String) -> ObjectiveCValue { value as NSString }
        public static func value(for object: ObjectiveCValue) -> String { object as String }
    }

    public enum TopGap: AttributedStringKey, ObjectiveCConvertibleAttributedStringKey {
        public typealias Value = Double
        public typealias ObjectiveCValue = NSNumber
        public static let name = "transcript.topGap"
        public static func objectiveCValue(for value: Double) -> ObjectiveCValue { NSNumber(value: value) }
        public static func value(for object: ObjectiveCValue) -> Double { object.doubleValue }
    }

    public enum FoldOpens: AttributedStringKey, ObjectiveCConvertibleAttributedStringKey {
        public typealias Value = String
        public typealias ObjectiveCValue = NSString
        public static let name = "transcript.foldOpens"
        public static func objectiveCValue(for value: String) -> ObjectiveCValue { value as NSString }
        public static func value(for object: ObjectiveCValue) -> String { object as String }
    }

    public enum FoldGroup: AttributedStringKey, ObjectiveCConvertibleAttributedStringKey {
        public typealias Value = String
        public typealias ObjectiveCValue = NSString
        public static let name = "transcript.foldGroup"
        public static func objectiveCValue(for value: String) -> ObjectiveCValue { value as NSString }
        public static func value(for object: ObjectiveCValue) -> String { object as String }
    }

    public enum TagSymbol: AttributedStringKey, ObjectiveCConvertibleAttributedStringKey {
        public typealias Value = String
        public typealias ObjectiveCValue = NSString
        public static let name = "transcript.tagSymbol"
        public static func objectiveCValue(for value: String) -> ObjectiveCValue { value as NSString }
        public static func value(for object: ObjectiveCValue) -> String { object as String }
    }

    public enum TagLabel: AttributedStringKey, ObjectiveCConvertibleAttributedStringKey {
        public typealias Value = String
        public typealias ObjectiveCValue = NSString
        public static let name = "transcript.tagLabel"
        public static func objectiveCValue(for value: String) -> ObjectiveCValue { value as NSString }
        public static func value(for object: ObjectiveCValue) -> String { object as String }
    }

    public enum TagAutomated: AttributedStringKey, ObjectiveCConvertibleAttributedStringKey {
        public typealias Value = Bool
        public typealias ObjectiveCValue = NSNumber
        public static let name = "transcript.tagAutomated"
        public static func objectiveCValue(for value: Bool) -> ObjectiveCValue { NSNumber(value: value) }
        public static func value(for object: ObjectiveCValue) -> Bool { object.boolValue }
    }

    public enum Note: AttributedStringKey, ObjectiveCConvertibleAttributedStringKey {
        public typealias Value = String
        public typealias ObjectiveCValue = NSString
        public static let name = "transcript.note"
        public static func objectiveCValue(for value: String) -> ObjectiveCValue { value as NSString }
        public static func value(for object: ObjectiveCValue) -> String { object as String }
    }

    public enum Language: AttributedStringKey, ObjectiveCConvertibleAttributedStringKey {
        public typealias Value = String
        public typealias ObjectiveCValue = NSString
        public static let name = "transcript.language"
        public static func objectiveCValue(for value: String) -> ObjectiveCValue { value as NSString }
        public static func value(for object: ObjectiveCValue) -> String { object as String }
    }
}
