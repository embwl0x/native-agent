// Blueprint: | `ToolContractWeight.swift` | Measure request tool schema bytes |

public enum ToolContractWeight {
    public struct Measurement: Sendable, Equatable {
        public let floorBytes: Int
        public let appendedBytes: Int

        public init(floorBytes: Int, appendedBytes: Int) {
            self.floorBytes = floorBytes
            self.appendedBytes = appendedBytes
        }

        public var wireBytes: Int { floorBytes + appendedBytes }
        /// nil rather than 0/0 when there is no tool material to divide.
        public var appendedShareOfWireBytes: Double? {
            wireBytes > 0 ? Double(appendedBytes) / Double(wireBytes) : nil
        }
    }

    public static func materialBytes(
        name: String, description: String, parameterBytes: Int
    ) -> Int {
        name.utf8.count + description.utf8.count + max(0, parameterBytes)
    }

}
