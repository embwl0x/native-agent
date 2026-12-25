import Accelerate
import Foundation
import NativeAgentShared
import PersistenceCore
// Blueprint: | `Meeting.swift` | One ask, its audience, calls with typed changes, challenged work and its repair, and the packed ask vector |

package struct Meeting: Sendable {
    package struct Call: Sendable, Equatable {
        package let id: String
        package let at: String
        package let action: String
        package let status: String
        package let effects: String?
        package let made: [Experience.Ref]
        package var landed: Bool { status == "ok" }
    }

    package struct Prior: Sendable {
        package let turn: String?
        package let id: String
        package let at: Date
        package let action: String?
        package let words: String
    }

    package struct Beside: Sendable {
        package var near: [Meeting] = []
        package var lately: [String: Int] = [:]
        package var passed: [String: Double] = [:]
        package var among = 0
        package var closest: Double?
    }

    package let id: String
    package let at: Date
    package let words: String
    package let calls: [Call]
    package let ending: String?
    package var challenged = Set<String>()
    package var repairs: [Call] = []

    package var method: [Call] { challenged.isEmpty ? calls : repairs }

    package static func audience(_ said: MessageAttribution?, from: String?, door: String?, steeredBy: [String]?) -> String? {
        guard let steeredBy else { return nil }
        let speaker: String
        switch said?.speaker {
        case .owner: speaker = "user"
        case .person(let account): speaker = "person:" + account
        case .peer(let id): speaker = "peer:" + id
        case .helper(let id): speaker = "helper:" + id
        case .myself, .body, .unknown: return nil
        case nil:
            if from == "person", door == "chat" || door == "ios" { speaker = "user" }
            else if let from, from.hasPrefix("agent:peer:") { speaker = String(from.dropFirst(6)) }
            else { return nil }
        }
        return ([speaker] + steeredBy.sorted()).joined(separator: "\n")
    }

    static func steering(of audience: String) -> Set<String> {
        Set(audience.split(separator: "\n").dropFirst().map(String.init))
    }

    static func same(_ left: Data, _ right: Data) -> Bool {
        !left.isEmpty && left.count == right.count && zip(left, right).allSatisfy { abs(Int(Int8(bitPattern: $0)) - Int(Int8(bitPattern: $1))) <= 1 }
    }

    static func packed(_ vector: [Float]) -> Data {
        let peak = vDSP.maximumMagnitude(vector)
        guard peak > 0, peak.isFinite else { return Data() }
        return Data(vector.map { UInt8(bitPattern: Int8(($0 / peak * 127).rounded())) })
    }

    static func unpacked(_ data: Data) -> [Float] {
        vDSP.integerToFloatingPoint(data.map { Int8(bitPattern: $0) }, floatingPointType: Float.self)
    }
}
