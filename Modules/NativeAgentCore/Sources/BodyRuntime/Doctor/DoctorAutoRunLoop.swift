import Foundation
import NativeAgentCore
import SenseCore
import PersistenceCore
// Blueprint: | `DoctorAutoRunLoop.swift` | Run the due Doctor measurement and persist its snapshot; a run refused admission is busy |

struct DoctorRunInFlight: Error {}

public struct DoctorAutoRunLoop: LoopRunner {
    public let loopId: String = "doctor_auto_run"
    public let wake: OrganWake
    public var needsAgent: Bool { true }
    private let configuration: AutoDoctorConfig
    private let runChecks: @Sendable () async throws -> [CheckResult]
    private let storage: @Sendable () async throws -> URL

    public init(
        interval: TimeInterval,
        configuration: AutoDoctorConfig = .init(),
        runChecks: @escaping @Sendable () async throws -> [CheckResult],
        storage: @escaping @Sendable () async throws -> URL = { defaultDoctorStorageDir() }
    ) {
        self.wake = .every(interval)
        self.configuration = configuration
        self.runChecks = runChecks
        self.storage = storage
    }

    public func tickOutcome() async -> LoopTickOutcome {
        if let error = configuration.readError { return .failed(error: error) }
        guard configuration.enabled != false else { return .off("auto doctor disabled") }
        do {
            let measuredAt = Date()
            let results = try await runChecks()
            guard !results.isEmpty else {
                return .skipped(reason: "no Doctor checks ran: none produced a result")
            }
            let dir = try await storage()
            let formatter = ISO8601DateFormatter()
            try await DoctorReadout.persistDoctorSnapshot(
                results, to: dir.appendingPathComponent("latest.json"),
                runAt: formatter.string(from: Date()), measuredAt: formatter.string(from: measuredAt))
            return .completed(result: "doctor snapshot persisted (\(results.count) check(s))")
        } catch is CancellationError {
            return .skipped(reason: "cancelled", healthNeutral: true)
        } catch is DoctorRunInFlight {
            return .busy("another Doctor run was in flight; no checks ran")
        } catch {
            FileHandle.standardError.write(Data("DoctorAutoRunLoop: tick failed: \(error)\n".utf8))
            return .failed(error: String(describing: error))
        }
    }
}

public func defaultDoctorStorageDir() -> URL {
    defaultDataRoot().appendingPathComponent("doctor", isDirectory: true)
}
