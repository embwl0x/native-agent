import Foundation
import SwiftUI
import NativeAgentShared
// Blueprint: | `PairingView.swift` | Phone pairing entry: one sentence of what this is, the steps with the key's state in words, the one action, this phone's code while the Mac decides, and every live trouble (this iPhone's saved pairing, the last check, the last connect) in the notice lane, most actionable first, the rest folded, each cleared by its own cause; a cause the pairing flow reports in developer terms goes to Diagnostics |

enum IOSPairingPresentation {
    private static var appName: String {
        NativeAgentIdentity.displayName(Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
    }
    static var macPairingPlace: String { "Connectors → iPhone in \(appName)" }
    static var macDependence: String {
        "I run on your Mac. Keep it awake with \(appName) open and I can answer you here."
    }
    static var iCloudReadySteps: [String] { ["On your Mac, open \(macPairingPlace), or ask me to pair this phone.",
        "Use the same Apple Account on both.", "When the pairing key arrives, tap Connect."] }
    static let iCloudUnavailableSteps = ["Open Settings → Apple Account.", "Sign in with your Mac’s account.",
        "Come back here to pair."]
    static var iCloudUnavailableDetail: String {
        "I can’t use iCloud on this iPhone right now. Check that it’s signed in with your Mac’s Apple Account in Settings, then come back here."
    }
    static var missingKeyMessage: String {
        "I couldn’t get your Mac’s pairing key. Keep \(appName) open on your Mac with both devices online, then tap Check for Mac again."
    }
    static var notSignedSyncMessage: String {
        "This iPhone doesn’t hold your Mac’s pairing key right now. Open Pair with Mac here and tap Check for Mac."
    }
    static let unfinishedPairing = "Pairing didn’t finish on this iPhone. Tap Connect to try again; Diagnostics on this iPhone has the cause."
}

struct PairingView: View {
    var onSkip: (() -> Void)? = nil
    var onPaired: (() -> Void)? = nil
    var showsSystemToasts = false

    @Environment(PairingStore.self) private var pairingStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private let bridge = iCloudBridge.shared
    @State private var errorMessage: String?
    @State private var awaitingMac = false
    @State private var iCloudSecretError: String?
    @State private var isCheckingForMac = false
    @State private var isConnecting = false
    @State private var connectionTask: Task<Void, Never>?
    @State private var connectionID: UUID?
    @State private var connectingWith: Data?
    @State private var phoneCode = ""

