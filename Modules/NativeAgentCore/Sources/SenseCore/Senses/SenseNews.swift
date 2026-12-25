import Foundation
import NativeAgentCore
import PersistenceCore
// Blueprint: | `SenseNews.swift` | Sense source change and generation notice, with whose words it carries |

public struct SenseNews: Codable, Sendable, Hashable {
    public var id: UUID = UUID()
    public var senseID: String
    public var version: Int
    public var address: String
    public var summary: String
    public var at: Date
    public var observationID: String?
    public var changeID: String?
    public var watch: String?
    public var peers: [String]?
    public var elevated: [String]?
    public var whose: [String]?

    public init(senseID: String, version: Int, address: String, summary: String, at: Date,
                observationID: String? = nil, changeID: String? = nil, watch: String? = nil,
                peers: [String] = [], elevated: [String] = [], whose: [String]? = nil) {
        self.senseID = senseID; self.version = version; self.address = address; self.summary = summary; self.at = at
        self.observationID = observationID
        self.changeID = changeID
        self.watch = watch
        self.peers = peers.isEmpty ? nil : peers
        self.elevated = elevated.isEmpty ? nil : elevated
        self.whose = whose
    }

    public var sources: [String] { Array(Set((peers ?? []) + (elevated ?? []))).sorted() }

    public var words: [String] { whose ?? [WhoseWords.named("sense", senseID)] }

    mutating func addSources(of earlier: SenseNews) {
        let merge = { (mine: [String]?, theirs: [String]?) -> [String]? in
            let both = Set((mine ?? []) + (theirs ?? []))
            return both.isEmpty ? nil : both.sorted()
        }
        peers = merge(peers, earlier.peers)
        elevated = merge(elevated, earlier.elevated)
        whose = words + earlier.words.filter { !words.contains($0) }
    }
}
