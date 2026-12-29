import SwiftUI
import Foundation
import NativeAgentShared
// Blueprint: | `DiagnosticsView.swift` | Mac diagnostics face, how long each step of the last messages took, and phone push, verification, refusal and connection evidence, and the developer cause behind the notices that record one (direct wake setup, the Mac announcement, an incomplete alert record, sharing from other apps, an unfinished pairing, the Mac pairing key's last failed read) |


struct DiagnosticsView: View {
    private let sync = iCloudSyncEngine.shared
    private let cloudReplies = iCloudBridge.shared
    private let causes = PhoneNoticeCauses.shared
    private let talk = TalkTimings.shared
    @Environment(PairedMacClient.self) private var bridgeClient
    @Environment(PairingStore.self) private var pairingStore
    @State private var pushReceipts: PushReceiptLedger.Reading?
    @State private var trips: [ConversationTrip] = []
    @State private var pushed: MobileFaceDestination?

    var body: some View {
        let face = sync.faces["diagnostics"]?.face
        AlivePage(title: face?.title ?? "Diagnostics", line: face?.line) {
            MobileFaceRows(page: "diagnostics") { pushed = $0 }
            FaceView(face: localFace, door: ReadOnlyFaceDoor(), session: sync.pageSessions.page("phone-diagnostics"))
        }
        .navigationDestination(item: $pushed) { $0.view }
        .refreshable {
            await sync.refreshPages()
            _ = await sync.refreshRunsSnapshot()
        }
        .task {
            let changes = NotificationCenter.default.messages(for: PushReceiptLedger.DidChange.self)
            pushReceipts = await Self.readPushReceipts()
            for await _ in changes {
                guard !Task.isCancelled else { return }
                pushReceipts = await Self.readPushReceipts()
            }
        }
        .task {
            _ = await sync.refreshRunsSnapshot()
        }
        .task(id: sync.lastSyncAt) { trips = await ConversationShelf.shared.trips(last: 8) }
    }

    @concurrent nonisolated private static func readPushReceipts() async -> PushReceiptLedger.Reading {
        PushReceiptLedger.load()
    }

    private var localFace: PartFace {
        let pushRows: [PartFace.Row]
        if let reading = pushReceipts {
            if let failure = reading.failure { pushRows = [.init(id: "failure", title: failure, tone: .failed)] }
            else if reading.entries.isEmpty { pushRows = [.init(id: "empty", title: "No pushes recorded on this \(PhoneDevice.name).")] }
            else { pushRows = reading.entries.prefix(8).map { .init(id: $0.id, title: $0.source, at: $0.receivedAt.ISO8601Format()) } }
        } else { pushRows = [.init(id: "waiting", title: "Reading this \(PhoneDevice.name)'s push receipts…")] }
        var sections: [PartFace.Section] = [.init(id: "pushes", title: "Recent pushes", rows: pushRows)]
        if !trips.isEmpty {
            sections.insert(.init(id: "trips", title: "Recent messages, press to answer", rows: trips.map { trip in
                .init(id: trip.id, title: trip.line, value: trip.id, at: trip.pressed.ISO8601Format())
            }), at: 0)
        }
        let keyRead = cloudReplies.macPairingKey?.failure.map {
            [PartFace.Row(id: "pairing-key-read", title: "I couldn’t read your Mac’s current pairing key.", detail: $0)]
        } ?? []
        if !causes.entries.isEmpty || !keyRead.isEmpty {
            sections.append(.init(id: "notice-causes", title: "Causes behind recent notices", rows: keyRead + causes.entries.map { entry in
                PartFace.Row(id: entry.id.uuidString, title: entry.notice, detail: entry.cause, at: entry.at.ISO8601Format())
            }))
        }
        if !talk.entries.isEmpty {
            sections.append(.init(id: "talk-timings", title: "Recent talk timings", rows: talk.entries.reversed().map { entry in
                .init(id: entry.id, title: entry.line, value: entry.id, at: entry.at.ISO8601Format())
            }))
        }
        var rows: [PartFace.Row] = [.init(id: "state", title: "State", value: bridgeClient.line),
            .init(id: "pairing", title: "Pairing", value: pairingStore.usesICloudTransport ? "iCloud" : "Not paired")]
        if let lastSeen = bridgeClient.lastSeenAt { rows.append(.init(id: "seen", title: "Last seen", at: lastSeen.ISO8601Format())) }
        let state = StatusConnectionPresentation.syncState(lastSyncedAt: sync.transportDeliveryAt(screenGroup: "runs"))
        rows.append(.init(id: "sync", title: "Last synced", detail: StatusConnectionPresentation.detail(for: state),
            value: StatusConnectionPresentation.cardValue(for: state)))
        sections.append(.init(id: "connection", title: "Connection", rows: rows))
        return .init(sections: sections)
    }
}
