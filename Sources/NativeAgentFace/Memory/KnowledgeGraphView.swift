import Foundation
import Combine
import SwiftUI
import NativeAgentShared
// Blueprint: | `KnowledgeGraphView.swift` | Shared graph collection and selected item demands, the entity open kept by the page's session; the map (`KGMapView`) is a page leaf filling the page, holding everything known while the kinds and time chosen only hide, and Find lights what it finds on it where the list leaves out the rest; the graph's list draws in the house look (`facePageKit`, its view filters local plain calls, so they are the house segments, switches and field) while an entity's own detail and the upkeep sheet draw as before |

struct KnowledgeGraphView: View {
    @State private var activityTarget: WorkDetailTarget?
    private static let clockNotifications = Publishers.MergeMany([
        NotificationCenter.default.publisher(for: .NSSystemClockDidChange),
        NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange),
        NotificationCenter.default.publisher(for: .NSCalendarDayChanged),
        NotificationCenter.default.publisher(for: NSLocale.currentLocaleDidChangeNotification)
    ])
    @Environment(AppModel.self) private var appModel
    @Environment(\.quietOffscreenRead) private var offscreen
    @Environment(\.sheetInPlace) private var inPlace
    @State private var review = false
    @State private var selectedKinds: Set<String> = []
    @State private var timeWindow = KGTimeWindow.all
    @State private var filterClock = Date()
    @AppStorage("knowledgeGraphViewMode") private var mode = KGViewMode.list.rawValue
    private var session: FacePageSession { appModel.pageSessions.page("knowledge") }
    private var snapshot: PartFaceSnapshot? { appModel.face.slot(.page("knowledge")).value(as: PartFaceSnapshot.self) }
    private var graph: KnowledgeGraphFace? { appModel.face.slot(.knowledgeGraph).value(as: KnowledgeGraphFace.self) }
    private var entities: [FaceGraphEntity] { graph?.entities ?? [] }
    private func selectionRows(for visibleEntities: [FaceGraphEntity]) -> [PartFace.Row] {
        visibleEntities.map { .init(id: $0.id, title: $0.name, open: "page:knowledge/entity:" + $0.id) }
    }
    private func visible(_ entities: [FaceGraphEntity]) -> [FaceGraphEntity] {
        let cutoff = timeWindow.cutoff(at: filterClock)
        return entities.filter { entity in
            (selectedKinds.isEmpty || selectedKinds.contains(entity.kind)) &&
                (timeWindow == .all || cutoff.map { boundary in entity.lastSeen.map { $0 >= boundary } == true } == true) &&
                (draws || matches(entity))
        }
    }
    private var draws: Bool { mode == KGViewMode.graph.rawValue }
    private func matches(_ entity: FaceGraphEntity) -> Bool {
        session.matchesFilter(.init(id: entity.id, title: entity.name, detail: entity.kind.capitalized))
    }
    private var filterExpiry: Date? {
        guard let days = timeWindow.days else { return nil }
        let calendar = Calendar.current, now = filterClock
        return entities.lazy.compactMap(\.lastSeen).compactMap { calendar.date(byAdding: .day, value: days, to: $0) }
            .filter { $0 > now }.min()
    }

    var body: some View {
        let graph = self.graph, deadline = filterExpiry
        let visibleEntities = visible(graph?.entities ?? [])
        let readID = ApplicationLifetime.shared.navigationReadID
        let face = snapshot.flatMap { presentation($0, visibleCount: visibleEntities.count) }
        let ids = Set(visibleEntities.map(\.id))
        FaceSelectionView(snapshot: face == nil ? snapshot : nil, drawn: face, title: "Knowledge graph", header: true, session: session,
            door: door, page: "knowledge", leaf: { leaf($0, graph: graph, visibleEntities: visibleEntities) },
            selectionRows: selectionRows(for: visibleEntities), rowFilter: { ids.contains($0.id) },
            frame: FacePageFrame(lead: snapshot == nil ? AnyView(FaceReadStatus(state: .waiting(on: "my knowledge graph"))) : nil,
                                 strip: { AnyView($0.pageColumn()) }, scroll: { AnyView($0.pageRoom()) }, content: { AnyView($0.pageColumn()) })) { item, _ in
            let entity = "entity:" + item
            return AnyView(FaceItemView(item: entity, revision: face?.sections.first(where: { $0.id == "entities" })?.revision,
                door: appModel.pageDoor(page: "knowledge/" + entity, open: open),
                reader: appModel.pageDoor(page: "knowledge", open: open),
                session: appModel.pageSessions.page("knowledge/" + entity), observation: readID, frame: FacePageFrame()) { failure in
                    reportLanding(item: entity, readID: readID, failure: failure)
                }
                .onDisappear { if !offscreen { ApplicationLifetime.shared.detailRemoved(page: "knowledge", item: entity) } }
                .environment(\.facePageKit, false))
        }
        .environment(\.facePageKit, true)
        .faceObservation(.key(.page("knowledge")))
        .faceObservation(.key(.knowledgeGraph))
        .onChange(of: appModel.pendingPageItem, initial: true) { _, next in
            guard !offscreen, let next, next.page == "knowledge", let item = next.item else { return }
            appModel.pendingPageItem = nil
            if item == "upkeep" { review = true } else { review = false; session.open = item }
        }
        .background {
            if !review, session.open == nil {
                Color.clear.onChange(of: readID, initial: true) { _, id in
                    reportLanding(item: nil, readID: id, failure: nil)
                }
                .onDisappear { if !offscreen { ApplicationLifetime.shared.detailRemoved(page: "knowledge", item: nil) } }
            }
        }
        .workDetail($activityTarget)
        .pageSheet(isPresented: $review) {
            PageSheetHost(title: "Graph upkeep", onDone: { review = false }) {
                FaceItemView(item: "upkeep", door: appModel.pageDoor(page: "knowledge/upkeep", open: open),
                    reader: appModel.pageDoor(page: "knowledge", open: open), session: appModel.pageSessions.page("knowledge/upkeep"),
                    observation: readID) { failure in
                        reportLanding(item: "upkeep", readID: readID, failure: failure)
                    }
                    .padding(NativeAgentSpacing.lg)
                    .scrollsInPlace()
                    .onDisappear { if !offscreen { ApplicationLifetime.shared.detailRemoved(page: "knowledge", item: "upkeep") } }
            }
        }
        .onChange(of: timeWindow) { _, next in if next != .all { filterClock = Date() } }
        .onChange(of: entities) { _, _ in if timeWindow != .all { filterClock = Date() } }
        .onReceive(Self.clockNotifications) { _ in if timeWindow != .all { filterClock = Date() } }
        .task(id: deadline) {
            guard let deadline else { return }
            do { try await Task.sleep(for: .seconds(max(0, deadline.timeIntervalSinceNow))) }
            catch { return }
            guard !Task.isCancelled else { return }
            filterClock = Date()
        }
        .navigationTitle("Knowledge graph")
    }

    private func reportLanding(item: String?, readID: UUID?, failure: String?) {
        guard !offscreen, appModel.pendingPageItem == nil else { return }
        ApplicationLifetime.shared.detailApplied(parent: "memories", page: "knowledge", item: item, readID: readID, failure: failure)
    }

    private func presentation(_ snapshot: PartFaceSnapshot, visibleCount: Int) -> PartFace? {
        guard var face = snapshot.drawnFace else { return nil }
        guard KGViewMode(rawValue: mode) != nil else {
            return PartFace(title: face.title, sections: [filters, .init(id: "drawing-unavailable", style: .note,
                rows: [.init(id: "drawing-unavailable", title: "The saved drawing choice is unavailable. Choose List or Graph.", tone: .failed)])])
        }
        face.sections = face.sections.map { section in
            guard section.id == "entities" else { return section }
            var drawn = section
            if draws {
                drawn.block = .init(kind: "leaf", key: "graph-canvas", leaf: "graph", ref: "knowledge",
                                    alt: "Knowledge graph canvas with \(visibleCount) entities")
            }
            return drawn
        }
        face.sections = [filters] + face.sections + (snapshot.levers ?? [])
        if timeWindow != .all, entities.contains(where: { $0.lastSeen == nil }) {
            face.sections.insert(.init(id: "recency", style: .note, rows: [.init(id: "unknown", title:
                "Entities without a last-seen timestamp are outside this time filter. Choose All time to include them.", tone: .quiet)]), at: 1)
        }
        if timeWindow != .all, timeWindow.cutoff(at: filterClock) == nil {
            face.sections.insert(.init(id: "calendar-unavailable", style: .note, rows: [.init(id: "calendar-unavailable",
                title: "The calendar could not determine this time window. Choose All time to see every entity.", tone: .failed)]), at: 1)
        }
        return face
    }

    private var filters: PartFace.Section {
        let kinds = KnowledgeGraphFilterCatalog.selectableKinds.map { kind in
            PartFace.Row(id: "kind:" + kind, title: kind.capitalized, control: .toggle(selectedKinds.contains(kind),
                call: Self.local("graph.filter.kind", ["kind": .string(kind)])))
        }
        return .init(id: "filters", title: "View", style: .list, rows: [
            .init(id: "drawing", title: "Drawing", control: .choice(KGViewMode.allCases.map { .init(id: $0.rawValue, label: $0.rawValue) },
                selected: mode, call: Self.local("graph.drawing"))),
            .init(id: "time", title: "Time", control: .choice(KGTimeWindow.allCases.map { .init(id: $0.rawValue, label: $0.rawValue) },
                selected: timeWindow.rawValue, call: Self.local("graph.filter.time"))),
            .init(id: "kinds", title: selectedKinds.isEmpty ? "All kinds" : "Selected kinds", rows: kinds)
        ], tools: true)
    }

    private static func local(_ action: String, _ args: [String: PartFace.Value] = [:]) -> PartFace.Call {
        var call = PartFace.Call(action, args)
        call.plain = true
        return call
    }

    private var door: ClosureFaceDoor {
        let base = appModel.pageDoor(page: "knowledge", open: open)
        return ClosureFaceDoor(open: open, read: { try await base.read($0) }, pageRead: { try await base.readFace($0) },
            releaseFace: { await base.releaseFace($0) }, scope: { base.scoped(to: $0) }, hand: base.hand, perform: { submission in
            switch submission.expectedCall.action {
            case "graph.drawing":
                guard let value = submission.value, KGViewMode(rawValue: value) != nil else { return invalidFilter() }
                if mode != value { mode = value }
            case "graph.filter.time":
                guard let value = submission.value, let window = KGTimeWindow(rawValue: value) else { return invalidFilter() }
                timeWindow = window
            case "graph.filter.kind":
                guard case .string(let kind)? = submission.expectedCall.args["kind"],
                      KnowledgeGraphFilterCatalog.selectableKinds.contains(kind), let value = submission.value,
                      value == "on" || value == "off" else { return invalidFilter() }
                if value == "on" { selectedKinds.insert(kind) } else { selectedKinds.remove(kind) }
            default: return await base.act(submission)
            }
            return FaceActOutcome(effects: .none, accepted: true)
        })
    }

    private func invalidFilter() -> FaceActOutcome {
        .interrupted(WireFailure(code: "graph_filter_invalid", message: "The selected graph filter is unavailable.", cause: nil, effects: .none))
    }

    private func leaf(_ block: PartFace.Block, graph: KnowledgeGraphFace?, visibleEntities: [FaceGraphEntity]) -> AnyView {
        guard block.leaf == "graph", block.ref == "knowledge" else {
            return AnyView(Text(block.alt ?? PartFace.Block.updateNote).font(ShellType.label).foregroundStyle(ShellInk.quiet))
        }
        guard let graph else { return AnyView(FaceReadStatus(state: .waiting(on: "my knowledge graph"))) }
        switch graph.state {
        case .waiting(let owner):
            return AnyView(FaceReadStatus(state: .waiting(on: owner)))
        case .unavailable(let failure):
            return AnyView(NativeEmptyState(title: "I can't read my knowledge graph", detail: failure.localizedDescription))
        case .ready:
            if timeWindow != .all, timeWindow.cutoff(at: filterClock) == nil { return AnyView(EmptyView()) }
            if visibleEntities.isEmpty, graph.entities.isEmpty || graph.entities.contains(where: KGMap.hasUsableID) {
                if graph.entities.isEmpty {
                    return AnyView(NativeEmptyState(title: "Nothing in my graph yet",
                        detail: "As we talk, I add the people, projects and places I learn about here."))
                }
                return AnyView(NativeEmptyState(title: "Nothing I know matches these filters",
                    detail: "Turn off a kind or choose All time to see more."))
            }
            let map = KGMapView(source: .init(entities: graph.entities, edges: graph.edges), shown: Set(visibleEntities.map(\.id)),
                                found: session.finds ? Set(visibleEntities.filter(matches).map(\.id)) : nil,
                                selectedID: Binding(get: { session.open }, set: { session.open = $0 }))
            if inPlace != nil { return AnyView(map.frame(idealHeight: 360)) }
            return AnyView(map.containerRelativeFrame(.vertical) { room, _ in max(360, room - NativeAgentSpacing.section) })
        }
    }

    private func open(_ link: String) {
        if case .page("knowledge", let item?)? = FaceLink(link) {
            if item == "upkeep" { review = true; return }
            if item.hasPrefix("entity:") { session.open = String(item.dropFirst("entity:".count)); return }
        }
        Task {
            do {
                _ = try await MacFaceLinks.follow(link, appModel: appModel) { activityTarget = WorkDetailTarget(reference: $0) }
            } catch { appModel.systemToasts.push(error: error.localizedDescription) }
        }
    }
}