    private var troubles: [AliveNoticeItem] {
        var items: [AliveNoticeItem] = []
        if let stored = pairingStore.secretStorageError {
            items.append(AliveNoticeItem(id: "storage", message: stored, systemImage: "lock"))
        }
        if let checked = iCloudSecretError {
            items.append(AliveNoticeItem(id: "check", message: checked, systemImage: "exclamationmark.circle",
                                         dismissLabel: "Dismiss check notice", onDismiss: { iCloudSecretError = nil }))
        }
        if let connected = errorMessage {
            items.append(AliveNoticeItem(id: "connect", message: connected, systemImage: "exclamationmark.circle",
                                         dismissLabel: "Dismiss pairing notice", onDismiss: { errorMessage = nil }))
        }
        return items
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: NativeAgentSpacing.xl) {
                    VStack(alignment: .leading, spacing: NativeAgentSpacing.sm) {
                        AlivePageHeader(title: "Welcome.", style: .pushed)
                        Text(IOSPairingPresentation.macDependence)
                            .font(.body)
                            .lineSpacing(NativeAgentSpacing.xs)
                            .foregroundStyle(AlivePalette.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("pairing.mac-dependence")
                    }
                    .padding(.top, NativeAgentSpacing.xl)

                    if !phoneCode.isEmpty {
                        AliveCard {
                            VStack(alignment: .leading, spacing: NativeAgentSpacing.xs) {
                                Text("This phone’s code").font(.headline).foregroundStyle(AlivePalette.text)
                                Text("\(phoneCode.prefix(4)) \(phoneCode.dropFirst(4).prefix(4))")
                                    .font(.title3.monospaced().weight(.semibold))
                                    .textSelection(.enabled)
                                    .foregroundStyle(AlivePalette.text)
                                    .accessibilityLabel("Code \(phoneCode.prefix(8).map { String($0) }.joined(separator: " "))")
                                Text("On your Mac, open \(IOSPairingPresentation.macPairingPlace), match this code and choose Pair. This iPhone finishes pairing by itself once your Mac accepts it.")
                                    .font(.subheadline).foregroundStyle(AlivePalette.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .aliveRow()
                        }
                        .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.98, anchor: .top)))
                    }

                    stepsCard

                    VStack(spacing: NativeAgentSpacing.sm) {
                        let canConnect = bridge.available && pairingStore.isICloudSigned
                        Button {
                            if canConnect {
                                connectionTask = Task { await connectViaICloud() }
                            } else { checkForMac() }
                        } label: {
                            Text(isConnecting ? "Waiting for your Mac to confirm…" : isCheckingForMac ? "Checking for Mac…"
                                : canConnect ? "Connect" : "Check for Mac")
                                .frame(maxWidth: .infinity)
                        }
                        .alivePrimaryButton()
                        .disabled(isConnecting || isCheckingForMac)

                        if isConnecting {
                            Button {
                                stopWaiting()
                            } label: {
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
                .animation(Animation.respecting(AppMotion.snappy, reduceMotion: reduceMotion), value: phoneCode)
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
                        Button("Skip") { skip() }
                            .foregroundStyle(AlivePalette.text)
                            .accessibilityHint("Opens NativeAgent without pairing. You can pair later in Control.")
                    }
                }
            }
            .onAppear { bridge.setup() }
            .onDisappear { stopWaiting() }
            .onChange(of: pairingStore.macAcceptances) { _, _ in
                stopWaiting()
                onPaired?()
            }
            .task(id: pairingStore.iCloudPairingSecret) {
                if isConnecting, let sentWith = connectingWith, sentWith != pairingStore.iCloudPairingSecret, pairingStore.isICloudSigned {
                    stopWaiting()
                    connectionTask = Task { await connectViaICloud() }
                    return
                }
                guard pairingStore.connectionRepairPending else { return }
                if pairingStore.isICloudSigned {
                    connectionTask = Task { await connectViaICloud() }
                    await connectionTask?.value
                } else {
                    await pairingStore.refreshFromCloudKit()
                }
            }
        }
    }

