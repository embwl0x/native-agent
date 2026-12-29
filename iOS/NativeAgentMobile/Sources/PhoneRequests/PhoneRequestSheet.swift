import NativeAgentShared
import PhotosUI
import SwiftUI
// Blueprint: | `PhoneRequestSheet.swift` | Consent and input presentation for phone requests |

struct PhoneRequestSheet: View {
    private enum SettingTarget {
        case loading
        case named(String)
        case unavailable
    }

    let request: PhoneRequest
    let coordinator = PhoneRequests.shared
    @State private var photo: PhotosPickerItem?
    @State private var working = false
    @State private var camera = false
    @State private var settingTarget: SettingTarget = .loading

    private var isWorking: Bool { working || coordinator.isLocating(request) }

    private var hasNamedSetting: Bool {
        if case .named = settingTarget { true } else { false }
    }

    private var settingQuestion: String {
        switch settingTarget {
        case .loading: "Loading \(PhoneDevice.name) setting…"
        case .named(let label): "Turn on \(label)?"
        case .unavailable: "This \(PhoneDevice.name) setting is unavailable."
        }
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 24) {
                Text(iCloudSyncEngine.shared.agentDisplayName)
                    .font(.system(.title, design: .serif))
                    .foregroundStyle(AlivePalette.text)
                    .accessibilityAddTraits(.isHeader)
                Text(request.kind.isSettings ? settingQuestion
                     : request.kind == .currentLocation ? "Share your current location?"
                     : request.kind == .capturePhoto ? "Take a photo to share." : "Choose a photo to share.")
                    .font(.body)
                    .foregroundStyle(AlivePalette.text)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                if let why = request.why {
                    Text(why)
                        .font(.callout)
                        .foregroundStyle(AlivePalette.secondary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if coordinator.isInterrupted(request) {
                    Text("This request was running when the app closed, and it may not have finished. Cancel clears it without running it again.")
                        .font(.callout)
                        .foregroundStyle(AlivePalette.secondary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    if request.kind.isSettings {
                        Text("This changes the setting on this \(PhoneDevice.name). Any iOS permission prompt is still yours to answer.")
                            .font(.callout)
                            .foregroundStyle(AlivePalette.secondary)
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Group {
                        if request.kind.isSettings {
                            Button {
                                working = true
                                Task { await coordinator.applySetting(request, approved: true); working = false }
                            } label: { Self.consentLabel("Allow change") }
                        } else if request.kind == .currentLocation {
                            Button {
                                Task { await coordinator.locate(request) }
                            } label: { Self.consentLabel("Share location") }
                        } else if request.kind == .capturePhoto {
                            Button {
                                working = true
                                Task { camera = await coordinator.openCamera(request); working = camera }
                            } label: { Self.consentLabel("Open camera") }
                        } else {
                            PhotosPicker(selection: $photo, matching: .images) { Self.consentLabel("Choose photo") }
                                .onChange(of: photo) { _, item in
                                    guard let item else { return }
                                    working = true
                                    Task { await coordinator.picked(item, request: request); working = false }
                                }
                        }
                    }
                    .buttonStyle(.nativeAgentMain)
                    .disabled(isWorking || (request.kind.isSettings && !hasNamedSetting))
                }
                if let trouble = coordinator.troubles[request.id] {
                    Text(trouble)
                        .font(.callout)
                        .foregroundStyle(AlivePalette.secondary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if isWorking { ProgressView() }
                Button(role: .cancel) {
                    if request.staysUntilAnswered { coordinator.decline(request) }
                    else { Task { await coordinator.complete(request.id, status: .cancelled) } }
                } label: {
                    Text(request.staysUntilAnswered ? "Don't share" : "Cancel")
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
            }
            .padding(32)
            .frame(maxWidth: 480)
            .frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
        .mobileReadingScreen()
        .fullScreenCover(isPresented: $camera) {
            PhoneCamera { image in
                camera = false
                Task {
                    guard let image else { await coordinator.complete(request.id, status: .cancelled); return }
                    await coordinator.finishPhoto(.image(image), request: request)
                }
            }.ignoresSafeArea()
        }
        .interactiveDismissDisabled(!request.staysUntilAnswered)
        .onChange(of: coordinator.troubles[request.id]) { _, trouble in
            if trouble != nil { working = false }
        }
        .task(id: request.id) {
            settingTarget = .loading
            guard request.kind.isSettings else { return }
            guard let id = request.params["id"] else {
                settingTarget = .unavailable
                return
            }
            let control = await PhoneLocalSettings.controls().first(where: { $0.id == id })
            guard !Task.isCancelled else { return }
            settingTarget = control.map { .named($0.label) } ?? .unavailable
        }
    }

    nonisolated private static func consentLabel(_ title: LocalizedStringKey) -> some View {
        Text(title)
            .frame(maxWidth: .infinity)
    }
}
