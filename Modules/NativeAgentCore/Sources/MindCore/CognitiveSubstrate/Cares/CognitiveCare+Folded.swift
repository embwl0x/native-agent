import Foundation
// Blueprint: | `CognitiveCare+Folded.swift` | `CognitiveCare.Folded`: older movements kept as counts, days, net and total movement and the charge still left in them |

extension CognitiveCare {
    public struct Folded: Sendable, Equatable, Codable {
        public struct Remainder: Sendable, Equatable, Codable {
            public var charge: Double
            public var onMind: Double
            public var at: Date

            func decayed(to later: Date, depth: Depth) -> Remainder {
                let elapsed = max(0, later.timeIntervalSince(at))
                return Remainder(charge: charge * pow(0.5, elapsed / depth.halfLife),
                                 onMind: onMind * pow(0.5, elapsed / Depth.now.halfLife), at: max(at, later))
            }
        }

        public var count: Int
        public var sumMoved: Double
        public var sumMagnitude: Double?
        public var since: Date
        public var movedDays: [Date]?
        public var remainder: Remainder?

        public var magnitude: Double { sumMagnitude ?? abs(sumMoved) }

        public init(count: Int, sumMoved: Double, sumMagnitude: Double? = nil, since: Date, movedDays: [Date]? = nil,
                    remainder: Remainder? = nil) {
            self.count = count
            self.sumMoved = sumMoved
            self.sumMagnitude = sumMagnitude
            self.since = since
            self.movedDays = movedDays
            self.remainder = remainder
        }

        private enum CodingKeys: String, CodingKey { case count, sumMoved, sumMagnitude, since, movedDays, remainder }

        public init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            let count = try values.decode(Int.self, forKey: .count)
            guard count >= 0 else {
                throw DecodingError.dataCorruptedError(forKey: .count, in: values,
                    debugDescription: "A folded movement count cannot be negative")
            }
            self.init(count: count, sumMoved: try values.decode(Double.self, forKey: .sumMoved),
                      sumMagnitude: try values.decodeIfPresent(Double.self, forKey: .sumMagnitude),
                      since: try values.decode(Date.self, forKey: .since),
                      movedDays: try values.decodeIfPresent([Date].self, forKey: .movedDays),
                      remainder: try values.decodeIfPresent(Remainder.self, forKey: .remainder))
        }
    }

    func remainder(at now: Date) -> Folded.Remainder {
        folded?.remainder?.decayed(to: now, depth: depth) ?? Folded.Remainder(charge: 0, onMind: 0, at: now)
    }

    mutating func fold(_ gone: Moment, at now: Date) {
        let calendar = Calendar.current
        let days = Dictionary(((folded?.movedDays ?? []) + [gone.at]).map { (calendar.startOfDay(for: $0), $0) },
                              uniquingKeysWith: max).values.sorted()
        let at = max(now, folded?.remainder?.at ?? now)
        var left = remainder(at: at)
        left.charge += movementCharge(gone, at: at)
        left.onMind += onMind(gone, at: at)
        let count = folded?.count ?? 0
        folded = Folded(count: count < Int.max ? count + 1 : Int.max, sumMoved: (folded?.sumMoved ?? 0) + gone.moved,
                        sumMagnitude: (folded?.magnitude ?? 0) + abs(gone.moved),
                        since: min(folded?.since ?? gone.at, gone.at), movedDays: days, remainder: left)
    }

    mutating func absorbFolded(of other: Self) {
        guard let incoming = other.folded else { return }
        guard let existing = folded else {
            folded = incoming
            return
        }
        let total = existing.count.addingReportingOverflow(incoming.count)
        let left: Folded.Remainder?
        if let at = [existing.remainder?.at, incoming.remainder?.at].compactMap({ $0 }).max() {
            let mine = remainder(at: at), theirs = other.remainder(at: at)
            left = Folded.Remainder(charge: mine.charge + theirs.charge, onMind: mine.onMind + theirs.onMind, at: at)
        } else { left = nil }
        folded = Folded(count: total.overflow ? Int.max : total.partialValue, sumMoved: existing.sumMoved + incoming.sumMoved,
                        sumMagnitude: existing.magnitude + incoming.magnitude, since: min(existing.since, incoming.since),
                        movedDays: Array(Set((existing.movedDays ?? []) + (incoming.movedDays ?? []))).sorted(), remainder: left)
    }
}
