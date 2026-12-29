import Foundation
import NativeAgentShared
import Observation
import SwiftUI
// Blueprint: | `FaceObservation.swift` | One reader per demand, its page visibility, read failure and release |

extension EnvironmentValues {
    @Entry var faceObservationIssue: String? = nil
}

struct FaceObservation: ViewModifier {
    @Environment(AppModel.self) private var appModel
    @Environment(\.quietOffscreenRead) private var quietOffscreenRead
    @Environment(\.facePageStage) private var pageStage
    @State private var subscription = FaceObservationSubscription()
    @State private var held: String? = nil
    @Environment(\.faceObservationIssue) private var enclosingIssue
    let demand: FaceDemand?
    let reported: Binding<String?>?

    init(demand: FaceDemand?, reported: Binding<String?>? = nil) {
        self.demand = demand
        self.reported = reported
    }

    private var active: FaceDemand? {
        guard !quietOffscreenRead, let demand else { return nil }
        if case .key(.page) = demand { return pageStage.left && !pageStage.reached ? nil : demand }
        return pageStage.left || pageStage.folded && demand.isLook ? nil : demand
    }

    func body(content: Content) -> some View {
        let live = active
        content.environment(\.faceObservationIssue, reported?.wrappedValue ?? held ?? enclosingIssue).safeAreaInset(edge: .bottom) {
            if reported == nil, let held { FaceObservationIssue(text: held) }
        }
        .task(id: live) {
            guard let live else { return }
            report(nil)
            do { try await subscription.observe(live, client: appModel.client, stage: pageStage) }
            catch is CancellationError {
            } catch {
                guard !Task.isCancelled else { return }
                report(FaceActionFeedback.message(error, action: "observe this presentation"))
            }
        }
        .onChange(of: demand?.viewKey, initial: true) { _, key in subscription.read(key, in: appModel.face) }
    }

    private func report(_ issue: String?) {
        if let reported { reported.wrappedValue = issue } else { held = issue }
    }
}

struct FaceObservationIssue: View {
    let text: String

    var body: some View {
        Text(text).font(ShellType.label).foregroundStyle(NativeAgentShell.trouble).textSelection(.enabled).padding(NativeAgentSpacing.md)
    }
}

@MainActor final class FaceObservationSubscription {
    private var held: Task<Void, Error>?
    private var releaseFailure: WireFailure?
    private var reading: (key: FaceKey, feed: FaceFeed)?

    isolated deinit { if let reading { reading.feed.release(reading.key) } }

    func read(_ key: FaceKey?, in feed: FaceFeed) {
        guard key != reading?.key else { return }
        if let reading { reading.feed.release(reading.key) }
        reading = key.map { ($0, feed) }
        if let key { feed.hold(key) }
    }

    func observe(_ demand: FaceDemand, client: any FaceClient, stage: FaceStage? = nil) async throws {
        let previous = held
        previous?.cancel()
        let next = Task {
            _ = await previous?.result
            if let releaseFailure { throw releaseFailure }
            try Task.checkCancellation()
            let id = UUID()
            var issue: (any Error)?
            do {
                let watching: FaceStage?
                let initial: FaceDemand
                if case .key(.page(let page)) = demand, let stage {
                    watching = stage
                    initial = stage.shown ? demand : .pageAhead(page)
                } else {
                    watching = nil
                    initial = demand
                }
                try await client.act(.observe(id: id, demand: initial)).checkedObservation(id)
                if let watching {
                    var seen = initial == demand
                    for await shown in Observations({ watching.shown }) {
                        guard !Task.isCancelled else { break }
                        if shown == seen { continue }
                        try await client.act(.pageSight(id: id, seen: shown)).checkedAcknowledgement()
                        seen = shown
                    }
                } else {
                    let (lifetime, end) = AsyncStream<Void>.makeStream()
                    defer { end.finish() }
                    for await _ in lifetime { }
                }
            } catch is CancellationError {
            } catch { if !Task.isCancelled { issue = error } }
            let release = Task { try await client.act(.unobserve(id: id)).checkedAcknowledgement() }
            do { try await release.value }
            catch {
                let failure = WireFailure(code: "observation_release_failed", message: "The presentation could not release its body reader.",
                    cause: error.localizedDescription, effects: .unknown)
                releaseFailure = failure
                throw failure
            }
            if let issue { throw issue }
        }
        held = next
        defer { if held == next { held = nil } }
        try await withTaskCancellationHandler { try await next.value } onCancel: { next.cancel() }
    }
}
