import Foundation
import NativeAgentCore
import PersistenceCore
// Blueprint: | `OwnedProgramRunning.swift` | Authored program execution port |

public protocol OwnedProgramRunning: Sendable {
    func run(_ program: OwnedProgram, input: JSONValue?, preview: Bool,
             replay: OwnedProgramRunner.Replay?, host: any OwnedProgramHostProfile, execution: OwnedProgramExecution) async -> JSONValue
}
