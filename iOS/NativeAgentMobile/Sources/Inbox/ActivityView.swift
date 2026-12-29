import Foundation
import SwiftUI
import NativeAgentShared
// Blueprint: | `ActivityView.swift` | Phone Activity and Inbox review, signed decisions and navigation |

extension ApprovalRequest {
    var canDecideOnPhone: Bool { remoteResolvable == true && localOnly == false && action != "studio.canon" }
}

struct ActivityView: View {
    private let sync = iCloudSyncEngine.shared
    @State private var pushed: MobileFaceDestination?

    private var today: PartFace? { sync.faces["today"]?.face }


    var body: some View {
        AlivePage(title: today?.title ?? "Today", line: today?.line) {
            MobileFaceRows(page: "today") { pushed = $0 }
                .readingPieces(enabled: pushed == nil) { rows in
                    guard let pairing = AgentNameCache.fingerprint(iCloudBridge.shared.pairingSecretForPhoneRequests) else { return }
                    guard let news = sync.faces["today"]?.drawnFace?.news.flatMap(\.allRows) else { return }
                    let words = rows.compactMap { seen in
                        news.first { $0.id == seen.id && $0.reachable == seen }.map { KnownWord(change: $0, at: Date()) }
                    }
                    guard !words.isEmpty else { return }
                    Task { await iCloudBridge.shared.tellKnown(words, pairing: pairing) }
                }
        }
        .navigationDestination(item: $pushed) { $0.view }
        .refreshable {
            await sync.refreshPages()
            await sync.refreshActivitySnapshot()
        }
        .task {
            await sync.refreshActivitySnapshot()
        }
        .onAppear {
            openDesignSampleScreen()
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("-todaySample") { sync.faces.show(Self.sampleToday, as: "today") }
            #endif
        }
    }

    private func openDesignSampleScreen() {
        switch MobileDesignSamples.screen {
        case "approvals", "inbox", "inboxItem": pushed = .page("inbox")
        default: break
        }
    }

    #if DEBUG
    static let sampleToday = PartFaceSnapshot(part: "today", version: nil, sourceEpoch: 1, status: .ready, face: PartFace(
        title: "Today", line: "Two things are waiting on you. One answer you haven't read.", sections: [
            .init(id: "waiting:0", title: "Waiting for you", style: .list, rows: [
                .init(id: "a1", title: "Add a calendar block", detail: "Tomorrow 9–11 AM, “Outline”", open: "approval:sample-approval"),
                .init(id: "desk", title: "2 Desk items are waiting on you", open: "page:desk"),
            ]),
            .init(id: "asked", title: "Answers you haven't read", style: .list, rows: [
                .init(id: "news:asked:outline", title: "Outline", detail: "The second draft is ready.", at: "2026-11-04T14:40:00Z", open: "chat:main"),
            ]),
            .init(id: "changed", title: "What changed", style: .list, rows: [
                .init(id: "ending:claude", title: "Claude Code finished \"Garden site\"", at: "2026-11-04T13:10:00Z"),
            ]),
            .init(id: "day", title: "Your day", style: .timeline, rows: [
                .init(id: "plan:bank", title: "Call the bank", detail: "You told me yesterday", open: "chat:main"),
            ]),
            .init(id: "did", style: .list, rows: [
                .init(id: "own", title: "My day", detail: "I found something out, kept two moments and talked with you.", tone: .quiet, rows: [
                    .init(id: "own:garden", title: "I found out", detail: "The heirloom tomatoes want a week more indoors.", at: "2026-11-04T04:10:00Z",
                          open: "chat:main"),
                    .init(id: "kept", title: "I kept two moments", at: "2026-11-04T15:20:00Z"),
                    .init(id: "talked", title: "Talked with you", at: "2026-11-04T15:02:00Z", open: "chat:main"),
                ]),
            ]),
            .init(id: "queues", style: .flow, rows: [
                .init(id: "approvals", title: "Approvals and past decisions", open: "page:today/approvals"),
                .init(id: "inbox", title: "Every note I've left you", open: "page:today/inbox"),
                .init(id: "rem", title: "Growth proposals", open: "page:today/cognitionProposals"),
            ]),
        ]), error: nil, owed: false)
    #endif
}
