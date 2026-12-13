import CoreGraphics
import AppKit
import NativeAgentShared
// Blueprint: | `ShotgunController+FaceCalls.swift` | Reverse calls for step-aside, driving feedback, pointer passage and the agent's ring |

@MainActor
extension ShotgunController {
    func installCalls(on router: FaceCallRouter, client: PipeFaceClient) {
        connect(client: client)
        router.register({ [weak self] call in
            guard let self else { throw FaceWireError.disconnected }
            switch call {
            case .stepAside(let driver):
                try await self.stepAsideForScreen(driver: driver)
            case .toggleShotgun:
                self.toggle()
            case .agentHandsMoved(let driver):
                try await self.handsMoved(driver)
            case .agentPointerMoved(let presentation):
                try await self.showPointer(presentation)
            case .agentMarked(let mark):
                return try await self.showMark(mark)
            case .passPointerThrough(let operation, let x, let y, let driver):
                try self.preparePointer(operation: operation, at: CGPoint(x: x, y: y), driver: driver)
            case .restorePointerInteraction(let operation):
                try RendererProtection.shared.restorePointer(operation: operation)
            case .checkKeyboard:
                try RendererProtection.shared.requireKeyboardFree()
            default: return nil
            }
            return .acknowledged
        }, disconnect: { [weak self] in self?.disconnect() })
    }
}
