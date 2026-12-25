import AppKit
import BodyRuntime
import Foundation
import MindCore
import NativeAgentShared
import Observation
import PersistenceCore

// Blueprint: | `NativeAgentAppCoordinator.swift` | `ApplicationLifetime`: bootstrap and window destinations; a start only to carry out a Shortcuts action, a service or a notification's reply opens no window (`startsQuietly`) unless the user's own launch brought the app forward |

extension FaceDestination {
    static let chat = FaceDestination(page: "chat", item: nil, session: nil, message: nil)
    static let approvals = FaceDestination(page: "approvals", item: nil, session: nil, message: nil)
}

@MainActor @Observable
final class ApplicationLifetime {
    var appModel: AppModel?
    @ObservationIgnored private var preparationTask: Task<Void, Error>?
    @ObservationIgnored private var preparationClosed = false
    @ObservationIgnored private(set) var startsQuietly = false

    func prepare(quietly: Bool = false) async throws {
        if quietly { startsQuietly = true }
        guard !preparationClosed else { throw CancellationError() }
        if preparationTask == nil {
            preparationTask = Task {
                try Task.checkCancellation()
                guard await NativeAgentApp.prepare() else { throw CocoaError(.fileReadUnknown) }
            }
        }
        try await preparationTask?.value
        guard !preparationClosed else { throw CancellationError() }
    }

    func stopPreparation() {
        preparationClosed = true
        preparationTask?.cancel()
    }

    func joinPreparation() async {
        _ = await preparationTask?.result
    }

    static let shared = ApplicationLifetime()

    func applicationDidFinishLaunching() {
        guard let appModel else { return }
        Task { @MainActor in await appModel.loadChatState() }
        NativeAgentHotkeyBootstrap.start(appModel: appModel)
        Task.detached(priority: .utility) {
            await EmbeddingModelDownloadController.shared.start()
            await MemoryStore.shared.warmUpEmbeddingsAtLaunch()
        }
    }
}
