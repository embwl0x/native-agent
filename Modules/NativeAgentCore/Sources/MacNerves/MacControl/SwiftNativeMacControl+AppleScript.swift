import Foundation
import NativeAgentCore
import PersistenceCore
// Blueprint: | `SwiftNativeMacControl+AppleScript.swift` | Authorized AppleScript execution and effect receipts |

extension SwiftNativeMacControl {
    func handleAppleScript(_ body: [String: JSONValue], context: MacOperationContext) async throws -> MacControlResult {
        guard let script = body["script"]?.stringValue, !script.isEmpty else {
            throw MacControlError.missingField("script")
        }
        guard let bundle = body["bundle_id"]?.stringValue, !bundle.isEmpty else {
            return MacAppActGate.unavailable("this call names no bundle_id", next: "Give the bundle_id of the app the script drives")
                .result(action: "applescript")
        }
        let args: JSONValue = .object(["bundle_id": .string(bundle), "script": .string(script),
            "read_only": body["read_only"] ?? .bool(false), "launch": body["launch"] ?? .bool(true)])
        let started = now()
        let result: JSONValue
        do {
            enum Lifetime: Sendable { case finished(JSONValue), takenOver, unwatched }
            let adapter = appleScriptAdapter, store = attentionStore, binding = context.driver
            let finished: JSONValue? = try await ScriptedInputSources.during { try await withThrowingTaskGroup(of: Lifetime.self) { group in
                group.addTask { .finished(try await adapter.callAppReportingScriptStop(args, targets: [bundle: "write"], context: context)) }
                if let binding {
                    group.addTask {
                        for await _ in await store.driverChanges() where !binding.allowsEmission(context: context) { return .takenOver }
                        return .unwatched
                    }
                }
                while let next = try await group.next() {
                    switch next {
                    case .finished(let output): group.cancelAll(); return output
                    case .takenOver: group.cancelAll(); return nil
                    case .unwatched: continue
                    }
                }
                return nil
            } }
            guard let finished else {
                return MacControlResult(
                    ok: false, action: "applescript",
                    output: .object(["script": .string(String(script.prefix(200))), "status": .string("yielded_to_user"),
                                     "effects": .string("unknown"),
                                     "guidance": .string("""
                                         The user took the Mac back while the script ran, so it was stopped; what it already did is unknown. Look before \
                                         running it again.
                                         """)]),
                    error: MacAttentionSessionStore.driverRefusal(context: context),
                    durationMs: Int(now().timeIntervalSince(started) * 1000), httpStatus: 409, verification: .unverified)
            }
            result = finished
        } catch let refusal as MacAppActRefusal {
            return refusal.result(action: "applescript")
        } catch var stopped as AppleScriptExecution.ScriptStopped {
            stopped.durationMs = Int(now().timeIntervalSince(started) * 1000)
            if operationStore == nil { return stopped.result }
            throw stopped
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return MacControlResult(
                ok: false,
                action: "applescript",
                output: .object(["script": .string(String(script.prefix(200)))]),
                error: "\(error)",
                durationMs: Int(now().timeIntervalSince(started) * 1000)
            )
        }
        let durationMs = Int(now().timeIntervalSince(started) * 1000)
        let refused = result.objectValue?["status"] == .string("denied")
            || result.objectValue?["state"] != nil && result.objectValue?["code"] != .int(0)
        return MacControlResult(
            ok: !refused,
            action: "applescript",
            output: result,
            error: refused ? result.objectValue?["reason"]?.stringValue ?? result.objectValue?["state"]?.stringValue : nil,
            durationMs: durationMs
        )
    }
}
