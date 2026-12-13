import AppKit
import BodyRuntime
import Foundation
import MindCore
import NativeAgentShared
import Observation
import PersistenceCore

// Blueprint: | `NativeAgentAppCoordinator.swift` | `ApplicationLifetime`: bootstrap and scene navigation; delivery proves acceptance only |

enum NativeAgentNavigationDestination: Equatable, Sendable {
    var faceDestination: FaceDestination? {
        switch self {
        case .sidebar(let item):
            if let home = SidebarItem.shellHome(for: item), var destination = Self.sidebar(home.parent).faceDestination {
                destination.item = home.tab
                return destination
            }
            return SidebarItem.doorPage(item).map { FaceDestination(page: $0, item: nil, session: nil, message: nil) }
        case .ownPage(let id): return FaceDestination(page: id, item: nil, session: nil, message: nil)
        case .activity(let section):
            let page = switch section {
            case .approvals: "approvals"
            case .inbox: "today_inbox"
            case .memoryProposals: "memory_proposals"
            case .cognitionProposals: "cognition"
            }
            return FaceDestination(page: page, item: nil, session: nil, message: nil)
        }
    }

    case sidebar(SidebarItem)
    case ownPage(String)
    case activity(ActivitySection)
}

@MainActor @Observable
final class ApplicationLifetime {
    var appModel: AppModel? {
        didSet { bootstrapProcessServicesIfReady() }
    }
    @ObservationIgnored private var preparationTask: Task<Void, Error>?
    @ObservationIgnored private var preparationClosed = false

    func prepare() async throws {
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

    private var didFinishLaunching = false
    private var didBootstrapProcessServices = false
    func applicationDidFinishLaunching() {
        guard !didFinishLaunching else { return }
        didFinishLaunching = true
        bootstrapProcessServicesIfReady()
    }

    func request(_ destination: NativeAgentNavigationDestination) {
        AppDelegate.requestFaceWindowIfInstalled(destination: destination.faceDestination)
    }

    private func bootstrapProcessServicesIfReady() {
        guard didFinishLaunching,
              !didBootstrapProcessServices,
              let appModel else { return }
        didBootstrapProcessServices = true
        Task { @MainActor in await appModel.loadChatState() }
        NativeAgentHotkeyBootstrap.shared.start(appModel: appModel)
        Task.detached(priority: .utility) {
            await EmbeddingModelDownloadController.shared.start()
            await MemoryStore.shared.warmUpEmbeddingsAtLaunch()
        }
    }
}
