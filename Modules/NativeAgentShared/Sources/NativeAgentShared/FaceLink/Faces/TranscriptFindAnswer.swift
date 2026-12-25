import Foundation
// Blueprint: | `TranscriptFindAnswer.swift` | `TranscriptFindAsk`, `TranscriptFindAnswer`: words to find in one conversation and where they were said, newest first and grouped by the block that holds them, with running counts and an index by block, so a place's number and back is a lookup; the finished part travels once (`id`, left out for an asker that has it, `completed`) and the reply being written beside it each time |

public struct TranscriptFindAsk: Codable, Sendable, Equatable {
    public var session: String
    public var reader: UUID
    public var words: String
    public var known: UUID?

    public init(session: String, reader: UUID, words: String, known: UUID? = nil) {
        (self.session, self.reader, self.words, self.known) = (session, reader, words, known)
    }
}

public struct TranscriptFindSpot: Equatable, Sendable {
    public var message: String
    public var block: String
    public var ordinal: Int

    public init(message: String, block: String, ordinal: Int) {
        (self.message, self.block, self.ordinal) = (message, block, ordinal)
    }
}

public struct TranscriptFindAnswer: Codable, Sendable, Equatable {
    public struct Hit: Codable, Sendable, Equatable {
        public var message: String
        public var block: String
        public var part: TranscriptFindPart
        public var count: Int

        public init(message: String, block: String, part: TranscriptFindPart, count: Int) {
            (self.message, self.block, self.part, self.count) = (message, block, part, count)
        }
    }

    public struct Finds: Codable, Sendable, Equatable {
        public let hits: [Hit]
        private let ends: [Int]
        private let index: [String: Int]

        public init(_ hits: [Hit]) {
            self.hits = hits
            var end = 0
            ends = hits.map { hit in
                end += hit.count
                return end
            }
            index = Dictionary(hits.enumerated().map { ($0.element.block, $0.offset) }, uniquingKeysWith: { first, _ in first })
        }

        public init(from decoder: any Decoder) throws { self.init(try [Hit](from: decoder)) }
        public func encode(to encoder: any Encoder) throws { try hits.encode(to: encoder) }

        var total: Int { ends.last ?? 0 }
        func places(inNewest hits: Int) -> Int { hits > 0 && hits <= ends.count ? ends[hits - 1] : 0 }
        func hit(_ block: String) -> Hit? { index[block].map { hits[$0] } }

        func spot(_ place: Int) -> TranscriptFindSpot? {
            guard place >= 0, place < total else { return nil }
            var low = 0, high = ends.count - 1
            while low < high {
                let middle = (low + high) / 2
                if ends[middle] > place { high = middle } else { low = middle + 1 }
            }
            return TranscriptFindSpot(message: hits[low].message, block: hits[low].block, ordinal: ends[low] - 1 - place)
        }

        func place(of spot: TranscriptFindSpot) -> Int? {
            guard let position = index[spot.block], spot.ordinal < hits[position].count else { return nil }
            return ends[position] - 1 - spot.ordinal
        }
    }

    public let id: UUID?
    private var finished: Finds?
    private let writing: Finds
    private let newer: Int

    public init(id: UUID? = nil, finished: Finds? = Finds([]), writing: Finds = Finds([]), newer: Int = 0) {
        (self.id, self.finished, self.writing, self.newer) = (id, finished, writing, newer)
    }

    public func completed(by held: TranscriptFindAnswer?) -> TranscriptFindAnswer? {
        guard finished == nil else { return self }
        guard let held, held.id == id, let finds = held.finished else { return nil }
        var whole = self
        whole.finished = finds
        return whole
    }

    public var total: Int { (finished?.total ?? 0) + writing.total }
    private var ahead: Int { finished?.places(inNewest: newer) ?? 0 }

    public func spot(_ place: Int) -> TranscriptFindSpot? {
        let ahead = self.ahead
        if place < ahead { return finished?.spot(place) }
        return writing.spot(place - ahead) ?? finished?.spot(place - writing.total)
    }

    public func place(of spot: TranscriptFindSpot) -> Int? {
        let ahead = self.ahead
        if let place = writing.place(of: spot) { return ahead + place }
        return finished?.place(of: spot).map { $0 < ahead ? $0 : $0 + writing.total }
    }

    public func part(of spot: TranscriptFindSpot) -> TranscriptFindPart? { (writing.hit(spot.block) ?? finished?.hit(spot.block))?.part }
}
