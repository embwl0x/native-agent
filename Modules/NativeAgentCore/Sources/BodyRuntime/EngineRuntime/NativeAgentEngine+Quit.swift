import Foundation
import NativeAgentCore
import NativeAgentShared
import SenseCore
import MacNerves
import MindCore
import DeskCore
import ProviderRouting
// Blueprint: | `NativeAgentEngine+Quit.swift` | Close admission and drain turn, producer and resident settlement |

extension NativeAgentEngine {
    @MainActor private static var quitSettlement: Task<NativeCognitionSleepOutcome?, Never>?

    @MainActor
    public static func beginQuitSleep(after producers: Task<Void, Never>,
                                      retireBrowser: @escaping @MainActor @Sendable () -> Void) -> Task<NativeCognitionSleepOutcome?, Never> {
        if let quitSettlement { return quitSettlement }
        let task = Task.detached { () -> NativeCognitionSleepOutcome? in
            await producers.value
            ModuleLog.app("[quit] drained producers")
            // Arm before the registry read so admitted producers’ final completions cannot race it.
            let events = EventDeadlinePhysiology.storeAndFileEvents(paths: [],
                notifications: [ChatCancelFlag.InFlightDidChange.name])
            var iterator = events.makeAsyncIterator()
            while !NativeAgentEngine.live.turns.inFlightRunIDs().isEmpty {
                guard await iterator.next() != nil else {
                    ModuleLog.app("[quit] admitted-turn observation ended before completion")
                    return nil
                }
            }
            ModuleLog.app("[quit] drained admitted turns")
            await quitDrained("tool dispatch settlement") { await SwiftNativeTurnEngine.joinDispatchSettlements() }
            await quitDrained("Mac rooms") { await NativeAgentEngine.live.bodyField?.closeRooms() }
            await quitDrained("memory promoter") { await AdaptiveMemoryPromoter.shared.sleep() }
            await quitDrained("contact reply writes") { await AgentConversationStore.joinPendingReplyWrites() }
            await quitDrained("attention posts") { await Attention.joinPendingPosts() }
            await quitDrained("session usage receipts") { await LLMCallTraceRecorder.joinPendingUsageReceipts() }
            await quitDrained("dream theme extractions") { await NativeCognitionRuntime.joinPendingDreamThemeExtractions() }
            await TurnTraceBus.shared.drainForProcessExit()
            let slept = await NativeAgentEngine.live.mind?.end() ?? .noMind
            ModuleLog.app("[quit] drained mind")
            await quitDrained("chat history index") { await ChatHistoryIndex.joinPendingAbsorptions() }
            await quitDrained("browser") { await retireBrowser() }
            return slept
        }
        quitSettlement = task
        return task
    }

    public static func sleepMind(after settlement: Task<NativeCognitionSleepOutcome?, Never>) async -> String {
        await settlement.value?.summary ?? "did not settle: admitted-turn observation unavailable"
    }

    /// Close producer admission when quit hold begins; keep dependencies alive until admitted runs settle.
    @MainActor
    public static func beginQuitProducerSettlement(appLaunch: Task<Void, Never>?, appObservers: [Task<Void, Never>] = []) -> Task<Void, Never> {
        stopLaunchWork()
        let launch = Array(launchTasks.values)
        let dataRoot = NativeAgentEngine.live.dataRoot
        let otherDoors = OtherDoorTurns.shared.stop()
        let make = NativeAgentEngine.live.make.shutdown()
        let bots = NativeAgentEngine.live.bots
        let helpers = Task.detached { await bots.shutdown() }
        let activity = NativeAgentEngine.live.activityWatch.makeTerminationDrain()
        let attention = NativeAgentEngine.live.ports.backgroundWork.attention
        let notifications = Task.detached { await attention.shutdown() }
        let cognition = NativeAgentEngine.live.mind?.beginClosingAdmission()
        NativeAgentEngine.live.abandonedTurns.disarm()
        AgentMemo.shared.shutdown()
        AgentOpened.shared.shutdown()
        NativeAgentNotifications.shutdown()
        return Task.detached {
            await quitDrained("clock deliveries") { await OneClock.at(dataRoot).finishScheduledDeliveries() }
            async let body: Void = quitDrained("body field") { await NativeAgentEngine.live.bodyField?.stop() }
            async let wakes: Void = quitDrained("part wake") { await EnginePartWake.shared.stop() }
            async let loops: Void = quitDrained("background loops") { await BackgroundLoopLifetimes.shared.shutdown() }
            async let helperRuns: Void = quitDrained("helper scheduler") { await helpers.value }
            async let attentionRouter: Void = quitDrained("attention router") { await notifications.value }
            async let cognitionAdmission: Void = quitDrained("cognition admission") { await cognition?.value }
            await quitDrained("launch work (\(launch.count))") { for task in launch { await task.value } }
            await quitDrained("app launch") { await appLaunch?.value }
            await quitDrained("app observers (\(appObservers.count))") { for observer in appObservers { await observer.value } }
            await quitDrained("other doors' turns") { await otherDoors.value }
            await quitDrained("make") { await make.value }
            await quitDrained("activity watch") { await activity.value }
            _ = await (body, wakes, loops, helperRuns, attentionRouter, cognitionAdmission)
        }
    }

    /// Each piece quit waits on names itself when it is seen done, so a quit that never answers names the piece still running.
    static func quitDrained(_ name: String, _ piece: () async -> Void) async {
        await piece()
        ModuleLog.app("[quit] drained %@", name)
    }

    /// The held quit retires resident dependencies after the sleep settled and before it answers the termination, so no clock bounds it:
    /// each step ends when its own work is seen done (cancelled tasks joined, writes returned) or its processes are seen exited.
    public static func retireResidentWork(after settlement: Task<NativeCognitionSleepOutcome?, Never>,
                                          shutdownSenses: @escaping @Sendable () async -> Void) async {
        // An unavailable barrier keeps dependencies until exit rather than retiring them under live turns.
        guard await settlement.value != nil else {
            ModuleLog.app("[quit] dependencies retained: admitted-turn observation unavailable")
            return
        }
        async let chrome: Void = NativeAgentEngine.live.chrome.stop()
        async let chromeNews: Void = NativeChromeNews.shared.shutdown()
        async let senses: Void = shutdownSenses()
        async let programs: Void = OwnedProgramRunner.endResidents()
        async let acp: Void = SwiftToolDispatcher.closeACPConnections()
        async let context: Void = NativeAgentEngine.live.contextFlow.stop()
        async let embeddings: Void = SwiftNativeMemoryV2.shared.shutdownEmbeddingConvergence()
        async let promoter: Void = AdaptiveMemoryPromoter.shared.shutdown()
        async let projections: Void = SwiftNativeMemoryV2.shared.shutdownProjections()
        async let trace: Void = NativeAgentEngine.live.trace.stop()
        _ = await (chrome, chromeNews, senses, programs, acp, context, embeddings, promoter, projections, trace)
        await quitDrained("post-retirement attention posts") { await Attention.joinPendingPosts() }
        // Retire inventory only after every producer, turn, sense and program has settled.
        await MacAppIndex.shared.shutdown()
    }
}
