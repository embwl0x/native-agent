import Foundation
import NativeAgentShared
import SwiftUI
// Blueprint: | `FacePreference.swift` | One preference read or set by a view, and what its switch says when it cannot be read or saved |

protocol FacePreferenceScalar: Equatable, Sendable {
    static func read(_ value: PartFace.Value) -> Self?
    var faceValue: PartFace.Value { get }
}

extension Bool: FacePreferenceScalar {
    static func read(_ value: PartFace.Value) -> Bool? { if case .bool(let value) = value { value } else { nil } }
    var faceValue: PartFace.Value { .bool(self) }
}
extension String: FacePreferenceScalar {
    static func read(_ value: PartFace.Value) -> String? { value.stringValue }
    var faceValue: PartFace.Value { .string(self) }
}
extension Double: FacePreferenceScalar {
    static func read(_ value: PartFace.Value) -> Double? { value.doubleValue }
    var faceValue: PartFace.Value { .double(self) }
}

@propertyWrapper
@MainActor
struct FacePreference<Value: FacePreferenceScalar>: DynamicProperty {
    @Environment(AppModel.self) private var appModel
    private let key: String
    private let declaredDefault: Value
    init(wrappedValue: Value, _ key: String) { declaredDefault = wrappedValue; self.key = key }

    var wrappedValue: Value {
        get {
            appModel.facePreference(key, as: Value.self) ?? declaredDefault
        }
        nonmutating set {
            appModel.setFacePreference(newValue.faceValue, for: key)
        }
    }
    var projectedValue: Binding<Value> { Binding(get: { wrappedValue }, set: { wrappedValue = $0 }) }
}

private struct FacePreferenceAvailability: Equatable {
    let isReady: Bool
    let hasValues: Bool
    let issues: [String: String]
}

struct FacePreferences<Content: View>: View {
    @Environment(AppModel.self) private var appModel
    let keys: [String]
    @ViewBuilder let content: () -> Content

    var body: some View {
        let status = appModel.face.slot(.settings).select("preference.availability:" + keys.sorted().joined(separator: ","), as: SettingsFace.self) { value in
            FacePreferenceAvailability(isReady: value?.hasReadPreferences == true,
                                       hasValues: keys.allSatisfy { key in value?.preferences[key] != nil },
                                       issues: value?.preferenceIssues.filter { keys.contains($0.key) } ?? [:])
        }
        if status.isReady {
            if status.hasValues, status.issues.isEmpty { content() }
            else {
                VStack(alignment: .leading, spacing: NativeAgentSpacing.sm) {
                    ForEach(status.issues.keys.sorted(), id: \.self) { key in
                        Text(status.issues[key] ?? "").font(ShellType.label).foregroundStyle(NativeAgentShell.trouble)
                        Button("Use default") { appModel.setFacePreference(.null, for: key) }
                            .font(ShellType.label)
                            .buttonStyle(.shellPlain)
                    }
                }
            }
        }
    }
}

struct FacePreferenceIssue: View {
    @Environment(AppModel.self) private var appModel
    let key: String

    var body: some View {
        if let issue = appModel.preferenceIssue(key) {
            HStack(spacing: NativeAgentSpacing.sm) {
                Text(issue).foregroundStyle(NativeAgentShell.trouble).lineLimit(2).help(issue)
                if appModel.lookEdits[key]?.issue != nil {
                    Button("Try again") { appModel.retryPreference(key) }.buttonStyle(.shellPlain)
                    Button("Put back") { appModel.putBackPreference(key) }.buttonStyle(.shellPlain)
                }
            }
            .font(ShellType.label)
            .accessibilityElement(children: .contain)
        }
    }
}