    private var stepsCard: some View {
        let steps = bridge.available ? IOSPairingPresentation.iCloudReadySteps : IOSPairingPresentation.iCloudUnavailableSteps
        return AliveCard {
            ForEach(Array(steps.enumerated()), id: \.offset) { index, step in
                if index > 0 { AliveDivider() }
                HStack(alignment: .firstTextBaseline, spacing: NativeAgentSpacing.md) {
                    Text("\(index + 1)")
                        .font(.system(.subheadline, design: .serif).weight(.semibold))
                        .foregroundStyle(AlivePalette.text)
                        .frame(minWidth: AliveMetrics.stepMark, minHeight: AliveMetrics.stepMark)
                        .background(AlivePalette.fill, in: Circle())
                        .overlay(Circle().strokeBorder(AlivePalette.highlight, lineWidth: NativeAgentMobileTheme.Layout.hairline))
                        .accessibilityHidden(true)
                    Text(step)
                        .font(.body)
                        .foregroundStyle(AlivePalette.text)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .aliveRow()
                .accessibilityElement(children: .combine)
                .accessibilityLabel("Step \(index + 1): \(step)")
            }
            AliveDivider()
            HStack(alignment: .firstTextBaseline, spacing: NativeAgentSpacing.md) {
                Group {
                    if isCheckingForMac {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: keyIsCurrent ? "checkmark.circle.fill" : bridge.available ? "clock" : "icloud.slash")
                            .foregroundStyle(keyIsCurrent ? AlivePalette.calm : keyTrouble ? AlivePalette.trouble : AlivePalette.secondary)
                    }
                }
                .frame(minWidth: AliveMetrics.stepMark)
                .accessibilityHidden(true)
                Text(keyLine)
                    .font(.subheadline)
                    .foregroundStyle(keyIsCurrent ? AlivePalette.text : AlivePalette.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .aliveRow()
            .accessibilityElement(children: .combine)
        }
    }

    private var keyLine: String {
        if isCheckingForMac { return "Checking for Mac…" }
        if keyIsCurrent { return "The pairing key is here." }
        if pairingStore.isICloudSigned {
            return bridge.macPairingKey?.failure == nil ? "Checking this key against your Mac’s current one…"
                : "I couldn’t read your Mac’s current pairing key. Tap Connect to try again."
        }
        return bridge.available ? "Waiting for your Mac’s pairing key." : "iCloud isn’t ready on this iPhone."
    }

    private var keyTrouble: Bool {
        !bridge.available || (pairingStore.isICloudSigned && bridge.macPairingKey?.failure != nil)
    }

    private var keyIsCurrent: Bool { bridge.macPairingKey?.isCurrent(pairingStore.iCloudPairingSecret) == true }

    private func checkForMac() {
        Task {
            isCheckingForMac = true
            iCloudSecretError = nil
            await pairingStore.refreshFromCloudKit()
            if pairingStore.isICloudSigned { _ = await bridge.pollIncomingNow() }
            isCheckingForMac = false
            if !pairingStore.isICloudSigned {
                iCloudSecretError = bridge.available
                    ? IOSPairingPresentation.missingKeyMessage
                    : IOSPairingPresentation.iCloudUnavailableDetail
            }
        }
    }

    private func stopWaiting() {
        connectionTask?.cancel()
        connectionTask = nil
        connectionID = nil
        connectingWith = nil
        awaitingMac = false
        isConnecting = false
    }

    private func connectViaICloud() async {
        guard !isConnecting, !pairingStore.isRepairingConnection else { return }
        let id = UUID()
        connectionID = id
        connectingWith = nil
        isConnecting = true
        defer {
            if connectionID == id, !awaitingMac {
                connectionID = nil
                connectingWith = nil
                isConnecting = false
            }
        }
        errorMessage = nil
        await pairingStore.refreshFromCloudKit()
        guard connectionID == id else { return }
        if pairingStore.isICloudSigned { _ = await bridge.pollIncomingNow() }
        guard connectionID == id, !Task.isCancelled else { return }
        guard pairingStore.isICloudSigned else {
            errorMessage = IOSPairingPresentation.missingKeyMessage
            return
        }
        let repairing = pairingStore.connectionRepairPending
        do {
            let key = try await PhoneSigningIdentity.shared.key()
            phoneCode = DeviceApprovalSignature.deviceID(publicKey: key.publicKey.rawRepresentation)
            let sync = iCloudSyncEngine.shared
            sync.pairingStore = pairingStore
            if repairing, let secret = pairingStore.iCloudPairingSecret {
                pairingStore.isRepairingConnection = true
                defer { pairingStore.isRepairingConnection = false }
                let mailboxes = sync.connectionRepairMailboxes()
                try await iCloudSyncEngine.reconcileActionsForConnectionRepair(
                    transactions: mailboxes.transactions, responses: mailboxes.responses,
                    currentSecret: secret
                )
            }
            try Task.checkCancellation()
            guard let secret = pairingStore.iCloudPairingSecret else { throw SyncError.notSigned }
            connectingWith = secret
            let result = try await iCloudSyncEngine.shared.sendActionAndWait(
                .make(action: "pairDevice", payload: [:]), intentionalNewRequest: true)
            try Task.checkCancellation()
            if result["status"] == "pending" {
                awaitingMac = true
                return
            }
            let response = try iCloudSyncEngine.shared.requireSuccessfulActionResponse(result)
            guard response["ok"] == "true" else {
                errorMessage = response["message"] ?? "Choose Pair on your Mac, then connect again."
                return
            }
            let acceptance = response[NAPairingConfirmation.acceptanceField]
            let usesLegacyAcceptance = acceptance?.isEmpty != false
            if usesLegacyAcceptance {
                let refusal = try await pairingStore.pairingAcknowledgementRefusal(acceptance: nil)
                try Task.checkCancellation()
                guard connectionID == id, pairingStore.iCloudPairingSecret == connectingWith else { return }
                if let refusal {
                    errorMessage = refusal
                    return
                }
            }
            try pairingStore.applyICloudPairing(acceptance: acceptance, secret: secret, alreadyAcknowledged: usesLegacyAcceptance)
            pairingStore.finishConnectionRepair()
        } catch is CancellationError {
        } catch where connectionID == id {
            errorMessage = error is SyncError ? error.localizedDescription
                : PhoneNoticeCauses.shared.noted(IOSPairingPresentation.unfinishedPairing, cause: error.localizedDescription)
        } catch {}
    }
}
