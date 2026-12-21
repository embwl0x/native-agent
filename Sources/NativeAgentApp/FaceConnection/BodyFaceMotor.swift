import Foundation
import BodyRuntime
import NativeAgentCore
import NativeAgentShared
import Synchronization
// Blueprint: | `BodyFaceMotor.swift` | Connection-held motor acknowledgments and driving feedback for the separate face; pointer notes cross at most one per 16 ms |

enum BodyFaceMotor {
    @concurrent static func connect(_ connection: UUID, acts: FaceActRouter) async {
        let notes = PointerNotes()
        let (wakes, writer) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        Task {
            for await _ in wakes {
                while let point = notes.next() {
                    let sent = ContinuousClock.now
                    do { try await acknowledge(.agentPointerMoved(point), connection: connection, acts: acts) }
                    catch { ModuleLog.app("[face] pointer feedback failed: %@", error.localizedDescription) }
                    try? await Task.sleep(until: sent + .milliseconds(16))
                }
            }
        }
        PersonOnlyWindows.installRenderer(connection: connection, motor: .init(
            prepare: { operation, point, driver in
                try await acknowledge(.passPointerThrough(operation: operation, x: point.x, y: point.y,
                    driver: driver.map { .init(session: $0.session, turn: $0.turn) }), connection: connection, acts: acts)
            }, restore: { operation in
                try await acknowledge(.restorePointerInteraction(operation: operation), connection: connection, acts: acts)
            }, stepAside: { driver in
                try await acknowledge(.stepAside(driver: driver.map { .init(session: $0.session, turn: $0.turn) }), connection: connection, acts: acts)
            }, pointer: { point, pressed in
                notes.note(.init(x: point.x, y: point.y, pressed: pressed, name: nil, driver: nil))
                writer.yield()
            }, mark: { mark in
                try await acknowledge(.agentMarked(mark), connection: connection, acts: acts)
            }, keyboard: {
                do { try await acknowledge(.checkKeyboard, connection: connection, acts: acts) }
                catch let held as WireFailure where held.code == "person_keyboard_held" {
                    throw PersonOnlyWindows.MotorFailure(detail: PersonOnlyWindows.keyboardRefusal)
                }
            }, disconnected: { writer.finish() }))
    }

    private static func acknowledge(_ call: FaceCall, connection: UUID, acts: FaceActRouter) async throws {
        switch try await acts.call(call, renderer: connection) {
        case .acknowledged: return
        case .failed(let failure), .refused(let failure): throw failure
        case .cancelled: throw CancellationError()
        default: throw FaceWireError.invalidFeedOrder
        }
    }

    private final class PointerNotes: Sendable {
        private let queue = Mutex<[PointerPresentation]>([])

        func note(_ point: PointerPresentation) {
            queue.withLock { queue in
                if let last = queue.last, !last.pressed { queue[queue.count - 1] = point } else { queue.append(point) }
            }
        }

        func next() -> PointerPresentation? {
            queue.withLock { $0.isEmpty ? nil : $0.removeFirst() }
        }
    }
}
