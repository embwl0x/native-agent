import Foundation
import NativeAgentShared
import PersistenceCore
// Blueprint: | `ConnectorFace+PhoneSenses.swift` | Connectors' phone senses, one row each per device: on, off or what it still needs on the phone, and what the agent last heard of it, said as last heard and with when; a location as how closely it is known, never its coordinates |

extension NativeAgentEngine {
    @concurrent nonisolated func phoneSensesRow() async -> PartFace.Row {
        let guide = PartFace.Row(id: "iphone.senses-guide", title: "How to set them up", open: "page:connectors/iphone.senses-guide")
        do {
            let phones = PhoneSenseHistory.Latest.byDevice(try PhoneSenseHistory.read(dataRoot))
            let rows = phones.flatMap { latest -> [PartFace.Row] in
                let readings = PhoneSenseEvent.Source.allCases.map { source in
                    Self.phoneSenseRow(source, setup: latest.setups[source]?.setup, reading: latest.readings[source])
                }
                guard phones.count > 1, let device = latest.device else { return readings }
                return [.init(id: "iphone.senses." + device, title: "Phone " + NAPairingConfirmation.code(for: device), rows: readings)]
            }
            return .init(id: "iphone.senses", title: "Phone senses", rows: rows + [guide])
        } catch {
            return .init(id: "iphone.senses", title: "Phone senses", detail: "I couldn't read their history. " + error.localizedDescription, tone: .failed, rows: [guide])
        }
    }

    private nonisolated static func phoneSenseRow(_ source: PhoneSenseEvent.Source, setup: PhoneSenseEvent.Setup?, reading: PhoneSenseEvent?) -> PartFace.Row {
        let needs = setup?.enabled == true ? setup?.missing ?? [] : []
        let standing = switch setup?.enabled {
        case true?: needs.isEmpty ? "On" : "Needs setup"
        case false?: "Off"
        case nil: setup == nil ? "Not heard from yet" : "Couldn't be read"
        }
        let words = reading.flatMap(words(of:)).map { reading?.value == "unknown" || source == .location ? $0 : "Last I heard: " + $0 }
        let detail = [needs.isEmpty ? nil : "On the phone: " + needs.joined(separator: ", ") + ".", words].compactMap { $0 }
        return .init(id: "iphone.sense." + source.rawValue, title: source.title, detail: detail.isEmpty ? nil : detail.joined(separator: " "), value: standing,
                     at: words == nil ? nil : reading?.timestamp.formatted(.iso8601), tone: setup?.enabled == true ? nil : .quiet)
    }

    private nonisolated static func words(of reading: PhoneSenseEvent) -> String? {
        switch (reading.source, reading.value) {
        case (_, "disabled"), (.places, _): nil
        case (_, "unknown"): "The phone couldn't tell."
        case (.location, _): reading.observedLocation.map { "I know where it was to within \(Int($0.accuracy)) m." }
        case (.motion, _):
            TodayWords.capitalizedFirst(reading.reportedValue.split(separator: "+").map { $0 == "stationary" ? "still" : String($0) }.joined(separator: " and "))
                + (reading.confidence == "low" ? ", but it isn't sure." : ".")
        case (.focus, let value): "Focus was \(value)."
        case (.charging, let value): value == "charging" ? "Charging." : "Unplugged."
        case (.battery, let value): value + "%."
        case (.headphones, "headphones_route"): "Playing through headphones."
        case (.headphones, "bluetooth_route"): "Playing through Bluetooth."
        case (.headphones, _): "Playing through something else."
        case (.network, "wifi"): "On Wi-Fi."
        case (.network, "cellular"): "On cellular."
        case (.network, "wired"): "On a wired network."
        case (.network, "unavailable"): "No connection."
        case (.network, _): "On another network."
        case (.music, let value): TodayWords.capitalizedFirst(value) + (reading.summary.map { ": " + $0 } ?? ".")
        case (.photos, let value): value == "1" ? "1 photo." : value + " photos."
        }
    }
}
