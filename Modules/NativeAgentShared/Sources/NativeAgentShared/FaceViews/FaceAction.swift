import SwiftUI
// Blueprint: | `FaceAction.swift` | A view's environment action keeps its identity across redraws and calls the current handler |

@MainActor
public final class FaceAction<Input>: Equatable {
    fileprivate var perform: (@MainActor @Sendable (Input) -> Void)?

    public func callAsFunction(_ input: Input) { perform?(input) }

    public nonisolated static func == (lhs: FaceAction, rhs: FaceAction) -> Bool { lhs === rhs }
}

extension View {
    @MainActor public func faceAction<Input>(_ key: WritableKeyPath<EnvironmentValues, FaceAction<Input>?>,
                                             _ perform: (@MainActor @Sendable (Input) -> Void)?) -> some View {
        modifier(FaceActionModifier(key: key, perform: perform))
    }
}

private struct FaceActionModifier<Input>: ViewModifier {
    let key: WritableKeyPath<EnvironmentValues, FaceAction<Input>?>
    let perform: (@MainActor @Sendable (Input) -> Void)?
    @State private var action = FaceAction<Input>()

    func body(content: Content) -> some View {
        action.perform = perform
        return content.environment(key, perform == nil ? nil : action)
    }
}
