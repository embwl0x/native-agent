import AVFoundation
// Blueprint: | `PhoneCamera+Permission.swift` | The camera permission a photo needs, for the message box and the agent's own ask: asked once, after a line of what it is for |

extension PhoneCamera {
    @MainActor static func allowed() async -> Bool {
        if AVCaptureDevice.authorizationStatus(for: .video) == .notDetermined { await PhoneAsk.camera.say() }
        return await AVCaptureDevice.requestAccess(for: .video)
    }
}
