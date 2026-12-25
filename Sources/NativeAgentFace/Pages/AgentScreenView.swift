import SwiftUI
import Foundation
import NativeAgentShared

// Blueprint: | `AgentScreenView.swift` | Home, a page like any other over a read-only door, and room slots with live navigation; the rooms column in the rail's words and bar, one focus stop whose up and down arrows choose the room and scroll it into view |

struct AgentScreenView: View {

    @Environment(AppModel.self) private var appModel
    @Environment(\.quietOffscreenRead) private var quietOffscreenRead
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Binding var room: String
    @State private var activityTarget: ActivityTarget?
    @Namespace private var roomBar
    @FocusState private var roomsFocused: Bool

    private static let homeWidth: CGFloat = 1040
    private static let roomsWidth: CGFloat = 200

    private struct ActivityTarget: Identifiable {
        let reference: WorkOverviewReference
        var id: String { reference.kind.rawValue + ":" + reference.id }
    }

    var body: some View {
        let scope = appModel.activeChatSessionId
        SurfaceLayoutContent(appModel.shellLayout) { layout in
        ShellFrame {
            rooms(ShellAgentRooms.names(layout))
        } detail: {
            Group {
                if room == "home" {
                    home
                } else {
                    ScrollView {
                        let pane = appModel.face.slot(.agentScreen(room: room, scope: scope)).value(as: AgentScreenFace.self)
                        VStack(alignment: .leading, spacing: NativeAgentSpacing.md) {
                            FaceReadStatus(state: pane?.state)
                            if let text = pane?.text {
                                Text(text)
                                    .font(ShellType.mono)
                                    .foregroundStyle(ShellInk.text)
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .topLeading)
                                    .padding(AliveMetrics.rowInsetH)
                                    .macContentCard()
                            }
                        }
                        .padding(.horizontal, AliveMetrics.rowInsetH)
                        .padding(.top, NativeAgentSpacing.md)
                        .padding(.bottom, AliveMetrics.rowInsetH)
                        .frame(maxWidth: Self.homeWidth, alignment: .topLeading)
                        .frame(maxWidth: .infinity, alignment: .top)
                    }
                }
            }
            .scrollEdgeEffectStyle(quietOffscreenRead ? nil : .soft, for: .top)
            .padding(.top, NativeAgentShellLayout.titleBarInset)
        }
        .modifier(FaceObservation(demand: room == "home" ? .key(.page("home")) : .agentScreen(room: room, scope: scope)))
        .sheet(item: $activityTarget) { target in
            MacWorkOverviewDetail(reference: target.reference) { activityTarget = nil }
        }
        .onDisappear { room = "home" }
        }
    }

    private func rooms(_ names: [String]) -> some View {
        ScrollViewReader { reader in
            ScrollView {
                VStack(spacing: NativeAgentSpacing.xs) {
                    ForEach(names, id: \.self) { name in
                        AgentRoomRow(title: name.prefix(1).uppercased() + name.dropFirst(), isSelected: name == room,
                                     showsFocus: roomsFocused && name == room, barNamespace: roomBar) {
                            room = name
                            roomsFocused = true
                        }
                        .id(name)
                        .accessibilityIdentifier("agent.room." + name)
                    }
                }
                .animation(Animation.respecting(NativeAgentMotion.standard, reduceMotion: reduceMotion), value: room)
            }
            .onChange(of: room) { _, next in
                withAnimation(Animation.respecting(NativeAgentMotion.scrollJump, reduceMotion: reduceMotion)) { reader.scrollTo(next) }
            }
        }
        .scrollIndicators(.never)
        .contentMargins(.top, NativeAgentSpacing.md, for: .scrollContent)
        .focusable()
        .focused($roomsFocused)
        .focusEffectDisabled()
        .onKeyPress(keys: [.upArrow, .downArrow]) { press in
            guard !names.isEmpty else { return .ignored }
            guard let index = names.firstIndex(of: room) else {
                room = names[0]
                return .handled
            }
            let next = press.key == .upArrow ? index - 1 : index + 1
            if names.indices.contains(next) { room = names[next] }
            return .handled
        }
        .padding(.top, NativeAgentShellLayout.titleBarInset)
        .frame(width: Self.roomsWidth)
        .padding(.leading, NativeAgentShellLayout.railPlateInset)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Rooms")
    }

    private var home: some View {
        let snapshot = appModel.face.slot(.page("home")).value(as: PartFaceSnapshot.self)
        return FaceView(snapshot: snapshot, drawn: snapshot?.drawnFace, title: "Home", header: true, door: homeDoor, session: session,
                        leaf: { FacePageView.leaf($0) },
                        frame: FacePageFrame(lead: snapshot == nil ? AnyView(FaceReadStatus(state: .waiting(on: "Home"))) : nil,
                                             strip: { AnyView(homeColumn($0)) }, content: { AnyView(homeColumn($0)) }))
    }

    private func homeColumn(_ content: AnyView) -> some View {
        content
            .padding(.horizontal, AliveMetrics.rowInsetH)
            .padding(.vertical, NativeAgentSpacing.md)
            .frame(maxWidth: Self.homeWidth, alignment: .topLeading)
            .frame(maxWidth: .infinity, alignment: .top)
    }

    private var session: FacePageSession { appModel.pageSessions.page("home") }
    private var homeDoor: any FaceDoor {
        if quietOffscreenRead { return ReadOnlyFaceDoor() }
        return ReadOnlyFaceDoor(open: open)
    }

    private func open(_ link: String) {
        let touched = session.takeTouched()
        Task {
            do {
                _ = try await MacFaceLinks.follow(link, appModel: appModel, here: { page, item in
                    guard page == "home", let item else { return false }
                    room = item
                    return true
                }) { activityTarget = ActivityTarget(reference: $0) }
            } catch { session.refuse(touched, error) }
        }
    }
}

enum ShellAgentRooms {
    static func names(_ layout: SurfaceLayoutAvailability) -> [String] {
        var names = ["home"]
        for name in (layout.contentNames("places", profile: SimpleViewMode.agent)
                     + ["people", "helpers", "mac", "conversations", "windows", "arrivals", "work"]).map(AppDoorNames.resolve)
            where !names.contains(name) { names.append(name) }
        return names
    }
}

private struct AgentRoomRow: View {
    let title: String
    let isSelected: Bool
    let showsFocus: Bool
    let barNamespace: Namespace.ID
    let onSelect: () -> Void
    @State private var hovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: onSelect) {
            Text(title)
                .font(ShellType.rail)
                .foregroundStyle(isSelected || hovering ? ShellInk.text : ShellInk.quiet)
                .animation(Animation.respecting(NativeAgentMotion.quick, reduceMotion: reduceMotion), value: [isSelected, hovering])
                .lineLimit(1)
                .shellRowLabel()
                .frame(minHeight: NativeAgentShellLayout.railItemHeight)
                .overlay(alignment: .leading) {
                    if reduceMotion {
                        ShellRailBar().opacity(isSelected ? 1 : 0).animation(NativeAgentMotion.crossfade, value: isSelected)
                    } else if isSelected {
                        ShellRailBar().matchedGeometryEffect(id: "agent.rooms.bar", in: barNamespace)
                    }
                }
                .overlay { if showsFocus { ShellRailFocusRing() } }
        }
        .buttonStyle(.shellRow)
        .onHover { hovering = $0 }
        .onDisappear { hovering = false }
        .help(title)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }
}
