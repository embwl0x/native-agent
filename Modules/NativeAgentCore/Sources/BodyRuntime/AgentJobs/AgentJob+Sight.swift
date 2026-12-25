import Foundation
// Blueprint: | `AgentJob+Sight.swift` | Why the ending of an attempt is not known, in one saved value, with when it was last seen |

extension AgentJob {
    public struct Sight: Codable, Sendable, Equatable {
        public enum Why: String, Codable, Sendable {
            case gone, compacted, unmatched, unreadable, ambiguous

            var words: String {
                switch self {
                case .gone: "the session went away before its ending was seen"
                case .compacted: "the transcript was compacted past it"
                case .unmatched: "its turn was never found in that session"
                case .unreadable: "its source could not be read through to an ending"
                case .ambiguous: "more than one turn could be it"
                }
            }
        }

        let why: Why
        var seen: Date?
    }

    struct Left: Codable, Sendable, Equatable {
        let files: [String]
        let count: Int
        let gap: String?
        let at: Date
    }
}

struct LostSight: Error, LocalizedError {
    let why: AgentJob.Sight.Why
    var detail: String? = nil
    var errorDescription: String? { detail ?? why.words }
}
