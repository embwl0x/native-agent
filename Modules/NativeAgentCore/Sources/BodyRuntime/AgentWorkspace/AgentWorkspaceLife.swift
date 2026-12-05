import Foundation
import MacNerves
import PersistenceCore
// Blueprint: | `AgentWorkspaceLife.swift` | Project Life tools and destinations |

enum AgentWorkspaceLife {
    static let destinations: [AgentWorkspaceDestination] = [
        .init(id: "music", title: "Music", summary: "What's playing, playback, playlists and the library.", tool: "music.now_playing"),
    ]

    static let readTools: Set<String> = [
        "music.now_playing", "music.search", "music.playlists", "music.library",
    ]

    static func room(for tool: String) -> String? {
        if tool == "mac_reminders_read" { return nil }
        if tool.hasPrefix("mac_calendar_") { return "calendar" }
        if tool.hasPrefix("mac_reminders_") { return "reminders" }
        return tool.hasPrefix("music.") ? "music" : nil
    }

    static func project(workspace: WorkspaceOperation, tool: String, input: [String: JSONValue], result: JSONValue, dataRoot: URL) async -> WorkspacePage {
        let row = JSONValue.objectOrEmpty(result)
        var native: [String: JSONValue] = ["status": row["status"] ?? (row["ok"] == .bool(false) ? .string("failed") : .string("ok"))]
        for key in ["connected", "detail", "fix", "reason", "failure_code", "error_code", "effects", "remedy", "hint", "next_call", "tap"] {
            native[key] = row[key] }
        if problem(row) != nil {
            native = row
            if native["status"] == nil { native["status"] = .string("failed") }
        }
        let required = ["music.search":"results","music.library":"tracks","music.playlists":"playlists"][tool]
        if let required, row[required]?.arrayValue == nil, problem(native) == nil, native["error"] == nil {
            native["status"] = .string("unavailable")
            native["error"] = .string("Music source did not supply its " + required + " array.")
        }
        if ["music.now_playing", "music.control"].contains(tool), problem(native) == nil, native["error"] == nil {
            let playback = tool == "music.control" ? row["now_playing"]?.objectValue : result.objectValue
            let track = playback?["track"]
            let explicitTrack = track == .null || track?.objectValue?["name"]?.trimmedString != nil
            if let failure = playback.flatMap(problem) {
                native["status"] = .string("failed")
                native["message"] = .string("Couldn't read what's playing: " + failure)
                native["source"] = result
            } else if playback?["playerState"]?.stringValue == nil || !explicitTrack {
                native["status"] = .string("unavailable")
                native["error"] = .string("Music source did not supply a playback state and explicit track.")
                native["source"] = result
            }
        }
        var items: [String: AgentWorkspaceItem] = [:], actions: [String: AgentWorkspaceButton] = [:]
        let tracks = (row["results"]?.arrayValue ?? []) + (row["tracks"]?.arrayValue ?? [])
        for (index,value) in tracks.enumerated() {
            let track = JSONValue.objectOrEmpty(value), key = "track:" + String(index)
            if let name = track["name"]?.trimmedString {
                items[key] = .init(title:name,content:.object(["who":track["artist"] ?? .null,"summary":track["album"] ?? .null]),actions:[])
                actions[key+":play"] = AgentWorkspaceActivity.effect("play",tool:"music.control",input:["action":.string("play"),"track":.string(name),"artist":track["artist"]
                    ?? .string("")])
            }
        }
        for (index,value) in (row["playlists"]?.arrayValue ?? []).enumerated() {
            let list = JSONValue.objectOrEmpty(value), key = "playlist:" + String(index)
            if let name = list["name"]?.trimmedString {
                items[key] = .init(title:name,content:value,actions:[])
                actions[key+":play"] = AgentWorkspaceActivity.effect("play",tool:"music.control",input:["action":.string("play"),"playlist":.string(name)])
            }
        }
        for verb in ["play","pause","stop","next","previous"] { actions[verb] = AgentWorkspaceActivity.effect(verb,tool:"music.control",input:["action":.string(verb)]) }
        actions["playlist"] = typed("playlist",tool:"music.control",input:["action":.string("play")],field:"playlist",effect:true)
        actions["track"] = typed("track",tool:"music.control",input:["action":.string("play")],field:"track",effect:true)
        actions["find"] = typed("find",tool:"music.search",field:"query")
        actions["playlists"] = AgentWorkspaceActivity.read("playlists",tool:"music.playlists",input:["limit":.int(24)])
        let failed = problem(native) != nil || native["error"] != nil
        return await WorkspaceReadout.project(workspace: workspace, input:.object(["mode":.string("music"),"tool":.string(tool),"state":.string(
            failed ? "unavailable" : "available"),
            "result":result,"failed":.bool(failed)]),dataRoot:dataRoot,items:items,actions:actions,native:native)
    }

    static func problem(_ row: [String: JSONValue]) -> String? {
        let reply = ToolResult(.object(row))
        guard !reply.hasReadEvidence() else { return nil }
        return AgentScreen.failureFace(.object(row))
    }

    private static func typed(_ label: String, tool: String, input: [String: JSONValue] = [:], field: String?, effect: Bool = false) -> AgentWorkspaceButton {
        .init(label: label, action: .perform(tool: tool, input: input, title: label, textField: field, isEffect: effect), needsText: field != nil)
    }
}
