import Foundation
import DeskCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `DeviceSync.swift` | Canonical-root phone runtime composition and Desk attention delivery. |

@MainActor
public final class DeviceSync {
    nonisolated let storage = DeviceSyncStorage()
    public nonisolated let dataRoot: URL
    nonisolated let liveTurns = ChatLiveTap()
    private nonisolated let rootEngine: NativeAgentEngine.Reference
    nonisolated var owner: NativeAgentEngine {
        get throws { try rootEngine.resolve() }
    }
    private nonisolated let mind: @Sendable () -> NativeCognitionRuntime?
    nonisolated let mindChanges: @Sendable () -> AsyncStream<NativeCognitionRuntimeChange>
    public nonisolated let apns = SwiftNativeAPNSSender()
    nonisolated let needsUser: DeskNeedsUser

    public lazy var bridge = iCloudBridge(sync: self)
    public lazy var engine = MacSyncEngine(sync: self)
    public lazy var relay = MacSyncMobileNotificationRelay(sync: self)
    public lazy var pairedPhones = PairedPhoneStore(url: dataRoot.appendingPathComponent("paired_phones.json"), storage: storage)

    nonisolated init(dataRoot: URL, engine: NativeAgentEngine.Reference, mind: @escaping @Sendable () -> NativeCognitionRuntime?,
                            mindChanges: @escaping @Sendable () -> AsyncStream<NativeCognitionRuntimeChange>) {
        self.dataRoot = dataRoot
        self.rootEngine = engine
        self.mind = mind
        self.mindChanges = mindChanges
        self.needsUser = DeskNeedsUser(dataRoot: dataRoot)
    }

    func retryRequestedResults() async {
        do { try await owner.ports.backgroundWork.attention.retryRequestedResults(dataRoot: dataRoot) }
        catch { nativeLog("requested_result: publication retry failed: %@", error.localizedDescription) }
    }

    nonisolated var cognition: NativeCognitionRuntime? { mind() }

    /// Attention follows the app's overview, so phone-sync shutdown cannot suppress it.
    public nonisolated func evaluateNeedsUser(items: [DeskItem]) async {
        do { try await needsUser.evaluate(items: items) }
        catch {
            let failure = "Desk questions remain owed: \(error.localizedDescription)"
            await MainActor.run { self.engine.syncError = failure }
        }
    }
}
