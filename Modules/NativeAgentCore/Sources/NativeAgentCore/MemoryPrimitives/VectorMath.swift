import Accelerate
import Foundation
import NativeAgentShared

// Blueprint: | `VectorMath.swift` | Vector gates, saved vectors read back or said to be damaged, and attention thresholds. `CosineQuery` prepares one query for comparisons across a set of candidates |

private let nativeLog = ModuleLog(category: "VectorMath")

public enum VectorMath {
    public struct UnusableVector: Error, LocalizedError {
        public let reason: String
        public var errorDescription: String? { reason }
    }

    public static func requireUsable(_ vector: [Float], dimensions: Int? = nil) throws {
        if let dimensions, dimensions <= 0 || vector.count != dimensions {
            throw UnusableVector(reason: "Embedding has \(vector.count) dimensions; expected \(dimensions).")
        }
        guard !vector.isEmpty, vector.allSatisfy(\.isFinite), vector.contains(where: { $0 != 0 }) else {
            throw UnusableVector(reason: "Embedding must be nonempty, finite and nonzero.")
        }
    }

    public static func saved(_ data: Data, dimensions: Int? = nil) -> [Float]? {
        guard data.count % MemoryLayout<Float>.stride == 0 else { return nil }
        var values = [Float](repeating: 0, count: data.count / MemoryLayout<Float>.stride)
        _ = values.withUnsafeMutableBytes { unsafe data.copyBytes(to: $0) }
        do { try requireUsable(values, dimensions: dimensions) } catch { return nil }
        return values
    }

    public static func sayDamaged(_ count: Int, in owner: String) {
        guard count > 0 else { return }
        let note = "\(count) saved \(count == 1 ? "vector was" : "vectors were") damaged in \(owner); each is made again from its words"
        nativeLog("[vectors] \(note)")
        OrganPulse.record("saved_vectors", found: count, note: note)
    }

    package struct CosineQuery: Sendable {
        private let values: [Double]
        private let norm: Double
        private var scratch: [Double] = []

        package init(_ vector: [Float]?) {
            guard let vector, !vector.isEmpty else {
                values = []
                norm = 0
                return
            }
            values = vDSP.floatToDouble(vector)
            norm = vDSP.sumOfSquares(values).squareRoot()
        }

        package init(packed: Data) {
            var query: [Double] = []
            Self.widen(packed, into: &query)
            values = query
            norm = query.isEmpty ? 0 : vDSP.sumOfSquares(query).squareRoot()
        }

        private static func widen(_ packed: Data, into buffer: inout [Double]) {
            guard !packed.isEmpty else { return }
            if buffer.count != packed.count { buffer = [Double](repeating: 0, count: packed.count) }
            unsafe packed.withUnsafeBytes { bytes in
                unsafe vDSP_vflt8D(bytes.bindMemory(to: Int8.self).baseAddress!, 1, &buffer, 1, vDSP_Length(bytes.count))
            }
        }

        package mutating func score(packed: Data) -> Double {
            guard norm > 0, norm.isFinite, packed.count == values.count else { return 0 }
            Self.widen(packed, into: &scratch)
            return cosine(scratch)
        }

        package func score(_ candidate: [Float]?) -> Double {
            guard norm > 0, norm.isFinite, let candidate, candidate.count == values.count else { return 0 }
            return cosine(vDSP.floatToDouble(candidate))
        }

        private func cosine(_ right: [Double]) -> Double {
            let squared = vDSP.sumOfSquares(right)
            guard squared > 0, squared.isFinite else { return 0 }
            let value = vDSP.dot(values, right) / (norm * squared.squareRoot())
            return value.isFinite ? value : 0
        }
    }

    public static func cosine(_ a: [Float]?, _ b: [Float]?) -> Double {
        guard let a, let b, a.count == b.count else { return 0 }
        return CosineQuery(a).score(b)
    }

    public struct Crowd: Sendable {
        private let count: Double
        private let mean: Double
        private let squared: Double

        public init(_ values: [Double]) {
            let mean = values.isEmpty ? 0 : values.reduce(0, +) / Double(values.count)
            count = Double(values.count)
            squared = values.reduce(0.0) { $0 + ($1 - mean) * ($1 - mean) }
            self.mean = mean
        }

        public var deviation: Double { count > 0 ? (squared / count).squareRoot() : 0 }

        public func standout(_ value: Double, inPlaceOf own: Double?) -> Double? {
            guard count >= 3 else { return nil }
            guard let own else {
                guard value > mean else { return nil }
                return squared > 0 ? (value - mean) / deviation : .infinity
            }
            let delta = own - mean
            let otherMean = mean - delta / (count - 1)
            guard value > otherMean else { return nil }
            let variance = max(0, squared - delta * delta * count / (count - 1)) / (count - 1)
            return variance > 0 ? (value - otherMean) / variance.squareRoot() : .infinity
        }
    }

    public static func standout(_ values: [Double]) -> [Double?] {
        let crowd = Crowd(values)
        return values.map { crowd.standout($0, inPlaceOf: $0) }
    }

    public static func bestOfChance(among candidates: Int) -> Double {
        (2 * log(Double(max(1, candidates)))).squareRoot()
    }

    package static func isCrowd(_ candidates: Int) -> Bool { bestOfChance(among: candidates) >= 2 }

    public static func chanceBar(among candidates: Int) -> Double { 1 + bestOfChance(among: candidates) }
}
