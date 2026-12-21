import Foundation
import SwiftUI
import NativeAgentShared
// Blueprint: | `SimpleSidebar.swift` | The agent's card, the places, and the folded Agents and Helpers lists in the layout's order, all on the place words' one left edge, the fold lines (and in the HUD their rows) on the shared row button (`.shellRow`); `SimplePlaces` is shared with the HUD presence dropdown, which peeks a place's page on hover and unfolds and folds Agents and Helpers on the glide (`HUDPlacesFold`) |

struct SimpleSidebar: View {
    @Binding var pane: SimpleShellView.Pane
    let shown: ShellRailRow
    let choose: (ShellSurface, [ShellRailRow]) -> Void
    let select: (ShellRailRow) -> Void
    @Environment(AppModel.self) private var appModel
    @Environment(\.quietOffscreenRead) private var quietOffscreenRead
    static let width: CGFloat = 280
    private var availableUpdateVersion: String? {
        appModel.face.slot(.settings).select("updates.availableVersion", as: SettingsFace.self) { $0?.updates?.source.availableVersion }
    }

    private var inChat: Bool { shown == .item(.chat) }
    private var selectedPlace: ShellSurface? { inChat && pane != .agent ? nil : shown.surface }

    var body: some View {
        List(selection: Binding<SimpleShellView.Pane?>(get: { inChat && pane != .agent ? pane : nil },
            set: { if let value = $0 { showInChat(value) } })) {
            SimpleAgentCard(selected: inChat && pane == .agent, chat: { showInChat(.agent) }, asks: !quietOffscreenRead)
                .selectionDisabled().padding(.bottom, NativeAgentSpacing.xl)
            SimplePlaces(selectedPlace: selectedPlace) { surface, pages in
                pane = .agent
                choose(surface, pages)
            }
            if let version = availableUpdateVersion {
                Button("Install version \(version)", systemImage: "arrow.down.circle") {
                    Task {
                        do { try await appModel.client.act(.requestUpdate(.showAvailableUpdate)).checkedAcknowledgement() }
                        catch { appModel.systemToasts.push(error: error.localizedDescription) }
                    }
                }
                .buttonStyle(.shellPlain).font(ShellType.labelMedium).selectionDisabled().listRowBackground(Color.clear)
            }
        }
        .listStyle(.sidebar)
        .scrollContentBackground(.hidden)
        .contentMargins(.top, NativeAgentSpacing.md, for: .scrollContent)
        .padding(.top, NativeAgentShellLayout.titleBarInset)
        .padding(.leading, NativeAgentShellLayout.railPlateInset)
        .frame(width: Self.width + NativeAgentShellLayout.railPlateInset)
        .frame(maxHeight: .infinity)
        .faceObservation(.key(.layout))
    }

    private func showInChat(_ next: SimpleShellView.Pane) {
        if next != .agent { FaceFollows.shared.endChoice() }
        pane = next
        if !inChat { select(.item(.chat)) }
    }
}

struct SimplePlaces: View {
    let selectedPlace: ShellSurface?
    let choose: (ShellSurface, [ShellRailRow]) -> Void
    var open: ((SimpleShellView.Pane) -> Void)?
    var peek: ((ShellSurface, [ShellRailRow]) -> Void)?
    @Environment(AppModel.self) private var appModel
    @Environment(\.layoutProfile) private var layoutProfile
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var selectionBar
    @State private var agentsOpen = false
    @State private var helpersOpen = false
    private var contacts: FaceSlot { appModel.face.slot(.contacts) }
    private var helpers: FaceSlot { appModel.face.slot(.helpers) }

    init(selectedPlace: ShellSurface?, open: ((SimpleShellView.Pane) -> Void)? = nil,
         peek: ((ShellSurface, [ShellRailRow]) -> Void)? = nil, choose: @escaping (ShellSurface, [ShellRailRow]) -> Void) {
        self.selectedPlace = selectedPlace
        self.open = open
        self.peek = peek
        self.choose = choose
    }

