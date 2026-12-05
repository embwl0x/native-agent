// Blueprint: | `BrowserRunCancellationLatch.swift` | Hold browser cancellation until the run attaches |

@MainActor
public final class BrowserRunCancellationLatch {
    public nonisolated init() {}
    private var cancellationRequested = false
    private var cancelAction: (@MainActor () -> Void)?

    public func install(_ action: @escaping @MainActor () -> Void) {
        guard !cancellationRequested else {
            action()
            return
        }
        cancelAction = action
    }

    public func cancel() {
        cancellationRequested = true
        let action = cancelAction
        cancelAction = nil
        action?()
    }
}
