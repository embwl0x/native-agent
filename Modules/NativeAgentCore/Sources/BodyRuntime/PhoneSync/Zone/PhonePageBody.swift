import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `PhonePageBody.swift` | One page made ready for the phones: the Desk with its table drawn, or without the drawing when it can't be read or doesn't fit, and a page that can't go replaced by one that says why |

enum PhonePageBody {
    @concurrent static func make(_ id: String, _ snapshot: PartFaceSnapshot, studio: MakeStudio) async throws -> (text: String, isWhole: Bool) {
        var page = snapshot
        page.sourceEpoch = 0
        var isWhole = true
        if id == "desk" {
            page = withTable(page, text: nil)
            if page.status == .ready, let revision = page.face?.sections.compactMap(\.block).first(where: isTable)?.revision {
                do {
                    if let text = try fitting(id, withTable(page, text: tableDrawing(revision, studio: studio))) { return (text, true) }
                } catch {
                    isWhole = false
                    nativeLog("[iCloudBridge] the phone's table could not be drawn: %@", error.localizedDescription)
                }
            }
        }
        let refusal: PartCallError
        do {
            if let text = try fitting(id, page) { return (text, isWhole) }
            refusal = PartCallError(code: "face_budget_exceeded",
                                    message: "This page is too large for the iPhone. Open it on your Mac or reduce its page content.")
        } catch {
            refusal = PartCallError(code: "face_not_sent",
                                    message: "This page couldn't be made ready for the iPhone: \(error.localizedDescription). Open it on your Mac.")
        }
        let unavailable = PartFaceSnapshot(part: page.part, version: page.version, sourceEpoch: 0, status: .unavailable, face: nil,
                                           error: refusal, owed: page.owed, pageRevision: page.pageRevision)
        return (try ZoneThing.text(ZonePage(id, unavailable)), isWhole)
    }

    private static func fitting(_ id: String, _ page: PartFaceSnapshot) throws -> String? {
        do {
            let text = try ZoneThing.text(ZonePage(id, page))
            return text.utf8.count <= ZoneThing.bodyLimit ? text : nil
        } catch DeviceSyncError.payloadTooLarge { return nil }
    }

    private static func isTable(_ block: PartFace.Block) -> Bool {
        block.kind == "leaf" && block.leaf == BoardDocument.type
            && block.ref == BoardDocument.tableRef && block.key == "piece:" + BoardDocument.tableRef
    }

    private static func withTable(_ page: PartFaceSnapshot, text: String?) -> PartFaceSnapshot {
        guard page.status == .ready, var face = page.face else { return page }
        let leaves = face.sections.indices.filter { face.sections[$0].block.map(isTable) == true }
        guard let first = leaves.first else { return page }
        for index in leaves { face.sections[index].block?.text = index == first ? text : nil }
        return PartFaceSnapshot(part: page.part, version: page.version, sourceEpoch: page.sourceEpoch, status: page.status, face: face,
                                error: page.error, owed: page.owed, levers: page.levers, keyLevers: page.keyLevers, pageRevision: page.pageRevision)
    }

    private static func tableDrawing(_ revision: String, studio: MakeStudio) throws -> String {
        guard let number = Int(revision), number >= 0 else {
            throw PartCallError(code: "table_revision_invalid", message: "The Table drawing has an invalid revision.")
        }
        let ref = BoardDocument.tableRef
        let board: BoardDocument
        if number == 0 { board = BoardDocument() }
        else {
            guard let version = try studio.readMeta(ref)?.versions.first(where: { $0.n == number }) else {
                throw PartCallError(code: "table_revision_unavailable", message: "The Table drawing revision is unavailable.")
            }
            board = try studio.board(ref, version)
        }
        let words: Set<String> = ["id", "type", "text", "color", "kind", "size", "from", "to", "fromSide", "toSide", "label", "stroke"]
        let numbers: Set<String> = ["x", "y", "w", "h", "width"]
        let elements = board.elements.map { element in
            var fields: [String: PartFace.Value] = [:]
            for (key, value) in element.fields {
                if words.contains(key), case .string(let text) = value {
                    fields[key] = .string(NativeAppSecretRedactor.redactText(text))
                } else if numbers.contains(key), value.doubleValue != nil {
                    fields[key] = value
                } else if key == "crossed", case .bool = value {
                    fields[key] = value
                }
            }
            if element.type == "stroke" { fields["points"] = .array(element.numbers.map(PartFace.Value.double)) }
            return PartFace.Value.object(fields)
        }
        let drawing = PartFace.Value.object(["board": .int(1), "marks": .int(1), "elements": .array(elements)])
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return String(decoding: try encoder.encode(drawing), as: UTF8.self)
    }
}
