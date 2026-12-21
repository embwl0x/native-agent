import AppKit
import Combine
import NativeAgentShared
import SwiftUI

// Blueprint: | `NativeSearchField.swift` | `NativeSearchField`: NSSearchField bridge at the label role, following the Mac's text size, that publishes text edits and is turned off while its view is disabled |

struct NativeSearchField: View {
    @Binding var text: String
    var prompt: String
    var identifier: String
    var accessibilityLabel: String
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.isEnabled) private var isEnabled
    @State private var textScale = BoardGeometry.macTextScale

    init(text: Binding<String>, prompt: String, identifier: String, accessibilityLabel: String) {
        _text = text
        self.prompt = prompt
        self.identifier = identifier
        self.accessibilityLabel = accessibilityLabel
    }

    var body: some View {
        SearchFieldBridge(text: $text, prompt: prompt, identifier: identifier, accessibilityLabel: accessibilityLabel, textScale: textScale,
                          enabled: isEnabled)
            .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.AccessibilityDisplayOptionsDidChangeMessage.name)) { _ in
                textScale = BoardGeometry.macTextScale
            }
            .onChange(of: dynamicTypeSize, initial: true) { _, _ in textScale = BoardGeometry.macTextScale }
    }
}

private struct SearchFieldBridge: NSViewRepresentable {
    @Binding var text: String
    let prompt: String
    let identifier: String
    let accessibilityLabel: String
    let textScale: CGFloat
    let enabled: Bool

    func makeNSView(context: Context) -> NSSearchField {
        let field = NSSearchField()
        field.placeholderString = prompt
        field.delegate = context.coordinator
        field.sendsSearchStringImmediately = true
        field.setAccessibilityIdentifier(identifier)
        field.setAccessibilityLabel(accessibilityLabel)
        field.stringValue = text
        field.font = font
        field.isEnabled = enabled
        return field
    }

    func updateNSView(_ field: NSSearchField, context: Context) {
        context.coordinator.text = $text
        if field.stringValue != text { field.stringValue = text }
        field.placeholderString = prompt
        if field.font != font { field.font = font }
        if field.isEnabled != enabled { field.isEnabled = enabled }
    }

    private var font: NSFont {
        TranscriptLook.Mac.font(ShellType.labelSize, scale: textScale)
    }

    func makeCoordinator() -> SearchEdits { SearchEdits(text: $text) }

    final class SearchEdits: NSObject, NSSearchFieldDelegate {
        var text: Binding<String>
        init(text: Binding<String>) { self.text = text }

        func controlTextDidChange(_ note: Notification) {
            guard let field = note.object as? NSSearchField else { return }
            text.wrappedValue = field.stringValue
        }
    }
}
