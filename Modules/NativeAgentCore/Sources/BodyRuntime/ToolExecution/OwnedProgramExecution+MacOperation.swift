import NativeAgentCore
import SenseCore
import Foundation
import MacNerves
// Blueprint: | `OwnedProgramExecution+MacOperation.swift` | Mac operation context from the held execution |

extension OwnedProgramExecution {
    func macOperation(dataRoot: URL) -> MacOperationContext {
        var context = MacOperationContext(dataRoot: dataRoot, deadline: deadline)
        context.life = turn?.enclosingCall ?? deadlines.innermostCall
        context.handsBack = options.handsBack
        context.readContent = readContent
        return context
    }
}
