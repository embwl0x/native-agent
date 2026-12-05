import MacNerves
// Blueprint: | `MacOperationContext+AgentDriver.swift` | Driver binding and explicit Mac context for agent operations. |

/// Hand the driver's settlement form to cleanup without relying on task inheritance.
package func withAgentMacDriver<Value>(_ mac: MacOperationContext, driver: MacDriverBinding?,
    operation: (MacOperationContext) throws -> Value) rethrows -> Value {
    var mac = mac
    mac.driver = driver
    return try operation(mac)
}

package func withAgentMacDriver<Value>(_ mac: MacOperationContext, driver: MacDriverBinding?,
    isolation: isolated (any Actor)? = #isolation,
    operation: (MacOperationContext) async throws -> Value) async rethrows -> Value {
    var mac = mac
    mac.driver = driver
    return try await operation(mac)
}

