import Foundation
import SwiftUI
import NativeAgentShared
// Blueprint: | `PairingView.swift` | Pair with Mac shows the key check, this phone’s code while asking, comparison only on a pending reply, and what to do if no answer comes |

enum IOSPairingPresentation {
    static let macDependence = "Install NativeAgent on an Apple silicon Mac with macOS 26 or later. Use the same Apple Account for iCloud and connect a Chat provider on your Mac. Keep NativeAgent open and your Mac awake."
    static let notSignedSyncMessage = "This \(PhoneDevice.name) doesn’t hold your Mac’s pairing key right now. Open Pair with Mac here and tap Check for Mac."
    static let unfinishedPairing = "I couldn’t finish pairing. Tap Connect to try again or open Diagnostics for details."
}

struct PairingView: View {
    var onSkip: (() -> Void)? = nil
    var onPaired: (() -> Void)? = nil
    var showsSystemToasts = false

    @Environment(PairingStore.self) private var pairingStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private let bridge = iCloudBridge.shared
    private var request: PairingStore.Request { pairingStore.request }
    private var isConnecting: Bool { request == .preparing || pairingStore.comparison != nil }
    private var isCheckingForMac: Bool { request == .checking }
    private var canConnect: Bool { pairingStore.canAsk }

    private var errorMessage: String? {
        switch request {
        case .failed(let reason): reason
        case .missing:
            PhoneHand.shared.standing == .missing
                ? ZoneFailure.waitingForConversation + " " + NAPairingConfirmation.noAnswer + " Then tap Connect again."
                : "I couldn’t send the request. Tap Connect to try again."
        default: nil
        }
    }

    private var troubles: [AliveNoticeItem] {
        var items: [AliveNoticeItem] = []
        if let stored = pairingStore.secretStorageError {
            items.append(AliveNoticeItem(id: "storage", message: stored, systemImage: "lock"))
        }
        if !canConnect, !isCheckingForMac, let next = bridge.pairingKeyRead?.line("Check for Mac") {
            items.append(AliveNoticeItem(id: "check", message: next, systemImage: "exclamationmark.circle"))
        }
        if let connected = errorMessage {
            items.append(AliveNoticeItem(id: "connect", message: connected, systemImage: "exclamationmark.circle",
                                         dismissLabel: "Dismiss pairing notice", onDismiss: { pairingStore.stopWaiting() }))
        }
        return items
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: NativeAgentSpacing.xl) {
                    VStack(alignment: .leading, spacing: NativeAgentSpacing.sm) {
                        AlivePageHeader(title: "Welcome.", style: .pushed)
                        Text(NAPairingConfirmation.purpose).font(.headline)
                        Text(IOSPairingPresentation.macDependence)
                            .font(.body)
                            .lineSpacing(NativeAgentSpacing.xs)
                            .foregroundStyle(AlivePalette.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("pairing.mac-dependence")
                    }
                    .padding(.top, NativeAgentSpacing.xl)

                    if let (code, fact) = pairingStore.comparison {
                        AliveCard {
                            VStack(alignment: .leading, spacing: NativeAgentSpacing.xs) {
                                Text("This \(PhoneDevice.name)’s code").font(.headline).foregroundStyle(AlivePalette.text)
                                Text(code)
                                    .font(.title2.monospaced().weight(.semibold))
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.65)
                                    .textSelection(.enabled)
                                    .foregroundStyle(AlivePalette.text)
                                    .accessibilityLabel("Code \(code.map { String($0) }.joined(separator: " "))")
                                Text(fact.line + (fact.lever.map { " " + $0 } ?? ""))
                                    .font(.subheadline).foregroundStyle(AlivePalette.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .aliveRow()
                        }
                        .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.98, anchor: .top)))
                    } else {
                        keyCard
                    }

