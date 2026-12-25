import NativeAgentCore
import PersistenceCore
// Blueprint: | `FileSystemActions+MachineAnswers.swift` | What the read of this Mac's state answers with |

package struct SystemInfo: DoorAnswer {
    package struct Volume: DoorAnswer {
        package let name: String
        package let path: String
        package let totalGb: Double
        package let usedGb: Double
        package let freeGb: Double
        package let percentUsed: Double
    }

    package struct Memory: DoorAnswer {
        package var totalMb: Int64
        package var freeMb: Int64?
        package var activeMb: Int64?
        package var inactiveMb: Int64?
        package var wiredMb: Int64?
        package var speculativeMb: Int64?
        package var compressorMb: Int64?
    }

    package struct Process: DoorAnswer {
        package let pid: Int64
        package let name: String
        package let cpuPercent: Double
        package let residentMemoryMb: Double
    }

    package struct TopProcesses: DoorAnswer {
        package let byCpu: [Process]
        package let byMemory: [Process]
        package let note: String
    }

    package struct Front: DoorAnswer {
        package let name: String?
        package let bundleId: String?
        package let pid: Int32
    }

    package struct Usage: DoorAnswer {
        package let pid: Int32
        package let name: String
        package var app: String?
        package var startedAt: String?
        package var mine: Bool?
        package var processes: Int?
        package var incomplete: Bool?
        package var cpuPercent: Double?
        package var footprintMb: Double?
        package var readBytes: UInt64?
        package var writtenBytes: UInt64?
        package var receivedBytes: UInt64?
        package var sentBytes: UInt64?
    }

    package struct BackupLoop: DoorAnswer {
        package let status: String
        package var checkStartedAt: String?
        package var lastCaptureCompletedAt: String?

        package init(status: String) { self.status = status }
    }

    package struct Battery: DoorAnswer {
        package var source: String?
        package var present: Bool?
        package var percent: Int?
        package var charging: Bool?
    }

    package struct Vpn: DoorAnswer {
        package let connected: Bool
        package let services: [String]
        package let note: String
    }

    package struct Wifi: DoorAnswer {
        package let ssid: String?
        package let interface: String?
        package let powerOn: Bool
        package let note: String
    }

    package struct SpeedTest: DoorAnswer {
        package let measurement: JSONValue
        package let note: String
    }

    package struct Network: DoorAnswer {
        package var localIp: [String]?
        package var primaryInterface: String?
        package var router: String?
        package var wifi: Wifi?
        package var wifiNote: String?
        package var vpn: Vpn?
        package var speedTest: SpeedTest?
    }

    package struct Listener: DoorAnswer {
        package let port: Int
        package let process: String
        package let pid: Int64
        package let address: String
    }

    package struct Person: DoorAnswer {
        package let here: Bool
        package let idleSeconds: Int
    }

    package struct ScreenLock: DoorAnswer {
        package let locked: Bool
    }

    package var macosVersion: String?
    package var uptimeSeconds: Int64?
    package var bootedAt: String?
    package var here: Bool?
    package var idleSeconds: Int?
    package var person: Person?
    package var battery: Battery?
    package var disk: Volume?
    package var systemDisk: Volume?
    package var memory: Memory?
    package var topProcesses: TopProcesses?
    package var front: Front?
    package var busy: [Usage]?
    package var sampleSeconds: Double?
    package var backupLoop: BackupLoop?
    package var network: Network?
    package var screenLock: ScreenLock?
    package var app: String?
    package var version: String?
    package var build: String?
    package var path: String?
    package var updates: String?
    package var listeners: [Listener]?
    package var unparsedRecords: Int?
    package var note: String?
    package var partialFailures: [String]?
}
