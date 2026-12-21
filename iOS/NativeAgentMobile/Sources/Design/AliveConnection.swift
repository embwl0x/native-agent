import SwiftUI
import NativeAgentShared
import UIKit
// Blueprint: | `AliveConnection.swift` | Shared Mac connection wording, the connection fact's dot (calm holds, quiet waits, trouble broken), pairing guidance and snapshot freshness |

enum AliveConnection {
    static let unpaired = "Not paired with your Mac yet"
    static let noICloud = "No iCloud on this iPhone"
    static let pairToChange = "Pair with your Mac to change this"

    static func line(_ connection: NAPhoneConnection) -> String {
        connection.holds ? "Here" : connection.headline.line
    }
}

struct AliveConnectionFactLine: View {
    let label: String
    let fact: NAPhoneConnection.Fact

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: NativeAgentSpacing.sm) {
            AliveFactDot(state: fact.state)
            VStack(alignment: .leading, spacing: 2) {
                Text(label).font(.footnote.weight(.semibold)).foregroundStyle(AlivePalette.text)
                Text(fact.line).font(.footnote).foregroundStyle(AlivePalette.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if fact.state != .holds, let lever = fact.lever {
                    Text(lever).font(.footnote).foregroundStyle(AlivePalette.text)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }
}

struct AliveFactDot: View {
    let state: NAPhoneConnection.State
    var size: CGFloat = 8

    var body: some View {
        Circle()
            .fill(state == .holds ? AlivePalette.calm : state == .waiting ? AlivePalette.tertiary : AlivePalette.trouble)
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

struct AliveUnpairedReason: View {
    @State private var showsPairing = false

    var body: some View {
        AliveStatusNote(systemImage: "lock", text: AliveConnection.pairToChange + ".",
                        actionTitle: "Pair with Mac", actionHint: "Connects this iPhone to your Mac") {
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
        if !pairingStore.usesICloudTransport {
            AliveNoteAction(title: "Pair with Mac", hint: "Connects this iPhone to your Mac") { showsPairing = true }
                .padding(.horizontal, NativeAgentSpacing.xs)
                .frame(maxWidth: .infinity, alignment: .leading)
                .sheet(isPresented: $showsPairing) {
                    PairingView(onSkip: { showsPairing = false }, onPaired: { showsPairing = false })
                }
        } else {
            MacSnapshotFreshnessBadge(
                lastSyncedAt: sync.transportDeliveryAt(screenGroup: group),
                staleGroupReason: reason)
        }
    }
}
