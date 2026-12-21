import Foundation
import SenseCore
// Blueprint: | `DoctorAutoRunLoop.swift` | Run the configured Doctor pass and report its saved outcome; a run refused admission is busy |

struct DoctorRunInFlight: Error {}

public struct DoctorAutoRunLoop: LoopRunner {
    public let loopId: String = "doctor_auto_run"
    public let wake: OrganWake
    public var needsAgent: Bool { true }
    private let configuration: AutoDoctorConfig
    private let runAndPersist: @Sendable () async throws -> [CheckResult]

    public init(
        interval: TimeInterval,
        configuration: AutoDoctorConfig = .init(),
        runAndPersist: @escaping @Sendable () async throws -> [CheckResult]
    ) {
        self.wake = .every(interval)
        self.configuration = configuration
        self.runAndPersist = runAndPersist
    }

    public func tickOutcome() async -> LoopTickOutcome {
        if let error = configuration.readError { return .failed(error: error) }
        guard configuration.enabled != false else { return .off("auto doctor disabled") }
        do {
            let results = try await runAndPersist()
            guard !results.isEmpty else {
                return .skipped(reason: "no Doctor checks ran: none produced a result")
            }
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
