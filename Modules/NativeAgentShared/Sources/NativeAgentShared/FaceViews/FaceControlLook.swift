import SwiftUI
// Blueprint: | `FaceControlLook.swift` | The look of a face's own controls: on a page drawn in the house hand (`facePageKit`, the Mac only) a typed field on the hover wash with a grid-ink rim and a rail-ink focus ring, a switch in the primary ink (solid with its knob cut through when on, hollow with a rim and a lit knob when off, so on and off part without colour; spoken and worked as the system's switch), a required choice of four or fewer flat options (on a row whose call stays put, `faceStaysPut`, the system's segments instead, so a press sends exactly the system's one call) as words on a quiet track with the chosen one on the rail ink (3:1 or more on the track, raised under Increase Contrast) and its word cut through, one keyboard stop whose arrows move the choice the way the track reads (the first arrow on an unset choice picks the near or far end) and a tap on the chosen one sends nothing, the chip menu instead where the track is wider than its room only for a plain local choice (`narrows`: its call is plain, so a person-owned choice or one with authority keeps its segments), and any longer or nested choice the face's chip menu; elsewhere the system's field, switch, segments and menu as before, the phone's switch on the door's `on` track ink when on rather than the inherited tint |

struct FaceFieldLook: ViewModifier {
    @Environment(\.facePageKit) private var pageKit
    @FocusState private var typing: Bool

    func body(content: Content) -> some View {
        #if os(macOS)
        if pageKit {
            content
                .textFieldStyle(.plain)
                .focused($typing)
                .padding(.horizontal, NativeAgentSpacing.sm)
                .padding(.vertical, NativeAgentSpacing.xs)
                .modifier(FaceFieldSurface(focused: typing))
        } else {
            content.textFieldStyle(.roundedBorder)
        }
        #else
        content.textFieldStyle(.roundedBorder)
        #endif
    }
}

struct FaceFieldSurface: ViewModifier {
    let focused: Bool
    @Environment(\.faceStyle) private var style
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: NativeAgentRadius.control, style: .continuous)
        let ink = FaceInk(style, quiet: nil, contrast: contrast)
        content
            .background { shape.fill(style.elevation) }
            .overlay {
                shape.strokeBorder(focused ? ink.rail : ink.grid, lineWidth: focused ? FaceInk.stroke : FaceInk.rule)
                    .allowsHitTesting(false)
            }
            .contentShape(shape)
    }
}

struct FaceToggleInput: View {
    let label: String
    let value: Binding<Bool>
    @Environment(\.facePageKit) private var pageKit
    @Environment(\.faceStyle) private var style

    var body: some View {
        #if os(macOS)
        if pageKit {
            Toggle(label, isOn: value).labelsHidden().toggleStyle(FaceSwitchStyle())
        } else {
            Toggle(label, isOn: value).labelsHidden().toggleStyle(.switch).tint(FaceSwitchTint.on)
        }
        #else
        Toggle(label, isOn: value).labelsHidden().toggleStyle(.switch).tint(style.inks.on)
        #endif
    }
}

struct FaceSwitchStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        FaceSwitch(configuration: configuration)
    }
}

private struct FaceSwitch: View {
    let configuration: ToggleStyleConfiguration
    @Environment(\.faceStyle) private var style
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.controlSize) private var controlSize
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovering = false

    private var height: CGFloat { controlSize == .small || controlSize == .mini ? NativeAgentSpacing.md : NativeAgentSpacing.lg }

    var body: some View {
        let on = configuration.isOn
        let ink = FaceInk(style, quiet: nil, contrast: contrast)
        Button { configuration.isOn.toggle() } label: {
            ZStack(alignment: on ? .trailing : .leading) {
                Capsule(style: .continuous).fill(on ? Color.primary : hovering && isEnabled ? ink.track : ink.grid)
                Capsule(style: .continuous).strokeBorder(on ? Color.clear : ink.rule, lineWidth: FaceInk.rule)
                Circle().fill(on ? Color.primary : ink.rail).padding(FaceInk.stroke)
                    .frame(width: height, height: height)
                    .blendMode(on ? .destinationOut : .normal)
            }
            .compositingGroup()
            .frame(width: height * 2, height: height)
            .contentShape(Capsule(style: .continuous))
            .animation(Animation.respecting(.snappy, reduceMotion: reduceMotion), value: on)
        }
        .buttonStyle(.plain)
        .opacity(isEnabled ? 1 : 0.45)
        .onHover { hovering = $0 }
        .accessibilityRepresentation {
            Toggle(isOn: configuration.$isOn) { configuration.label }.toggleStyle(.switch)
        }
    }
}

struct FaceChoiceInput: View {
    let label: String
    let options: [PartFace.Control.Option]
    let value: Binding<String>
    let allowsEmpty: Bool
    var narrows = false
    @Environment(\.facePageKit) private var pageKit
    @Environment(\.faceStaysPut) private var staysPut

