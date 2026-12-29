import Foundation
import SwiftUI
import NativeAgentShared
// Blueprint: | `SimpleHelperThread.swift` | One thread from each helper's index row, with the page's controls and brief under the name, dated runs opening their own entries, messages and an explicit recipient |

struct SimpleHelperRuns: View {
    let helperID: String
    var headed = true
    let openChat: () -> Void
    @Environment(AppModel.self) private var appModel
    private var contactID: String { "bot:" + helperID }
    private var place: SimpleThreadPlace { appModel.threadPlace(contactID) }
    private var slot: FaceSlot { appModel.face.slot(.helperRuns(helperID)) }
    private var thread: FaceSlot { appModel.face.slot(.contactThread(contactID)) }
    private var spot: String { AppModel.contactPlace(contactID) }
    private var name: String {
        appModel.face.slot(.helpers).select("name." + helperID, as: HelpersFace.self) { $0?.rows.first { $0.id == helperID }?.title } ?? "Helper"
    }

    var body: some View {
        @Bindable var place = self.place
        ScrollView {
            LazyVStack(alignment: .leading, spacing: NativeAgentSpacing.md) {
                SimpleHelperDetails(helperID: helperID)
                FaceReadStatus(state: slot.select("state", as: HelperRunsFace.self) { $0?.state })
                let ids = slot.select("ids", as: HelperRunsFace.self) { $0?.runs.map(\.id) ?? [] }
                ForEach(ids, id: \.self) { id in
                    SimpleHelperRunRow(slot: slot, id: id) { place.openRun(id) }
                }
                SimpleThreadLines(slot: thread, place: spot, openRun: place.openRun)
                FaceReadStatus(state: thread.select("state", as: ContactThreadFace.self) { $0?.state })
                SimpleHelperPartialReply(thread: thread, speaker: name)
                SimpleThreadPending(slot: thread)
                if ids.isEmpty, slot.select("state", as: HelperRunsFace.self, { $0?.state }) == .ready,
                   thread.select("empty", as: ContactThreadFace.self, { $0?.lines.isEmpty }) == true,
                   thread.select("state", as: ContactThreadFace.self, { $0?.state }) == .ready {
                    Text("No runs recorded.").font(ShellType.label).foregroundStyle(ShellInk.quiet)
                }
            }.scrollTargetLayout().simpleRoomColumn().padding(.vertical, NativeAgentSpacing.md)
        }
        .environment(\.facePage, true)
        .scrollPosition(id: $place.line, anchor: .top)
        .roomTopChrome {
            if headed {
                SimpleThreadHeader(title: name, subtitle: thread.select("subtitle", as: ContactThreadFace.self) { $0?.subtitle } ?? "Helper") {
                    SimpleClockTile(size: NativeAgentShellLayout.avatarLargeSize)
                }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            composer
        }
        .pageSheet(item: $place.run) { run in
            SimpleHelperEntry(helperID: helperID, entry: run.id, openChat: openChat) {
                if place.run?.id == run.id { place.run = nil }
            }
        }
        .faceObservation(.key(.helperRuns(helperID)))
        .faceObservation(.key(.contactThread(contactID)))
    }

    private var composer: some View {
        let asksAgent = appModel.askedAboutHelpers.contains(helperID)
        let session = appModel.activeChatSessionId
        let agent = appModel.agentDisplayName
        return SimpleComposer(
            place: asksAgent ? "about:" + helperID : spot, destination: asksAgent ? session : spot,
            placeholder: asksAgent ? "Message \(agent) about \(name)" : "Message \(name)",
            stop: asksAgent ? appModel.shownStop(in: session) : appModel.contactStop(thread, in: spot),
            send: { submitted in
                if asksAgent {
                    appModel.sendComposer(submitted, holding: appModel.hands[session].reserve(), before: "About \(name): ", to: session)
                    openChat()
                } else { appModel.sendComposer(submitted, holding: nil, route: .contact(contactID)) }
            }
        ) {
            Picker("Who hears this", selection: Binding(get: { asksAgent }, set: {
                if $0 { appModel.askedAboutHelpers.insert(helperID) } else { appModel.askedAboutHelpers.remove(helperID) }
            })) {
                Text(name).tag(false)
                Text(agent).tag(true)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
        }
    }
}

struct SimpleHelperLine: View {
    let helperID: String
    @Environment(AppModel.self) private var appModel

    var body: some View {
        let subtitle = appModel.face.slot(.contactThread("bot:" + helperID)).select("subtitle", as: ContactThreadFace.self) { $0?.subtitle }
        SimpleThreadLine(title: HUDController.shared.title(of: .page), subtitle: subtitle) {
            SimpleClockTile(size: NativeAgentShellLayout.controlHeight)
        } trailing: { EmptyView() }
    }
}

private struct SimpleHelperRunRow: View {
    let slot: FaceSlot
    let id: String
    let open: () -> Void
    @State private var session = FacePageSession()

    var body: some View {
        if let row = slot.select("run." + id, as: HelperRunsFace.self, { $0?.runs.first { $0.id == id } }) {
            FaceView(face: PartFace(sections: [.init(id: "runs", style: .timeline, rows: [row])]),
                     door: ReadOnlyFaceDoor(open: { _ in open() }), session: session)
        }
    }
}

private struct SimpleHelperPartialReply: View {
    let thread: FaceSlot
    let speaker: String

    var body: some View {
        if let partial = thread.select("partial", as: ContactThreadFace.self, { $0?.partialReply }) {
            SimpleTranscriptEntry(speaker: speaker, text: partial, at: nil).equatable()
        }
    }
}

extension PartFace {
    var helperIndex: PartFace {
        var index = self
        let names = sections.compactMap { section -> PartFace.Row? in
            guard let id = UUID(uuidString: section.id), var row = section.rows.first, row.id == section.id else { return nil }
            row.open = "page:home/agent/bot:" + id.uuidString
            row.actions = nil
            return row
        }
        index.sections = names.isEmpty ? [] : [.init(id: "helpers", style: .list, rows: names)]
        index.sections += sections.filter { $0.id == "helpers-note" }
        return index
    }
}

private struct SimpleHelperDetails: View {
    @State private var activityTarget: WorkDetailTarget?
    let helperID: String
    @Environment(AppModel.self) private var appModel
    @State private var expanded = false
    @State private var session = FacePageSession()

    var body: some View {
        DisclosureGroup("Schedule, model and brief", isExpanded: $expanded) {
            if expanded {
                details.faceObservation(.key(.page("bots")))
            }
        }
        .font(ShellType.labelSemibold)
        .tint(NativeAgentShell.secondary)
        .workDetail($activityTarget)
    }

    @ViewBuilder private var details: some View {
        if let snapshot = appModel.face.slot(.page("bots")).value(as: PartFaceSnapshot.self) {
            if let face = snapshot.drawnFace,
               let controls = face.sections.first(where: { $0.id == helperID }),
               let brief = face.sections.first(where: { $0.id == helperID + "/brief" }) {
                let section = PartFace.Section(id: helperID, style: .list, rows: controls.rows.map { row in
                    guard row.id == helperID else { return row }
                    var schedule = row
                    schedule.title = "Schedule"
                    schedule.open = nil
                    return schedule
                })
                FaceView(face: PartFace(sections: [section, brief]),
                         door: appModel.pageDoor(page: "bots", open: { MacFaceLinks.open($0, appModel, card: $activityTarget) }),
                         session: session, reading: snapshot.pageRevision)
                    .environment(\.faceRowsPage, "bots")
                    .environment(\.faceRowNotes, appModel.rowNotes)
            } else {
                Text(snapshot.error?.message ?? "I can’t find this helper’s settings.")
                    .font(ShellType.label).foregroundStyle(ShellInk.quiet)
            }
        } else { ShellLoadingState(text: "Reading helpers…") }
    }
}

private struct SimpleHelperEntry: View {
    let helperID: String
    let entry: String
    let openChat: () -> Void
    let done: () -> Void
    @Environment(AppModel.self) private var appModel
    @State private var session = FacePageSession()

    var body: some View {
        PageSheetHost(title: "Helper run", onDone: done) {
            ScrollView {
                FaceItemView(item: helperID + "/" + DocumentSubject.helperRunItem(entry),
                             door: appModel.pageDoor(page: "bots", open: open), session: session)
                    .environment(\.facePage, true)
                    .padding(NativeAgentSpacing.lg)
            }
        }
    }

    private func open(_ link: String) {
        guard case .chat(let id)? = FaceLink(link) else { return }
        done()
        appModel.openConversation(id)
        openChat()
    }
}
