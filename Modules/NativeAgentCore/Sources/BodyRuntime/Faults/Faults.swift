import Foundation
import PersistenceCore
import SenseCore
// Blueprint: | `Faults.swift` | `Faults.now`: what is wrong now, asked of each owner in turn and named once; an owner that does not read is named too. It keeps nothing. Also a fault as a row |

enum Faults {
    typealias Owner = Fault.Owner

    struct Reading: Sendable, Equatable {
        var faults: [Fault] = []
        var unread: [String: String] = [:]
    }

    static func now(_ root: URL, except asked: Set<Owner> = []) async -> Reading {
        var found: [[Fault]] = [], unread: [String: String] = [:]
        for owner in Owner.allCases where !asked.contains(owner) {
            do { found.append(try await owner.faults(root)) }
            catch { unread[owner.rawValue] = error.localizedDescription }
        }
        return Reading(faults: joined(found), unread: unread)
    }

    static func joined(_ found: [[Fault]]) -> [Fault] {
        var named = Set<String>()
        return found.joined().filter { named.insert($0.id).inserted }
            .sorted { ($0.since ?? .distantPast, $0.id) > ($1.since ?? .distantPast, $1.id) }
    }
}

extension Fault {
    var callWords: String? { nextCall.flatMap { try? $0.serialize(pretty: false) } }

    var row: JSONValue {
        .object(["id": .string(id), "title": .string(title), "words": .string(words), "owner": owner.map(JSONValue.string) ?? .null,
                 "tap": tap.map(JSONValue.string) ?? .null, "next_call": nextCall ?? .null, "page": page.map(JSONValue.string) ?? .null,
                 "since": since.map { .string(NativeTimestampFormat.plainZulu($0)) } ?? .null])
    }
}
