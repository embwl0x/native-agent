import Foundation
import MacNerves
import PersistenceCore
// Blueprint: | `PicturesMade.swift` | What an image run answers: the picture files, what became of each one asked for, and where they are in Make |

struct PictureOutcome: Codable, Sendable {
    let made: Bool
    let onShelf: Bool?
    let ref: String?
    let version: Int?
    let path: String?
    let why: String?

    init(_ row: [String: JSONValue]) {
        made = row["made"] == .bool(true)
        onShelf = row["on_shelf"].map { $0 == .bool(true) }
        ref = row["ref"]?.stringValue
        version = row["version"]?.exactIntegerValue
        path = row["path"]?.stringValue
        why = row["why"]?.stringValue
    }
}

struct PictureFailure: Codable, Sendable {
    let index: Int?
    let stage: String?
    let path: String?
    let error: String

    init(_ row: [String: JSONValue]) {
        index = row["index"]?.exactIntegerValue
        stage = row["stage"]?.stringValue
        path = (row["path"] ?? row["sourcePath"])?.stringValue
        error = row["error"]?.stringValue ?? "The cause was not recorded."
    }
}

struct StudioInvitation: Codable, Sendable {
    let message: String
    let nextCall: DoorCall
}

struct PicturesMade: DoorAnswer {
    let images: [PictureFile]
    let ref: String?
    let pictures: [PictureOutcome]
    let failures: [PictureFailure]?
    let message: String?
    let detail: String?
    let provider: String?
    let model: String?
    let unmet: [String]?
    let revisedPrompts: [String]?
    let reply: String?
    let visionNote: String?
    let earlierLikeThis: JSONValue?
    let outputPath: String?
    let receiptPath: String?
    let nextCall: DoorCall?
    let studioInvitation: StudioInvitation?

    init(_ run: [String: JSONValue]) {
        let rows = (run["images"]?.arrayValue ?? []).compactMap(\.objectValue)
        images = rows.compactMap { row in
            row["path"]?.stringValue.map { path in
                PictureFile(path: path, mime: row["actualFormat"]?.stringValue.map { "image/" + $0 }, width: row["actualWidth"]?.exactIntegerValue,
                    height: row["actualHeight"]?.exactIntegerValue, byteSize: row["byteSize"]?.exactIntegerValue,
                    shown: row["visionNote"]?.stringValue.map { (row["shownToModel"] == .bool(true), $0) })
            }
        }
        pictures = (run["pictures"]?.arrayValue ?? []).compactMap(\.objectValue).map { PictureOutcome($0) }
        let lost = (run["failures"]?.arrayValue ?? []).compactMap(\.objectValue).map { PictureFailure($0) }
        failures = lost.isEmpty ? nil : lost
        ref = pictures.last { $0.onShelf == true }?.ref
        message = run["message"]?.stringValue
        detail = run["detail"]?.stringValue
        provider = run["provider"]?.stringValue
        model = run["model"]?.stringValue
        unmet = Self.unmet(in: rows)
        let revised = rows.compactMap { $0["revisedPrompt"]?.stringValue }
        revisedPrompts = revised.isEmpty ? nil : revised
        reply = run["codexReply"]?.stringValue
        visionNote = run["visionNote"]?.stringValue
        earlierLikeThis = run["earlier_like_this"]
        outputPath = lost.isEmpty ? nil : run["output_path"]?.stringValue
        receiptPath = run["receiptPath"]?.stringValue
        nextCall = ref.map { DoorCall("pane.show", ["view": .string("make"), "ref": .string($0)]) }
        studioInvitation = images.isEmpty ? nil : StudioInvitation(message: "Keep this in Studio? Open the work, then add your sentence.",
            nextCall: DoorCall("studio.journal", ["artifact_refs": .array(images.map { .string($0.path) }), "origin": .object(["kind": .string("project")])]))
    }

    static func unmet(in rows: [[String: JSONValue]]) -> [String]? {
        let missed = ["size", "format"].filter { key in rows.contains { $0[key + "Fulfillment"] == .string("not_fulfilled") } }
        return missed.isEmpty ? nil : missed
    }

    static func answer(_ run: [String: JSONValue]) throws -> JSONValue {
        try Self(run).answer(status: run["status"]?.stringValue, run.filter { ["reason", "error", "effects", "state"].contains($0.key) })
    }
}
