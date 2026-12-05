import Foundation
import NativeAgentShared
// Blueprint: | `iCloudBridge+Observers.swift` | Consumer attachment and retained receive wakeup |

extension iCloudBridge {
    @discardableResult
    func observeIncomingMessages(onMessage: @escaping (BridgeMessage) -> Void) -> UUID {
        let id = UUID()
        messageHandlers[id] = onMessage
        Task {
            await dispatchLatestKVSChatProgress(key: KVSKey.chatProgressLatest)
            await dispatchLatestKVSChatProgress(key: KVSKey.chatNoticeLatest)
        }
        // Consumer registration must drain messages retained while that consumer was absent.
        if let ck = deviceTransport {
            Task {
                await reconsiderRefusedMacRecords(repairedReasons: [Self.consumerRefusal, Self.chatConsumerRefusal])
                await ck.drainIncoming()
            }
        }
        return id
    }

    @discardableResult
    func observeRejectedMessages(onReject: @escaping (ICloudBridgeRejectedMessage) -> Void) -> UUID {
        let id = UUID()
        rejectionHandlers[id] = onReject
        // Deliver retained rejections when their consumer registers.
        if let ck = deviceTransport { Task { await ck.drainIncoming() } }
        return id
    }

    func removeIncomingObserver(_ id: UUID?) {
        guard let id else { return }
        messageHandlers.removeValue(forKey: id)
    }

    @discardableResult
    func observeResyncHints(onResync: @escaping (BridgeMessage) -> Void) -> UUID {
        let id = UUID()
        resyncHintHandlers[id] = onResync
        if let ck = deviceTransport { Task { await ck.drainIncoming() } }
        return id
    }
}
