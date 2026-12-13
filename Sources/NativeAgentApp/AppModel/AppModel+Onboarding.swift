import Foundation
import SwiftUI
import BodyRuntime
import NativeAgentShared
import NativeAgentCore
import PersistenceCore
import MindCore
import WidgetKit
import AppIntents
import Observation
import ProviderRouting
import SenseCore
import DeskCore
// Blueprint: | `AppModel+Onboarding.swift` | `AppModel`: first-run greeting port and onboarding commands |

@MainActor
extension AppModel: FirstRunWelcomePort {
    var firstRunDataRoot: URL { engine.dataRoot }
    var firstRunIsPublicRelease: Bool { InstallPaths.isPublicReleaseBundle }
    var firstRunSessionIsBusy: Bool { engine.turns.runtime.busySessions.contains(activeChatSessionId) }
    var firstRunSyntheticErrorIDPrefix: String { Self.syntheticErrorIDPrefix }

    func firstRunMessages(for sessionID: String) -> [ChatMessage] {
        engine.transcripts.displayedTranscript(for: sessionID).messages
    }
    func firstRunLoadMessages(for sessionID: String) async throws {
        _ = try await engine.transcripts.loadMessages(sessionId: sessionID, cached: true)
        _ = try engine.transcripts.completeDisplayedMessages(for: sessionID)
    }

    func markFirstRunWelcomePending() {
        firstRunWelcomeTransaction.markFirstRunWelcomePending(port: self)
    }

    @discardableResult
    func maybeSendFirstRunGreeting() async -> FirstRunGreetingOutcome {
        let outcome = await firstRunWelcomeTransaction.maybeSendFirstRunGreeting(port: self)
        if case .rejected = outcome, let message = outcome.routeFailureMessage {
            statusText = message
        }
        if case .delivered = outcome { AppDelegate.registerLoginItemInBackground() }
        return outcome
    }

    var firstConversationPersonName: String {
        get throws { try engine.transcripts.firstConversationPersonName }
    }

    func firstRunGreetingHasReadyProvider() async -> Bool {
        let providersFresh = await loadProvidersForChat()
        return providersFresh && engine.providers.chatCanBegin
    }

    func sendFirstRunGreeting(
        _ kickoff: String,
        sessionID: String
    ) async -> MacChatTurnAcceptance {
        return await sendChat(kickoff, sessionId: sessionID, hideUserBubble: true, requireIdleAndEmpty: true)
    }

}