    var body: some View {
        if let layout = appModel.face.slot(.layout).select("availability", as: LayoutFace.self, { $0?.availability }) {
            SurfaceLayoutContent(layout) { availability in
                placeRows(ShellSurface.shown(availability, profile: layoutProfile).filter { $0.surface != .diagnostics })
                ForEach(availability.contentNames("home", profile: layoutProfile), id: \.self) { block in
                    if block == "people" { contactsList }
                    if block == "helpers" { helpersList }
                }
            }
        } else { ShellLoadingState(text: "Waiting on the layout…") }
    }

    private func placeRows(_ places: [ShellSurfacePages]) -> some View {
        VStack(spacing: NativeAgentSpacing.xs) {
            ForEach(places) { place in
                ShellPlaceRow(place: place, isSelected: place.surface == selectedPlace, barNamespace: selectionBar, simple: true) {
                    choose(place.surface, place.pages)
                }
                .onHover { inside in
                    if inside, let peek { peek(place.surface, place.pages) }
                }
            }
        }
        .animation(Animation.respecting(NativeAgentMotion.spring, reduceMotion: reduceMotion), value: selectedPlace)
        .listRowInsets(EdgeInsets())
        .listRowBackground(Color.clear)
        .selectionDisabled()
        .padding(.bottom, NativeAgentSpacing.md)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Places")
    }

    @ViewBuilder private var contactsList: some View {
        let state = contacts.select("state", as: ContactsFace.self) { $0?.state }
        let ids = contacts.select("ids", as: ContactsFace.self) { $0?.contacts.map(\.id) ?? [] }
        let needsYou = contacts.select("needsYou", as: ContactsFace.self) { $0?.contacts.contains(where: \.needsYou) == true }
        fold(SimpleFoldLine(title: "Agents", count: state == .ready ? ids.count : nil, needsYou: needsYou, isOpen: $agentsOpen)
            .onChange(of: agentsOpen) { _, open in
                guard open else { return }
                Task {
                    do { try await appModel.client.act(.refresh(.page("connectors"))).checkedAcknowledgement() }
                    catch { appModel.systemToasts.push(error: error.localizedDescription) }
                }
            }, isOpen: agentsOpen) {
            FaceReadStatus(state: state).placeEdge()
            if let open {
                ForEach(ids, id: \.self) { id in
                    Button { open(.contact(id)) } label: { SimpleContactSidebarRow(contacts: contacts, id: id).shellRowLabel(trailing: NativeAgentSpacing.xs) }
                        .buttonStyle(.shellRow)
                }
            } else {
                ForEach(ids, id: \.self) { id in
                    SimpleContactSidebarRow(contacts: contacts, id: id)
                        .placeEdge()
                        .tag(SimpleShellView.Pane.contact(id))
                }
            }
            if ids.isEmpty, state == .ready {
                Text("None connected yet.").font(ShellType.label).foregroundStyle(ShellInk.quiet).placeEdge()
            }
        }
    }

    @ViewBuilder private var helpersList: some View {
        let state = helpers.select("state", as: HelpersFace.self) { $0?.state }
        let ids = helpers.select("ids", as: HelpersFace.self) { $0?.rows.map(\.id) ?? [] }
        let needsYou = helpers.select("needsYou", as: HelpersFace.self) { $0?.needsYouIDs.isEmpty == false }
        fold(SimpleFoldLine(title: "Helpers", count: state == .ready ? ids.count : nil, needsYou: needsYou, isOpen: $helpersOpen),
             isOpen: helpersOpen) {
            FaceReadStatus(state: state).placeEdge()
            if let open {
                ForEach(ids, id: \.self) { id in
                    Button { open(.helper(id)) } label: { SimpleHelperSidebarRow(helpers: helpers, id: id).shellRowLabel(trailing: NativeAgentSpacing.xs) }
                        .buttonStyle(.shellRow)
                }
            } else {
                ForEach(ids, id: \.self) { id in
                    SimpleHelperSidebarRow(helpers: helpers, id: id)
                        .placeEdge()
                        .tag(SimpleShellView.Pane.helper(id))
                }
            }
            if ids.isEmpty, state == .ready {
                Text("None yet.").font(ShellType.label).foregroundStyle(ShellInk.quiet).placeEdge()
            }
        }
    }

