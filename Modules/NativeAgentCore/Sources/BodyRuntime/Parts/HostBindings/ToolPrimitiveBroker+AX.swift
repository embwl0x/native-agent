import SenseCore
import Foundation
import PersistenceCore
import MacNerves
// Blueprint: | `ToolPrimitiveBroker+AX.swift` | Authorized accessibility reads |

extension ToolPrimitiveBroker {
    private func axQueryWatch(_ query: MacAXQuery) -> MacScreenWatch? {
        guard permissions.contains(.flag(.screenWatch)), let watch, watch.axQueryActive,
              watch.axQueryBundleID.flatMap(OpenURLClassification.normalizedBundleID) == query.bundleID else { return nil }
        return watch
    }

    func axQueryReachFailure(_ query: MacAXQuery) -> SenseFailure {
        SenseFailure(code: "undeclared_target", message: """
            Declare app_read:\(query.bundleID) or app_write:\(query.bundleID), or use an admitted, active screen.watch for this app.
            """)
    }

    func readAXQuery(_ query: MacAXQuery, context: MacOperationContext) async throws -> JSONValue {
        try Task.checkCancellation()
        let watchOnly = !query.declaresApp(permissions)
        let watch = axQueryWatch(query)
        let scope: MacScreenWatch.AXQueryScope?
        if let watch {
            scope = await watch.axQueryScope()
            try Task.checkCancellation()
            guard scope != nil, axQueryWatch(query) === watch else {
                if watchOnly { throw axQueryReachFailure(query) }
                return MacAXQuery.status("withheld", "watch_scope_changed")
            }
        } else {
            if watchOnly { throw axQueryReachFailure(query) }
            scope = nil
        }
        guard !closed else { throw CancellationError() }
        let scrub = redactor
        let result = try await query.read(context: context, watch: scope, watchOnly: watchOnly) { scrub($0) }
        try Task.checkCancellation()
        if let watch, await watch.axQueryScope() != scope {
            return MacAXQuery.status("withheld", "watch_scope_changed")
        }
        guard !closed, !Task.isCancelled else { throw CancellationError() }
        guard axQueryWatch(query) === watch else { return MacAXQuery.status("withheld", "watch_scope_changed") }
        guard redactor.values.count == scrub.values.count else { return MacAXQuery.status("withheld", "redaction_scope_changed") }
        return result
    }
}
