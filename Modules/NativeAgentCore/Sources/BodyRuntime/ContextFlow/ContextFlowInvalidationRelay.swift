import MindCore
import NativeAgentCore
// Blueprint: | `ContextFlowInvalidationRelay.swift` | Relay invalidations to the attached ContextFlow runtime |

actor ContextFlowInvalidationRelay {
    static let shared = ContextFlowInvalidationRelay()

    private var coordinator: (any DerivedStateInvalidationSink)?

    func set(_ sink: (any DerivedStateInvalidationSink)?) {
        coordinator = sink
    }

    func current() -> (any DerivedStateInvalidationSink)? {
        coordinator
    }
}
