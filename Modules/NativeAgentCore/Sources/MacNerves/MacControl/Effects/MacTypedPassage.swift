import ApplicationServices
import Foundation
import NativeAgentCore
// Blueprint: | `MacTypedPassage.swift` | Where a run of typed keys belongs: after the words before the insertion and before the words after it, however far the app has caught up; the caret is read again before each further key, and leaving the passage stops the typing |

struct MacTypedPassage: Sendable {
    private let start: Int
    private let after: Int

    init(_ input: MacAXTextInput, at selection: NSRange? = nil) {
        let selection = selection ?? input.selection
        let rest = (input.value as NSString).substring(from: NSMaxRange(selection))
        start = selection.location
        after = rest.allSatisfy(\.isNewline) ? 0 : rest.utf16.count
    }

    func holds(_ caret: (length: Int, selection: NSRange)) -> Bool {
        caret.selection.location >= start && NSMaxRange(caret.selection) <= caret.length - after
    }
}

extension MacControl {
    func holdsPassage(_ passage: MacTypedPassage, in target: MacAXActTarget, context: MacOperationContext) -> Bool {
        let source = accessibilityActSource(context: context)
        let caret = (source as? SystemMacAXActSource)?.caret(target, context: context)
            ?? source.textInput(target, context: context).map { (length: $0.value.utf16.count, selection: $0.selection) }
        return caret.map(passage.holds) == true
    }
}

private extension SystemMacAXActSource {
    func caret(_ target: MacAXActTarget, context: MacOperationContext) -> (length: Int, selection: NSRange)? {
        MacAXExecutionLane.sync {
            guard let element = element(target.handle) else { return nil }
            func length() -> Int? {
                (MacAXAttributeRead.copyRaw(element, kAXNumberOfCharactersAttribute, context: context) as? NSNumber)?.intValue
            }
            guard let before = length(),
                  let raw = MacAXAttributeRead.copyRaw(element, kAXSelectedTextRangeAttribute, context: context),
                  let selection = MacAXAttributeRead.textRange(raw), let now = length() else { return nil }
            return (max(before, now), selection)
        }
    }
}
