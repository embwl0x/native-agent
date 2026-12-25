import Synchronization
// Blueprint: | `OwnPIMWrites.swift` | `OwnPIMWrites`: the exact version of each calendar event and reminder the agent itself just wrote, so that version is not news to it and anyone's later one is |

enum OwnPIMWrites {
    struct Write: Sendable, Equatable {
        fileprivate let token: Int
        let id: String
        let version: String
    }

    static let gone = "gone"
    static let done = "done"

    private struct State {
        var next = 0
        var writes: [GrantedSenses.Source: [Write]] = [:]
    }
    private static let state = Mutex(State())

    static func note(_ id: String, versions: [String], in source: GrantedSenses.Source) {
        state.withLock { state in
            for version in versions {
                state.next += 1
                state.writes[source, default: []].append(Write(token: state.next, id: id, version: version))
            }
        }
    }

    static func noted(in source: GrantedSenses.Source) -> [Write] { state.withLock { $0.writes[source] ?? [] } }

    static func settle(_ writes: [Write], in source: GrantedSenses.Source) {
        state.withLock { $0.writes[source, default: []].removeAll { writes.contains($0) } }
    }
}