    @ViewBuilder private func fold<Line: View, Rows: View>(_ line: Line, isOpen: Bool, @ViewBuilder rows: () -> Rows) -> some View {
        if open != nil {
            VStack(alignment: .leading, spacing: 0) {
                line
                HUDPlacesFold(open: isOpen, content: rows)
            }
        } else {
            line
            if isOpen { rows() }
        }
    }
}

private struct SimpleContactSidebarRow: View {
    let contacts: FaceSlot
    let id: String

    var body: some View {
        if let contact = contacts.select("contact." + id, as: ContactsFace.self, { $0?.contacts.first { $0.id == id } }) {
            HStack(spacing: NativeAgentSpacing.sm) {
                SimpleAvatar(contact: contact)
                VStack(alignment: .leading, spacing: NativeAgentSpacing.hair) {
                    Text(contact.label).font(ShellType.rail).foregroundStyle(ShellInk.text)
                    FaceReadStatus(state: contact.state).font(ShellType.caption)
                }
            }.frame(minHeight: NativeAgentShellLayout.railItemHeight)
        }
    }
}

private struct SimpleHelperSidebarRow: View {
    let helpers: FaceSlot
    let id: String

    var body: some View {
        if let helper = helpers.select("helper." + id, as: HelpersFace.self, { $0?.rows.first { $0.id == id } }) {
            let working = helpers.select("working." + id, as: HelpersFace.self) {
                $0?.runningIDs.contains(id) == true || $0?.waitingIDs.contains(id) == true
            }
            SimpleHelperRow(helper: helper, working: working)
        }
    }
}

private struct SimpleHelperRow: View {
    let helper: PartFace.Row
    let working: Bool
    @State private var session = FacePageSession()

    var body: some View {
        HStack(spacing: NativeAgentSpacing.sm) {
            SimpleClockTile(working: working)
            FaceView(face: PartFace(sections: [.init(id: "helper", rows: [helper])]), door: ReadOnlyFaceDoor(),
                session: session, retaining: false)
        }
        .frame(minHeight: NativeAgentShellLayout.railItemHeight)
    }
}

private struct SimpleFoldLine: View {
    let title: String
    let count: Int?
    let needsYou: Bool
    @Binding var isOpen: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let waiting = needsYou && !isOpen
        Button { isOpen.toggle() } label: {
            HStack(spacing: NativeAgentSpacing.xs) {
                Image(systemName: "chevron.right")
                    .font(ShellType.captionSemibold)
                    .rotationEffect(.degrees(isOpen ? 90 : 0))
                    .animation(Animation.respecting(NativeAgentMotion.quickCurve, reduceMotion: reduceMotion), value: isOpen)
                    .accessibilityHidden(true)
                Text(title).font(ShellType.labelSemibold)
                if let count {
                    Text("\(count)")
                        .font(ShellType.caption)
                        .monospacedDigit()
                }
                if waiting { NeedsYouDot() }
                Spacer(minLength: 0)
            }
            .shellRowLabel(trailing: NativeAgentSpacing.xs)
            .frame(minHeight: NativeAgentShellLayout.controlHeight)
        }
        .buttonStyle(.shellRow)
        .listRowInsets(EdgeInsets())
        .selectionDisabled()
        .accessibilityLabel(count.map { "\(title), \($0)" } ?? title)
        .accessibilityValue(isOpen ? "open" : waiting ? "closed, waiting for you" : "closed")
        .accessibilityIdentifier("simple.fold.\(title.lowercased())")
    }
}

private extension View {
    func placeEdge() -> some View {
        padding(.leading, NativeAgentShellLayout.railWordInset)
            .padding(.trailing, NativeAgentSpacing.xs)
            .listRowInsets(EdgeInsets())
    }
}
