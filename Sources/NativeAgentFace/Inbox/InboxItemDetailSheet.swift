import SwiftUI
import NativeAgentShared
import Foundation
import Observation
// Blueprint: | `InboxItemDetailSheet.swift` | Shared capsule-note rows/documents and retained actions, the heading keeping and following the row's link; the typed Inbox owner settles every outcome |

extension InboxItemRecord {
    var sourceIcon: String { presentation?.icon ?? "bell.fill" }
    var sourceBadgeLabel: String { presentation?.badge ?? "SOURCE UNKNOWN" }

    var sourceWord: String {
        let label = sourceBadgeLabel
        guard label != "REM" else { return label }
        let words = label.replacingOccurrences(of: "-", with: " ").lowercased()
        return words.prefix(1).uppercased() + words.dropFirst()
    }

    var detailEyebrow: String {
        let level = severity.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !level.isEmpty, level.lowercased() != "info" else { return sourceWord }
        return "\(sourceWord) · \(AdvancedStatusWords.label(level))"
    }
}

struct InboxItemDetailSheet: View {
    let item: InboxItemRecord
    let actionFlight: InboxRowActionFlight
    let onClose: () -> Void

    @Environment(AppModel.self) private var appModel
    @State private var session = FacePageSession()

    private struct SelectedInboxRow: Equatable {
        let row: PartFace.Row?
        let errorMessage: String?
        let loaded: Bool
    }

    private var selected: SelectedInboxRow {
        let id = item.id
        return appModel.face.slot(.page("inbox")).select("inbox.detail." + id, as: PartFaceSnapshot.self) { snapshot in
            SelectedInboxRow(
                row: snapshot?.drawnFace?.allRows.first { $0.id == id },
                errorMessage: snapshot?.error?.message,
                loaded: snapshot != nil
            )
        }
    }

    var body: some View {
        let selected = self.selected
        let row = selected.row
        let detail = row?.detail.map(TurnSecretRedactor.redactText)
        let door = self.door(detail: detail)
        VStack(alignment: .leading, spacing: 0) {
            ShellSheetHeader(title: "Inbox", onDone: onClose)
            List {
                FaceView(face: page(row: row, detail: detail, selected: selected), door: door, session: session)
            }
            .faceList()
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .macFaceStyle()
        }
        .shellSheetFrame(.reading)
        .modifier(FaceObservation(demand: .key(.page("inbox"))))
        .onChange(of: row?.id, initial: true) { _, _ in
            guard let row, session.operation(for: item.id) == nil,
                  let read = row.actions?.first(where: { $0.id == "read" }), read.runs(from: "mac") else { return }
            session.submit(.init(section: "face:note", row: item.id), row: item.id, action: "read", value: nil,
                           call: read.call, door: door, expectedPageRevision: row.pageRevision)
        }
    }

    private var detailKey: String { "inbox-detail:" + item.id }

    private func page(row: PartFace.Row?, detail: String?, selected: SelectedInboxRow) -> PartFace {
        let heading: PartFace.Row
        if let row {
            let actions = row.actions?.filter { !["read", "view", "reply"].contains($0.id) }.map { action in
                PartFace.Action(id: action.id, label: TurnSecretRedactor.redactText(action.label), role: action.role,
                    doors: action.doors, call: action.call, open: action.open, unavailable: action.unavailable, aside: action.aside)
            }
            heading = .init(id: row.id, title: TurnSecretRedactor.redactText(row.title), at: row.at, symbol: row.symbol,
                            tone: row.tone, open: row.open, actions: actions, pageRevision: row.pageRevision)
        } else {
            heading = .init(id: item.id, title: item.title,
                            detail: selected.errorMessage ?? (!selected.loaded ? "Reading this note…" : "This note is no longer in my Inbox."))
        }
        var sections: [PartFace.Section] = [
            .init(id: "note", title: item.detailEyebrow, rows: [heading]),
        ]
        if let detail, !detail.isEmpty {
            sections.append(.init(id: detailKey, rows: [], block: .init(key: detailKey,
                text: detail.utf8.count <= PartFace.Block.inlineByteLimit ? detail : nil, revision: SHA256Hex.of(utf8: detail))))
        }
        return PartFace(sections: sections)
    }

    private func door(detail: String?) -> ClosureFaceDoor {
        let owner = appModel.pageDoor(page: "inbox", open: { _ in })
        return ClosureFaceDoor(open: follow, waitingOn: owner.waitingOn, read: { request in
            guard let detail, request.key == detailKey, request.revision == SHA256Hex.of(utf8: detail) else {
                throw PartCallError(code: "inbox_detail_changed", message: "The selected note's detail changed. Open it again.")
            }
            return detail
        }, perform: { submission in
            let outcome = await actionFlight.perform { await owner.act(submission) }
            if submission.action != "read", outcome.accepted, outcome.failure == nil, outcome.effects != .unknown { onClose() }
            return outcome
        })
    }

    private func follow(_ link: String) {
        onClose()
        Task {
            do {
                _ = try await MacFaceLinks.follow(link, appModel: appModel) { card in
                    ApplicationLifetime.shared.request(.activity(card.kind == .approval ? .approvals : .inbox))
                }
            } catch { appModel.systemToasts.push(error: error.localizedDescription) }
        }
    }
}

@MainActor @Observable
final class InboxRowActionFlight {
    private(set) var isInFlight = false

    func perform(operation: @MainActor () async -> FaceActOutcome) async -> FaceActOutcome {
        guard !isInFlight else {
            return .interrupted(WireFailure(code: "inbox_action_pending", message: "Another note action is still waiting on its owner.",
                                            cause: nil, effects: .none))
        }
        isInFlight = true
        defer { isInFlight = false }
        return await operation()
    }
}
