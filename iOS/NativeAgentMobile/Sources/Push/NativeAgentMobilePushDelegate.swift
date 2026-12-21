import Foundation
import UIKit
// Blueprint: | `NativeAgentMobilePushDelegate.swift` | APNs registration and remote transport recovery |

final class NativeAgentMobilePushDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data
    ) {
        let token = deviceToken.map { String(format: "%02x", $0) }.joined()
        let bundleId = Bundle.main.bundleIdentifier ?? "io.github.embwl0x.nativeagent.ios"
        NSLog("[NativeAgentMobile] APNS token registered suffix=%@", String(token.suffix(8)))
        Task { @MainActor in
            guard let apnsEnvironment = await Task.detached(operation: { NativeAgentAPNSEnvironmentResolver.current() }).value else {
                iCloudSyncEngine.shared.syncError = PhoneNoticeCauses.shared.noted(
                    "I couldn't set up direct wakes from your Mac on this iPhone. Install the current signed NativeAgent to set them up.",
                    cause: "The signed APNS environment could not be read. Install the current signed iPhone app.")
                return
            }
            let environment = apnsEnvironment.rawValue
            guard let pairingStore = iCloudSyncEngine.shared.pairingStore,
                  pairingStore.iCloudPairingSecret != nil else {
                NSLog("[NativeAgentMobile] APNS token sync deferred until iCloud pairing")
                return
            }
            let deviceId = UIDevice.current.identifierForVendor?.uuidString
                ?? UIDevice.current.name
            let pairing = NativeAgentPushTokenSyncCache.pairingIdentity(
                secret: pairingStore.iCloudPairingSecret,
                secretVersion: pairingStore.knownSecretVersion
            )
            let fingerprint = NativeAgentPushTokenSyncCache.fingerprint(
                token: token,
                environment: environment,
                bundleId: bundleId,
                deviceId: deviceId,
                pairing: pairing
            )
            do {
                let needsSync = try await Task.detached { try NativeAgentPushTokenSyncCache().shouldSync(fingerprint) }.value
                if !needsSync {
                    return
                }
                _ = try await iCloudSyncEngine.shared.registerPushToken(
                    token: token,
                    environment: environment,
                    bundleId: bundleId,
                    deviceId: deviceId
                )
                try await Task.detached { try NativeAgentPushTokenSyncCache().markSynced(fingerprint) }.value
                NSLog("[NativeAgentMobile] APNS token synced to Mac")
            } catch {
                iCloudSyncEngine.shared.syncError = PhoneNoticeCauses.shared.noted(
                    "I couldn't finish setting up direct wakes from your Mac. Diagnostics on this iPhone has the cause.",
                    cause: "APNS token sync: \(error.localizedDescription)")
                NSLog("[NativeAgentMobile] APNS token sync failed: %@", error.localizedDescription)
            }
        }
    }

    func application(
        _ application: UIApplication,
        didFailToRegisterForRemoteNotificationsWithError error: Error
    ) {
        NSLog("[NativeAgentMobile] APNS registration failed: %@", error.localizedDescription)
        let detail = error.localizedDescription
        Task { @MainActor in
            iCloudSyncEngine.shared.syncError = PhoneNoticeCauses.shared.noted(
                "This iPhone couldn't register for direct wakes from your Mac. Diagnostics on this iPhone has the cause.",
                cause: "APNS registration failed: \(detail)")
        }
    }

    func application(
        _ application: UIApplication,
        didReceiveRemoteNotification userInfo: [AnyHashable: Any],
        fetchCompletionHandler completionHandler: @escaping (UIBackgroundFetchResult) -> Void
    ) {
        let completion = NativeAgentRemotePushCompletionGate(completionHandler)
        NativeAgentPushRecovery(application: application, completion: completion).start(userInfo: userInfo)
    }
}
