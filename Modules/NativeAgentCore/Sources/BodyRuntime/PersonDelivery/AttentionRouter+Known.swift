import DeskCore
import Foundation
import MacNerves
import NativeAgentCore
import NativeAgentShared
import SenseCore
// Blueprint: | `AttentionRouter+Known.swift` | A reply that was on this Mac's screen when the user touched it is seen; what the user knows, by any evidence, or has since read past is taken back from the Mac's banners and the phone's alerts, an alert that told several things only once none of them is new |

extension AttentionRouter {
    func notice() async throws {
        let forPerson = ForPerson.at(dataRoot), touched = MacPersonInput.lastInput, looks = InFront.shared.looks
        guard !looks.isEmpty else { return }
        for matter in try await forPerson.matters() where matter.known?.reach != .end {
            let unknown = ForPerson.isUnknown(matter)
            let refs = matter.evidence.filter { $0.source.hasPrefix(Matter.conversations) }
            var seen: Date?
            var reach: Experience.Known.Reach?
            for look in looks where ForPerson.tells(matter, look.message) {
                let exact = refs.contains { $0.source == Matter.messages(look.session) && $0.id == look.message }
                guard (refs.isEmpty || exact), unknown || (exact && look.ended) else { continue }
                let told = max(look.since, NativeTimestampFormat.parseISO8601FractionalFirst(matter.at) ?? look.since)
                let at = look.touched ?? touched
                if at > told {
                    seen = at
                    reach = exact ? (look.ended ? .end : .line) : nil
                    if reach == .end { break }
                } else if look.touched == nil { MacPersonInput.observeTouch(after: told) }
            }
            if let seen { try await forPerson.saw(matter, at: seen, reach: reach) }
        }
        InFront.shared.kept(looks)
    }

    func withdraw() async throws {
        let forPerson = ForPerson.at(dataRoot), all = try await forPerson.matters()
        let new = Set(try await forPerson.standingNews().map(\.id)), matters = all.filter { !new.contains($0.id) }, quiet = Set(matters.map(\.id))
        await NativeAgentNotifications.withdraw(quiet)
        let through = UserDefaults.standard.object(forKey: Self.withdrawnThrough) as? Int64
        let taken = withdrawn ?? Set(matters.filter { ($0.sequence ?? 0) <= through ?? .max }.map(\.id))
        let standing = Set(all.filter { new.contains($0.id) }.map(ForPerson.alert))
        let gone = Dictionary(matters.filter { !taken.contains($0.id) && Self.told($0, at: .phone) && !standing.contains(ForPerson.alert($0)) }.map { matter in
            (ForPerson.alert(matter), ForPerson.known(matter).flatMap { NativeTimestampFormat.parseISO8601FractionalFirst($0.at) } ?? Date())
        }, uniquingKeysWith: max)
        if !gone.isEmpty, try PairedPhoneStore.pairedCountChecked(at: dataRoot.appendingPathComponent("paired_phones.json")) > 0 {
            try await delivery.withdraw(gone.map { KnownWord(event: ForPerson.phoneEvent($0.key), at: $0.value) })
        }
        withdrawn = quiet
        UserDefaults.standard.set(matters.compactMap(\.sequence).max() ?? 0, forKey: Self.withdrawnThrough)
    }

    private static let withdrawnThrough = "attention.withdrawnThrough"
}
