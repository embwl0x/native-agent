import BodyRuntime
import Foundation
import NativeAgentShared
// Blueprint: | `BodySettingsActHandler+Day.swift` | The user's first return after a night offers Today once, in the HUD on the card and in the window as a page, never over a draft or a turn of theirs |

extension BodySettingsActHandler {
    func meetDay() async {
        guard !meetingDay, let model = appModel, let mind = engine.cognition else { return }
        meetingDay = true
        defer { meetingDay = false }
        guard let began = await mind.dayToMeet(), let face = try? BodyFacePresentation.current(model: model), let scene = face.scene else { return }
        if scene.destination?.page == "today" { return await mind.metDay(began) }
        if let session = scene.selectedSession, ChatSessionCommands.isRunning(session, model) { return }
        do {
            let reply = try await face.call(.navigate(.init(destination: .init(page: "today", item: nil, session: nil, message: nil), policy: .morning)))
            switch reply {
            case .acknowledged: await mind.metDay(began)
            case .navigation(let receipt) where receipt.disposition == .mounted: await mind.metDay(began)
            default: break
            }
        } catch { ModuleLog.app("[today] could not offer Today: %@", error.localizedDescription) }
    }
}