    private var nested: Bool { options.contains(where: { ($0.path?.count ?? 0) > 1 }) }
    private var segments: Bool { !allowsEmpty && !nested && options.count <= 4 }

    var body: some View {
        #if os(macOS)
        if pageKit, !segments { chipMenu }
        else if pageKit, !staysPut, narrows {
            ViewThatFits(in: .horizontal) {
                FaceSegments(label: label, options: options, value: value)
                chipMenu
            }
        }
        else if pageKit, !staysPut { FaceSegments(label: label, options: options, value: value) }
        else { system }
        #else
        system
        #endif
    }

    private var selectedLabel: String { options.first { $0.id == value.wrappedValue }?.label ?? "Choose…" }

    private var chipMenu: some View {
        Menu {
            if allowsEmpty { Button("Choose…") { value.wrappedValue = "" } }
            FaceChoiceMenu(options: options, depth: 0, value: value)
        } label: {
            HStack(spacing: NativeAgentSpacing.xs) {
                Text(selectedLabel).lineLimit(1).truncationMode(.tail)
                Image(systemName: "chevron.up.chevron.down").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
        }
        .menuStyle(.button).buttonStyle(FaceActionButtonStyle(fill: nil)).menuIndicator(.hidden)
        .accessibilityLabel(label)
        .accessibilityValue(selectedLabel)
    }

    @ViewBuilder private var system: some View {
        #if os(macOS)
        let usesMenu = true
        #else
        let usesMenu = nested
        #endif
        if segments {
            Picker(label, selection: value) {
                ForEach(options) { Text($0.label).tag($0.id) }
            }.labelsHidden().pickerStyle(.segmented).fixedSize()
        } else if usesMenu {
            Menu {
                if allowsEmpty { Button("Choose…") { value.wrappedValue = "" } }
                FaceChoiceMenu(options: options, depth: 0, value: value)
            } label: {
                Text(selectedLabel).lineLimit(1).truncationMode(.tail)
            }
            .accessibilityLabel(label)
            .accessibilityValue(selectedLabel)
        } else {
            Picker(label, selection: value) {
                if allowsEmpty { Text("Choose…").tag("") }
                ForEach(options) { Text($0.label).tag($0.id) }
            }.labelsHidden().pickerStyle(.menu)
        }
    }
}

private struct FaceSegments: View {
    let label: String
    let options: [PartFace.Control.Option]
    let value: Binding<String>
    @Environment(\.faceStyle) private var style
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.layoutDirection) private var direction
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: NativeAgentRadius.control, style: .continuous) }

    var body: some View {
        let ink = FaceInk(style, quiet: nil, contrast: contrast)
        HStack(spacing: FaceInk.stroke) {
            ForEach(options) { option in
                let chosen = option.id == value.wrappedValue
                Text(option.label)
                    .font(.callout)
                    .lineLimit(1)
                    .foregroundStyle(chosen ? AnyShapeStyle(Color.primary) : AnyShapeStyle(.secondary))
                    .blendMode(chosen ? .destinationOut : .normal)
                    .padding(.horizontal, NativeAgentSpacing.sm)
                    .padding(.vertical, NativeAgentSpacing.xs)
                    .background { if chosen { shape.fill(ink.rail) } }
                    .contentShape(Rectangle())
                    .onTapGesture { if isEnabled, !chosen { value.wrappedValue = option.id } }
            }
        }
        .compositingGroup()
        .padding(FaceInk.stroke)
        .background { shape.fill(style.elevation) }
        .overlay { shape.strokeBorder(ink.grid, lineWidth: FaceInk.rule).allowsHitTesting(false) }
        .fixedSize()
        .opacity(isEnabled ? 1 : 0.45)
        .animation(Animation.respecting(.snappy, reduceMotion: reduceMotion), value: value.wrappedValue)
        .focusable()
        .onKeyPress(keys: [.leftArrow, .rightArrow]) { press in
            step((press.key == .rightArrow) == (direction == .leftToRight) ? 1 : -1)
        }
        .accessibilityRepresentation {
            Picker(label, selection: value) {
                ForEach(options) { Text($0.label).tag($0.id) }
            }.pickerStyle(.segmented)
        }
    }

    private func step(_ offset: Int) -> KeyPress.Result {
        guard isEnabled, !options.isEmpty else { return .ignored }
        guard let index = options.firstIndex(where: { $0.id == value.wrappedValue }) else {
            value.wrappedValue = (offset > 0 ? options.first : options.last)?.id ?? value.wrappedValue
            return .handled
        }
        let next = index + offset
        if options.indices.contains(next) { value.wrappedValue = options[next].id }
        return .handled
    }
}
