import Foundation
import MacNerves
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `MacActions+System.swift` | Location, volume and system information |

private struct MacVolumeArgs: MacWireArgs {
    static let levelField = DoorFieldDescriptor.int(
        "level", "Output volume percent (\(MacVolumeRequest.boundsText)); cannot combine with adjust.",
        minimum: MacVolumeRequest.percentRange.lowerBound, maximum: MacVolumeRequest.percentRange.upperBound)
    static let adjustField = DoorFieldDescriptor.int("adjust", "Signed percentage points (−100–100), e.g. −10 to turn it down.", minimum: -100, maximum: 100)
    static let mutedField = DoorFieldDescriptor.bool("muted", "true to mute, false to unmute; omit to preserve mute state.")
    static let doorFields: [DoorFieldDescriptor] = [levelField, adjustField, mutedField]

    let level: DoorNumberLiteral?
    let adjust: DoorNumberLiteral?
    let muted: Bool?

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        level = try door.numberLiteral(Self.levelField)
        adjust = try door.numberLiteral(Self.adjustField)
        muted = try door.bool(Self.mutedField)
        guard MacVolumeRequest.accepts(level: level != nil, adjust: adjust != nil) else {
            throw DoorDecodeError(path: "$.adjust", accepted: "omitted when level is given")
        }
    }

    var wire: [String: JSONValue] {
        var fields: [String: JSONValue] = [:]
        fields[Self.levelField.name] = level?.wire
        fields[Self.adjustField.name] = adjust?.wire
        fields[Self.mutedField.name] = muted.map(JSONValue.bool)
        return fields
    }
}

private struct MacSystemInfoArgs: MacWireArgs {
    static let checkUpdatesField = DoorFieldDescriptor.bool("check_updates", "List macOS software updates; never installs anything.")
    static let appField = DoorFieldDescriptor.string("app", """
        Exact installed app name or full .app path; read CFBundleShortVersionString and build directly without launching it.
        """)
    static let speedTestField = DoorFieldDescriptor.bool("speed_test", """
        Only on request: measure internet upload/download and responsiveness for at most 20 seconds; uses bandwidth. Omit for \
        an ordinary system read.
        """)
    static let personField = DoorFieldDescriptor.bool("person", """
        Whether the user is here and how long since their own input; instant.
        """)
    static let listeningField = DoorFieldDescriptor.bool("listening", """
        List the local TCP ports processes are listening on, each with its pid and process name; no network request is made.
        """)
    static let frontField = DoorFieldDescriptor.bool("front", "The frontmost app, bundle ID and PID, without reading the screen.")
    static let busyField = DoorFieldDescriptor.bool("busy", "Sample for ~1s. Show resource leaders by app tree, external transfers, my tree and my automatic backup loop.")
    static let processField = DoorFieldDescriptor.string("process", "Sample individual processes by app or process name substring, PID as text or * for all.")
    static let portField = DoorFieldDescriptor.int("port", "Which process is listening on this local TCP port.", minimum: 1, maximum: 65_535)
    static let doorFields: [DoorFieldDescriptor] = [checkUpdatesField, appField, speedTestField, personField, listeningField, portField,
                                                    frontField, busyField, processField]

    let checkUpdates: Bool?
    let app: String?
    let speedTest: Bool?
    let person: Bool?
    let listening: Bool?
    let port: DoorNumberLiteral?
    let front: Bool?
    let busy: Bool?
    let process: String?

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        checkUpdates = try door.bool(Self.checkUpdatesField)
        app = try door.string(Self.appField)
        speedTest = try door.bool(Self.speedTestField)
        person = try door.bool(Self.personField)
        listening = try door.bool(Self.listeningField)
        port = try door.numberLiteral(Self.portField)
        front = try door.bool(Self.frontField)
        busy = try door.bool(Self.busyField)
        process = try door.string(Self.processField)
    }

    var wire: [String: JSONValue] {
        var fields: [String: JSONValue] = [:]
        fields[Self.checkUpdatesField.name] = checkUpdates.map(JSONValue.bool)
        fields[Self.appField.name] = app.map(JSONValue.string)
        fields[Self.speedTestField.name] = speedTest.map(JSONValue.bool)
        fields[Self.personField.name] = person.map(JSONValue.bool)
        fields[Self.listeningField.name] = listening.map(JSONValue.bool)
        fields[Self.portField.name] = port?.wire
        fields[Self.frontField.name] = front.map(JSONValue.bool)
        fields[Self.busyField.name] = busy.map(JSONValue.bool)
        fields[Self.processField.name] = process.map(JSONValue.string)
        return fields
    }
}

extension MacActions {
    static func locationActions() -> [ActionDescriptor] {
        [
            ActionDescriptor(MacNoArgs.self,
                name: "mac_location", answers: PlaceFix.self,
                run: { context, _ in
                    try await context.client.dispatchMacLocation(invocation: context.invocation)
                },
                toolClass: .read, capabilities: [.toolCall],
                description: """
                    Read where this Mac is through Location Services. If permission is unavailable, ask through its ordinary permission card; never \
                    infer a city from timezone or network information.
                    """
            ),
            ActionDescriptor(MacNoArgs.self,
                name: "location_read", answers: PlaceFix.self,
                run: { context, _ in
                    try await context.client.dispatchUserLocation(invocation: context.invocation, device: context.turn[ICloudPhoneRoute.Sender.self])
                }, toolClass: .read, capabilities: [.toolCall],
                description: "Read a fresh paired-iPhone observation or this Mac's fix, with source and age. Without a device fix, read the user's saved home or time zone. A time zone alone leaves the location unknown."
            ),
        ]
    }

    static func systemActions() -> [ActionDescriptor] {
        [
            ActionDescriptor(MacVolumeArgs.self,
                name: "mac_volume", answers: VolumeLevel.self,
                availability: .system, run: MacVolumeArgs.local,
                toolClass: .write, reach: .person,
                description: """
                    Read or change this Mac's output volume and mute state directly; no screen or guide read is needed. With no args, read only. \
                    Set level, adjust by signed percentage points, or set muted; returns the observed level and mute state.
                    """
            ),
            ActionDescriptor(MacSystemInfoArgs.self,
                name: "system_info", answers: SystemInfo.self,
                availability: .system, run: { context, args in
                    let result = try await MacSystemInfoArgs.local(context, args)
                    guard case .object(var fields) = result, fields["busy"] != nil else { return result }
                    let backup = await OffDiskBackupRunner.activity(dataRoot: context.client.dataRoot)
                    fields["backup_loop"] = .object(try backup.fields())
                    return .object(fields)
                },
                toolClass: .read, reach: .person, capabilities: [.toolCall],
                description: """
                    Read macOS, disk (Data), system_disk (sealed System), memory, top five CPU/memory processes, power, local addresses, \
                    connected VPN services, Wi-Fi and user presence. partial_failures names gaps. No screen or guide needed. Full Mac system access required. \
                    Name any of these to read just those, together in one answer: front:true for the front app. busy:true for CPU, \
                    footprint, disk I/O, downloads and uploads by app, including my work. process filters by name or PID and shows \
                    individual processes. person:true for the user's own input (away after 300s). app for installed version. \
                    listening:true for TCP listeners or port for one. check_updates:true for macOS updates (30s). Only on request, speed_test:true adds networkQuality throughput and responsiveness (uses bandwidth, 20s). \
                    Other system reads send no probes.
                    """
            ),
        ]
    }
}