                    if let mac = URL(string: ProductLinks.macApp) {
                        ShareLink(item: mac) {
                            Label("Send the Mac app to your Mac", systemImage: "laptopcomputer.and.arrow.down")
                                .font(.body.weight(.semibold))
                                .foregroundStyle(AlivePalette.text)
                                .frame(maxWidth: .infinity, minHeight: NativeAgentMobileTheme.Layout.controlHeight)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityHint("Shares the download link, by AirDrop or a message to yourself.")
                    }

                    VStack(spacing: NativeAgentSpacing.sm) {
                        Button(action: pairingStore.connect) { Text(buttonTitle).frame(maxWidth: .infinity) }
                            .buttonStyle(.nativeAgentMain)
                            .disabled(isConnecting || isCheckingForMac || pairingStore.isRepairingConnection)

                        if isConnecting {
                            Button { pairingStore.stopWaiting() } label: {
                                Text("Stop waiting")
                                    .font(.body.weight(.semibold))
                                    .foregroundStyle(AlivePalette.text)
                                    .frame(maxWidth: .infinity, minHeight: NativeAgentMobileTheme.Layout.controlHeight)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    AliveNoticeLane(items: troubles, newestFirst: false, bounded: false)
                }
                .padding(.horizontal, NativeAgentSpacing.xl)
                .padding(.bottom, NativeAgentSpacing.xl + NativeAgentSpacing.sm)
                .frame(maxWidth: 560)
                .frame(maxWidth: .infinity)
                .animation(Animation.respecting(NativeAgentMotion.springCurve, reduceMotion: reduceMotion), value: pairingStore.comparison?.code)
            }
            .safeAreaInset(edge: .top, spacing: 0) {
                if showsSystemToasts, !SystemToastCenter.shared.queue.isEmpty {
                    iOSSystemToastBar(center: SystemToastCenter.shared)
                }
            }
            .alivePageChrome(title: "Pair with Mac", root: false)
            .toolbar {
                if let skip = onSkip {
                    ToolbarItem(placement: .navigationBarTrailing) {
                        Button(showsSystemToasts ? "Done" : "Write now") {
                            pairingStore.stopWaiting(closing: true)
                            skip()
                        }
                        .foregroundStyle(AlivePalette.text)
                        .accessibilityHint("Opens NativeAgent without pairing. To pair later, open Settings, then Pair with Mac.")
                    }
                }
            }
            .onAppear { pairingStore.openPairing() }
            .onDisappear { pairingStore.stopWaiting(closing: true) }
            .onChange(of: pairingStore.macAcceptances) { _, _ in
                if request != .closed, pairingStore.isPaired { onPaired?() }
            }
        }
    }

    private var buttonTitle: String {
        switch request {
        case .checking: "Checking for Mac…"
        case .preparing: "Preparing to pair…"
        case .asking: "Asking to pair…"
        case .pending: "Waiting for you to pair…"
        default: canConnect ? "Connect" : "Check for Mac"
        }
    }

    private var keyCard: some View {
        AliveCard {
            HStack(alignment: .firstTextBaseline, spacing: NativeAgentSpacing.md) {
                Group {
                    if isCheckingForMac {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: keyIsCurrent ? "checkmark.circle.fill" : keyTrouble ? "icloud.slash" : "clock")
                            .foregroundStyle(keyIsCurrent ? AlivePalette.calm : keyTrouble ? AlivePalette.trouble : AlivePalette.secondary)
                    }
                }
                .frame(minWidth: AliveMetrics.stepMark)
                .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: NativeAgentSpacing.xs) {
                    Text(keyLine).font(.body).foregroundStyle(AlivePalette.text)
                    if !keyIsCurrent && bridge.pairingKeyRead != .account {
                        Text("Use the same Apple Account on both devices.")
                            .font(.subheadline).foregroundStyle(AlivePalette.secondary)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            .aliveRow()
            .accessibilityElement(children: .combine)
        }
    }

    private var keyLine: String {
        if isCheckingForMac { return "Checking for Mac…" }
        if request == .preparing { return "I’m getting this \(PhoneDevice.name)’s code." }
        if keyIsCurrent { return "I have your Mac’s pairing key." }
        if pairingStore.isICloudSigned { return "I have a saved key. I haven’t verified it with your Mac yet." }
        return keyTrouble ? "I don’t have your Mac’s pairing key." : "Waiting for your Mac’s pairing key."
    }

    private var keyTrouble: Bool {
        if pairingStore.isICloudSigned { return bridge.macPairingKey?.failure != nil }
        return bridge.pairingKeyRead.map { $0 != .here && $0 != .notPublished } ?? false
    }

    private var keyIsCurrent: Bool { bridge.macPairingKey?.isCurrent(pairingStore.iCloudPairingSecret) == true }
}
