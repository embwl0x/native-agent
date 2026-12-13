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
    static let checkUpdatesField = DoorFieldDescriptor.bool("check_updates", "List macOS software updates instead of system information; never installs anything.")
    static let appField = DoorFieldDescriptor.string("app", """
        Exact installed app name or full .app path; read CFBundleShortVersionString and build directly without launching it.
        """)
    static let speedTestField = DoorFieldDescriptor.bool("speed_test", """
        Only on request: measure internet upload/download and responsiveness for at most 20 seconds; uses bandwidth. Omit for \
        an ordinary system read.
        """)
    static let personField = DoorFieldDescriptor.bool("person", """
        Only read whether the user is here and how long since their own input; instant, nothing else is read.
        """)
    static let listeningField = DoorFieldDescriptor.bool("listening", """
        Only list the local TCP ports processes are listening on, each with its pid and process name; no network request is made.
        """)
    static let portField = DoorFieldDescriptor.int("port", "Only read which process is listening on this local TCP port.", minimum: 1, maximum: 65_535)
    static let doorFields: [DoorFieldDescriptor] = [checkUpdatesField, appField, speedTestField, personField, listeningField, portField]

    let checkUpdates: Bool?
    let app: String?
    let speedTest: Bool?
    let person: Bool?
    let listening: Bool?
    let port: DoorNumberLiteral?

    init(door: inout DoorObjectDecoder) throws(DoorDecodeError) {
        checkUpdates = try door.bool(Self.checkUpdatesField)
        app = try door.string(Self.appField)
        speedTest = try door.bool(Self.speedTestField)
        person = try door.bool(Self.personField)
        listening = try door.bool(Self.listeningField)
        port = try door.numberLiteral(Self.portField)
    }

    var wire: [String: JSONValue] {
        var fields: [String: JSONValue] = [:]
        fields[Self.checkUpdatesField.name] = checkUpdates.map(JSONValue.bool)
        fields[Self.appField.name] = app.map(JSONValue.string)
        fields[Self.speedTestField.name] = speedTest.map(JSONValue.bool)
        fields[Self.personField.name] = person.map(JSONValue.bool)
        fields[Self.listeningField.name] = listening.map(JSONValue.bool)
        fields[Self.portField.name] = port?.wire
        return fields
    }
}

extension MacActions {
    static func locationActions() -> [ActionDescriptor] {
        [
            ActionDescriptor(MacNoArgs.self,
                name: "mac_location",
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
                name: "location_read",
                run: { context, _ in
                    try await context.client.dispatchUserLocation(invocation: context.invocation)
                }, toolClass: .read, capabilities: [.toolCall],
                description: "Read a fresh paired-iPhone observation or this Mac's fix, with source and age. Without a device fix, read the user's saved home or time zone. A time zone alone leaves the location unknown."
            ),
        ]
    }

    static func systemActions() -> [ActionDescriptor] {
        [
            ActionDescriptor(MacVolumeArgs.self,
                name: "mac_volume",
                availability: .system, run: MacVolumeArgs.local,
                toolClass: .write, reach: .person,
                description: """
                    Read or change this Mac's output volume and mute state directly; no screen or guide read is needed. With no args, read only. \
                    Set level, adjust by signed percentage points, or set muted; returns the observed level and mute state.
                    """
            ),
            ActionDescriptor(MacSystemInfoArgs.self,
                name: "system_info",
                availability: .system, run: MacSystemInfoArgs.local,
                toolClass: .read, reach: .person, capabilities: [.toolCall],
                description: """
                    Read this Mac's system, named disk capacity (disk: Data at /System/Volumes/Data; system_disk: sealed System at /), memory, \
                    top five CPU/memory processes, battery, local network addresses, connected macOS VPN services, Wi-Fi SSID and whether the \
                    user is here directly; unavailable fields are labeled. With person:true, only read whether the user is here: {here, \
                    idle_seconds} from their own input (mine never counts), away after 300 seconds idle, here null while unknown. Ordinary \
                    system reads send no network probes. Only when requested, speed_test:true measures upload/download and responsiveness with \
                    networkQuality, limited to 20 seconds and using internet bandwidth. With app, only read that installed app's bundle version \
                    by exact name or full .app path from the Mac's app index. With check_updates:true, only list available macOS software \
                    updates, read-only with a 30-second deadline; this does not check NativeAgent or App Store apps. With listening:true, only \
                    list the local TCP ports processes are listening on with pid and process name; with port, only that port's owner. Use \
                    app, check_updates, speed_test or listening/port separately. No app opening, screen or guide read is needed. Available only when Full Mac system access is active.
                    """
            ),
        ]
    }
}
