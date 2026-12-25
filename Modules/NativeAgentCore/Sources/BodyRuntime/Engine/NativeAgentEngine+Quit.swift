import Foundation
import NativeAgentCore
import NativeAgentShared
import SenseCore
import MacNerves
import MindCore
import DeskCore
import ProviderRouting
// Blueprint: | `NativeAgentEngine+Quit.swift` | Close admission and drain turn, producer and resident settlement, naming each owner it waits on |

extension NativeAgentEngine {
    @MainActor private static var quitSettlement: Task<NativeCognitionSleepOutcome?, Never>?

    @MainActor
    public static func beginQuitSleep(after producers: Task<Void, Never>,
                                      browserDrain: Task<Void, Never>) -> Task<NativeCognitionSleepOutcome?, Never> {
        if let quitSettlement { return quitSettlement }
        let task = Task.detached { () -> NativeCognitionSleepOutcome? in
            await producers.value
            ModuleLog.app("[quit] drained producers")
            await quitDrained("browser") { await browserDrain.value }
            ModuleLog.app("[quit] waiting on admitted turns")
            let events = EventDeadlinePhysiology.storeAndFileEvents(paths: [],
                notifications: [ChatCancelFlag.InFlightDidChange.name])
            var iterator = events.makeAsyncIterator()
            let admitted = NativeAgentEngine.live.turns.inFlightRunIDs()
            if !admitted.isEmpty { ModuleLog.app("[quit] admitted turns in flight: %@", admitted.sorted().joined(separator: ", ")) }
            while !NativeAgentEngine.live.turns.inFlightRunIDs().isEmpty {
                guard await iterator.next() != nil else {
                    ModuleLog.app("[quit] admitted-turn observation ended before completion")
                    await quitDrained("work handed on") { await AgentJobs.leave(service: NativeAgentEngine.live.agentJobs) }
                    return nil
                }
            }
            ModuleLog.app("[quit] drained admitted turns")
            await quitDrained("work handed on") { await AgentJobs.leave(service: NativeAgentEngine.live.agentJobs) }
            await quitDrained("tool dispatch settlement") { await TurnEngine.joinDispatchSettlements() }
            await quitDrained("work handed on last") { await AgentJobs.leave(service: NativeAgentEngine.live.agentJobs) }
            await quitDrained("Mac rooms") { await NativeAgentEngine.live.bodyField?.closeRooms() }
            await quitDrained("memory promoter") { await AdaptiveMemoryPromoter.shared.sleep() }
            await quitDrained("contact reply writes") { await AgentConversationStore.joinPendingReplyWrites() }
            await quitDrained("sense news handoffs") { await SenseNewsBoard.shared.joinAttentionDrain() }
            await quitDrained("attention posts") { await Attention.joinPendingPosts() }
            await quitDrained("session usage receipts") { await LLMCallTraceRecorder.joinPendingUsageReceipts() }
            await quitDrained("dream theme extractions") { await NativeCognitionRuntime.joinPendingDreamThemeExtractions() }
            await quitDrained("turn traces") { await TurnTraceBus.shared.drainForProcessExit() }
            ModuleLog.app("[quit] waiting on mind")
            let slept = await NativeAgentEngine.live.mind?.end() ?? .noMind
            ModuleLog.app("[quit] drained mind")
            await quitDrained("chat history index") { await ChatHistoryIndex.joinPendingAbsorptions() }
            return slept
        }
        quitSettlement = task
        return task
    }

    public static func sleepMind(after settlement: Task<NativeCognitionSleepOutcome?, Never>) async -> String {
        await settlement.value?.summary ?? "did not settle: admitted-turn observation unavailable"
    }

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
            async let wakes: Void = quitDrained("part wake") { await PartWakeCoordinator.shared.stop() }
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

    public static func quitDrained(_ name: String, _ piece: () async -> Void) async {
        ModuleLog.app("[quit] waiting on %@", name)
        await piece()
        ModuleLog.app("[quit] drained %@", name)
    }

    public static func retireResidentWork(after settlement: Task<NativeCognitionSleepOutcome?, Never>,
                                          shutdownSenses: @escaping @Sendable () async -> Void) async -> Bool {
        guard await settlement.value != nil else {
            ModuleLog.app("[quit] dependencies retained: admitted-turn observation unavailable")
            return false
        }
        async let chrome: Void = quitDrained("Chrome") { await NativeAgentEngine.live.chrome.stop() }
        async let chromeNews: Void = quitDrained("Chrome news") { await NativeChromeNews.shared.shutdown() }
        async let senses: Void = quitDrained("senses") { await shutdownSenses() }
        async let programs: Void = quitDrained("resident programs") { await OwnedProgramRunner.endResidents() }
        async let acp: Void = quitDrained("ACP connections") { await ToolDispatcher.closeACPConnections() }
        async let context: Void = quitDrained("Context Flow") { await NativeAgentEngine.live.contextFlow.stop() }
        async let embeddings: Void = quitDrained("embedding convergence") { await MemoryStore.shared.shutdownEmbeddingConvergence() }
        async let promoter: Void = quitDrained("memory promoter shutdown") { await AdaptiveMemoryPromoter.shared.shutdown() }
        async let projections: Void = quitDrained("memory projections") { await MemoryStore.shared.shutdownProjections() }
        async let trace: Void = quitDrained("trace") { await NativeAgentEngine.live.trace.stop() }
        _ = await (chrome, chromeNews, senses, programs, acp, context, embeddings, promoter, projections, trace)
        await quitDrained("organ beats") { await BackgroundLoopLifetimes.shared.joinPendingOrganPulses() }
        await quitDrained("post-retirement sense news handoffs") { await SenseNewsBoard.shared.closeAttentionDrain() }
        await quitDrained("post-retirement attention posts") { await Attention.joinPendingPosts() }
        await quitDrained("Mac app index") { await MacAppIndex.shared.shutdown() }
        return true
    }
}
