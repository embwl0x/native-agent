import SenseCore
import Foundation
import NativeAgentCore
import NativeAgentShared
import MindCore
import PersistenceCore
import MacNerves
// Blueprint: | `FaceActRouter+Owners.swift` | Body onboarding and research acts return their owner's checked outcomes |

extension FaceActRouter {
    func research(_ query: String) async throws -> FaceActReply {
        let clean = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { throw Self.failure("empty_query", "Enter a research query.") }
        let result = try await ResearchClient(dataRoot: engine.dataRoot).search(query: clean)
        let rows = result.results.map { value in
            PartFace.Value.object(["title": .string(value.title), "url": .string(value.url), "snippet": .string(value.snippet),
                "source": value.source.map(PartFace.Value.string) ?? .null])
        }
        return .result(.object(["results": .array(rows), "unresponsive_engines": .array(result.unresponsiveEngines.map(PartFace.Value.string)),
            "gaps": .array(result.gaps.map(PartFace.Value.string))]))
    }

    func onboarding(_ act: OnboardingAct) async throws -> FaceActReply {
        switch act {
        case .greet, .bring:
            throw Self.failure("setup_platform_required", "The Mac app owns the first conversation and the restart that finishes bringing an agent here.")
        case .start:
            let (disposition, detail) = try await readOnboardingFace(start: true)
            return .onboarding(disposition: disposition, detail: detail)
        case .complete(let name, let type, let user):
            let result = try await engine.completeOnboarding(payload: .init(agentName: name, personaType: type, userName: user), resident: engine)
            return completion(result)
        case .resume:
            return completion(try await engine.resumePendingOnboarding(resident: engine))
        case .repairProfile(let name, let type, let user):
            let result = try await engine.repairOnboardingProfile(payload: .init(agentName: name, personaType: type, userName: user),
                publishVerdict: { [feed = engine.face] read in await feed.post(Self.onboardingFace(read), at: .onboarding) },
                publishProfile: { [engine] in
                    do { _ = try await engine.persona.loadProfile() }
                    catch { SystemToastCenter.shared.push(error: error.localizedDescription) }
                }, resident: engine)
            return completion(result)
        case .reset(let confirmed):
            let result = try await engine.resetOnboarding(confirm: confirmed, resident: engine)
            return .result(.object(["ok": .bool(result.ok),
                "error": result.error.map(PartFace.Value.string) ?? .null]))
        case .leaveCopy:
            try await engine.copies.takeBack()
            return .result(.object(["ok": .bool(true)]))
        }
    }

    private func completion(_ result: OnboardingCompleteResult) -> FaceActReply {
        .result(.object(["ok": .bool(result.ok), "agentName": result.agentName.map(PartFace.Value.string) ?? .null,
            "personaType": result.personaType.map(PartFace.Value.string) ?? .null, "userName": result.userName.map(PartFace.Value.string) ?? .null,
            "error": result.error.map(PartFace.Value.string) ?? .null, "detail": result.detail.map(PartFace.Value.string) ?? .null]))
    }

    @discardableResult
    public func readOnboardingFace(start: Bool = false) async throws -> (OnboardingDisposition, String?) {
        let client = engine.onboarding
        return try await engine.face.read(at: .onboarding) {
            let read = if start { try await client.startOnboarding() } else { try await client.readOnboarding() }
            var face = Self.onboardingFace(read)
            if face.disposition == .fresh { face.copies = try await engine.arrivalRows() }
            return ((face.disposition, read.profileUnreadable), face)
        }
    }

    private static func onboardingFace(_ read: OnboardingStartResult) -> OnboardingFace {
        let rows = read.abilityOverview.map {
            PartFace.Row(id: $0.id, title: $0.title, detail: $0.detail, actions: [])
        }
        return OnboardingFace(disposition: read.disposition(buildFailed: false), agentName: read.currentPersonaName,
            abilityOverview: rows, state: .ready)
    }
}
