import SwiftUI
import NativeAgentShared
import UIKit
// Blueprint: | `AliveConnection.swift` | Mac connection facts and update link in Chat and Settings, pairing guidance and snapshot freshness |

enum AliveConnection {
    static let unpaired = "Not paired with your Mac yet"
    static let pairToChange = "Pair with your Mac to change this"
}

struct MacUpdateLink: View {
    let url: URL

    var body: some View {
        HStack {
            Link(MacWait.updateTitle, destination: url)
            ShareLink(item: url) {
                Image(systemName: "square.and.arrow.up").frame(width: 44, height: 44)
            }
            .accessibilityLabel("Share the Mac update link")
        }
        .font(.subheadline.weight(.semibold))
        .buttonStyle(.borderless)
    }
}

struct MacStatusDetail: View {
    @Environment(PairedMacClient.self) private var client

    var body: some View {
        VStack(alignment: .leading, spacing: NativeAgentSpacing.sm) {
            ForEach(client.connection.facts, id: \.label) { item in
                let fact = item.fact
                HStack(alignment: .firstTextBaseline, spacing: NativeAgentSpacing.sm) {
                    Circle()
                        .fill(fact.state == .holds ? AlivePalette.calm : fact.state == .waiting ? AlivePalette.tertiary : AlivePalette.trouble)
                        .frame(width: 8, height: 8)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.label).fontWeight(.semibold)
                        Text(fact.line).foregroundStyle(AlivePalette.secondary)
                        if fact.state != .holds, let lever = fact.lever { Text(lever) }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)
            }
            if let update = client.interruption?.update { MacUpdateLink(url: update) }
            if let seen = client.lastSeenAt {
                let state = StatusConnectionPresentation.syncState(lastSyncedAt: seen)
                if case .clockMismatch(let by) = state {
                    Text("Your Mac’s last contact is \(StatusConnectionPresentation.ageText(by)) ahead of this \(PhoneDevice.name).")
                } else { LabeledContent("Mac last seen") { Text(seen, style: .relative) } }
            }
            if let read = iCloudSyncEngine.shared.lastSyncAt {
                LabeledContent("Last snapshot read") { Text(read, style: .relative) }
            }
        }
        .font(.footnote)
        .foregroundStyle(AlivePalette.text, AlivePalette.secondary, AlivePalette.tertiary)
    }
}

struct AliveUnpairedReason: View {
    @State private var showsPairing = false

    var body: some View {
        AliveStatusNote(systemImage: "lock", text: AliveConnection.pairToChange + ".",
                        actionTitle: "Pair with Mac", actionHint: "Connects this \(PhoneDevice.name) to your Mac") {
            showsPairing = true
        }
        .sheet(isPresented: $showsPairing) {
            PairingView(onSkip: { showsPairing = false }, onPaired: { showsPairing = false })
        }
    }
}

struct AliveFreshnessNote: View {
    private let sync = iCloudSyncEngine.shared
    @Environment(PairingStore.self) private var pairingStore
    @State private var showsPairing = false
    let group: String

    var body: some View {
        let reason = MacSnapshotGroupStaleness.reason(in: sync.staleSnapshotGroups, group: group)
        VStack(spacing: 0) {
            if !pairingStore.usesICloudTransport {
                AliveNoteAction(title: "Pair with Mac", hint: "Connects this \(PhoneDevice.name) to your Mac") { showsPairing = true }
                    .padding(.horizontal, NativeAgentSpacing.xs)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                MacSnapshotFreshnessBadge(
                    lastSyncedAt: sync.transportDeliveryAt(screenGroup: group),
                    staleGroupReason: reason)
            }
        }
        .sheet(isPresented: $showsPairing) {
            PairingView(onSkip: { showsPairing = false }, onPaired: { showsPairing = false })
        }
    }
}
