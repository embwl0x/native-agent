import Dispatch
import Synchronization
// Blueprint: | `ParallelMap.swift` | `Array.inParallel`: a pure read of every element across the cores, in order; a short array is read in place |

extension Array where Element: Sendable {
    func inParallel<Read: Sendable, Failure: Error>(_ read: @Sendable (Element) throws(Failure) -> Read) throws(Failure) -> [Read] {
        let batch = 64
        guard count > batch else { return try map(read) }
        let parts = Mutex<[Int: Result<[Read], Failure>]>([:])
        DispatchQueue.concurrentPerform(iterations: (count + batch - 1) / batch) { part in
            let elements = self[part * batch..<Swift.min((part + 1) * batch, count)]
            let values = Result { () throws(Failure) -> [Read] in try elements.map(read) }
            parts.withLock { $0[part] = values }
        }
        var whole: [Read] = []
        for part in parts.withLock({ $0 }).sorted(by: { $0.key < $1.key }) { whole += try part.value.get() }
        return whole
    }
}
