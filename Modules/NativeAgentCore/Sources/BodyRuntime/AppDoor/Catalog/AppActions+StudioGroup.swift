import NativeAgentCore
import PersistenceCore
import SenseCore
import MacNerves
import NativeAgentShared
import DeskCore
import Foundation
import ProviderRouting
import MindCore
// Blueprint: | `AppActions+StudioGroup.swift` | Studio action declarations |

extension AppActions {
    static func studioGroup() -> [AppAction] {
        let senseWays: [DoorActionArguments.Way] = [.init("inspect", fixed: ["show": .string("material")], without: ["trial_id", "digest"]),
            .init("try", ["code"], without: ["trial_id", "digest", "show"]),
            .init("save trial", ["trial_id", "digest"], fixed: ["keep": .bool(true)],
                  without: ["code", "show", "place", "why", "apps"] + AbilityStore.partKeys.sorted())]
        let check: JSONValue = .array([.string("<dispatch_receipt_id>")])
        let colors = BoardDocument.PaintColor.acceptedNames.joined(separator: "|")
        let colorTypes = BoardPainter.colorElementTypes.joined(separator: "|")
        let kinds = BoardPainter.shapeKinds.joined(separator: "|")
        return [
        AppAction("make.add", "make", """
            Save files or words. Optional checked takes this turn’s script reads. Copy checked keys or give dispatch_receipt_id \
            for chat.message or files.read text, adding #row (from 0) for trace.receipts or make.read evidence. \
            Use path, content with name or ref, or pane for a live view without checks. Same ref or path adds a version. from keeps sources, changed describes edits. \
            I keep pointers and infer extensions. HTML paths include local assets, gaps in left_out. of defaults to the version I saw this turn. \
            A later user edit stops me. piece.put edits one part. for names a Desk handle, day or reason.
            """,
                  [.optional("path"), .optional("content"), .optional("name"), .optional("pane"), .optional("ref", .thing(StudioPiece.self)), .optional("of", .number), .optional("prompt"), .optional("model"), .optional("for"),
                   .optional("from", .strings), .optional("changed"), .optional("checked", .strings)], answers: PieceAdded.self,
                  ways: [.init("file", ["path"], without: ["pane", "content"], sample: ["checked": check]),
                         .init("words", ["content", "name"], without: ["pane", "path"], sample: ["checked": check]),
                         .init("revision", ["content", "ref"], without: ["pane", "path"], sample: ["checked": check]),
                         .init("live", ["pane"], without: ["checked", "path", "content"])],
                  topics: [("film", """
                      A film is name.reel, {board:1,title,elements:[{id,type:place,text,seconds,piece?},…,{id,type:sound,piece,at}]}: it plays \
                      at once, a place without a take as its words.
                      """), ("board", """
                      A whiteboard is name.board, the whole document each version: \
                      {board:1,elements:[{id,type,…}]}; shape x,y,w,h,text,\
                      kind:\(kinds); text x,y,text,size:title|large|body|small; container (a section) x,y,w,h,text; arrow from,to \
                      (ids),label?; stroke x,y,points:[x0,y0,…] from x,y,width. For \(colorTypes), color is \(colors).
                      """), ("view", """
                      An HTML page runs no script on the shelf: a small tool is a view, name.view, {board:1,view:{title,face or code,reads,keys},\
                      elements:[{id,type:row,title,value},{id,type:setting,value},…]}, as pane.show takes them. Its code runs in the pane's own sandbox, \
                      with rows, paragraphs and marks in input.contents and what was set in input.controls. pane.show {view:"face", id:"<ref>"} opens it.
                      """)],
                  tool: "make_studio", input: verb("add"), versionExempt: true),
        AppAction("piece.put", "desk", """
            Put one part in a piece, or change one it has; everything else in it stays. ref is the piece, left out it is the table; ids come from make.read \
            {ref} or page:desk. Without type, edit by id (absent: not_found). With type, add (occupied id: exists); after is the id it goes below, or top. \
            When another hand changed the part, over says whose and what it was. if_text requires the exact words read. A new part without id gets one.
            """,
                  [.optional("ref", .thing(StudioPiece.self)), .optional("id"), .optional("type", .options("row", "paragraph", "setting", "mark", "picture", "shape", "text", "container", "arrow", "stroke", "place", "sound")),
                   .optional("value", .any), .optional("column"), .optional("cells", .any), .optional("title"), .optional("detail"), .optional("caption"), .optional("crossed", .boolean),
                   .optional("x", .number), .optional("y", .number), .optional("w", .number), .optional("h", .number), .optional("text"), .optional("if_text"), .optional("color"),
                   .optional("kind"), .optional("size"), .optional("from"), .optional("to"), .optional("fromSide"), .optional("toSide"), .optional("label"), .optional("points", .numbers), .optional("width", .number), .optional("item"), .optional("piece"),
                   .optional("seconds", .number), .optional("in", .number), .optional("at", .number), .optional("level", .number), .optional("beside"), .optional("after"), .optional("under"), .optional("inside"), .optional("cluster", .list), .optional("gap", .number)], answers: PieceChange.self,
                  ways: [.init("edit", ["id"], sample: ["ref": .string("<ref>"), "column": .string("<heading>"), "value": .string("<cell>")]),
                         .init("add", ["type"], sample: ["type": .string("paragraph"), "ref": .string("<ref>"), "text": .string("<words>")])],
                  topics: [
                      ("table", "A row takes cells as a list or by column name. Edit a cell with id, column and value."),
                      ("document", "Use paragraph or mark (a checkbox line) with text."),
                      ("view", "Use setting (value, only what its control takes), row (title, detail, value, cells), paragraph, mark or picture (piece)."),
                      ("film", """
                          A place takes text, seconds, piece (the take, <ref> or <ref>@<n>), in and level. A sound takes piece, at, seconds, in and level. \
                          in is the start in the take, level from 0 to 1.
                          """),
                      ("board", """
                          A shape, text or container uses x,y or one anchor: beside (right of an id), after or under (below an id), inside (a container id), or cluster (1–32 \
                          ids to wrap in a container or place below). gap is 0–400 points, 24 when left out. Only absolute \
                          shapes and containers need w,h. An anchored put returns its x,y,w,h. Arrow needs from,to. Stroke needs \
                          x,y,points. A card is a shape with item (a Desk number) or piece; it draws itself. A plain shape's kind is \(kinds). \
                          For \(colorTypes) without an item or piece link, color is \(colors).
                          """)],
                  tool: "piece_change", input: verb("put"), versionExempt: true),
        AppAction("piece.cross", "desk", """
            Cross off one part of a piece, the table when ref is left out: a mark, a view's row, or a Desk card through desk.close; crossed names the end \
            state, without it the mark toggles. if_text requires the exact words it was read with.
            """, [.optional("ref", .thing(StudioPiece.self)), .required("id"), .optional("crossed", .boolean), .optional("if_text")], answers: PieceChange.self,
                  tool: "piece_change", input: verb("cross"), versionExempt: true),
        AppAction("piece.remove", "desk", """
            Take one part out of a piece, the table when ref is left out; an element's arrows go with it. if_text requires the exact words it was read with
            """, [.optional("ref", .thing(StudioPiece.self)), .required("id"), .optional("if_text")], answers: PieceChange.self,
                  tool: "piece_change", input: verb("remove"), versionExempt: true),
        AppAction("make.remove", "make", "Trash all versions. of is the newest I saw. Later hand edits stay. Put back with undo by receipt.",
                  [.required("ref", .thing(StudioPiece.self)), .optional("of", .number)], answers: StudioPiece.self, subject: ["ref"],
                  tool: "make_studio", input: verb("remove"), versionExempt: true),
        AppAction("make.read", "make", """
            Read ref (default newest; table is the Desk table): purpose, newest 12 versions, uses, takes, user comments, parts with ids and hands, \
            film times. Or find by name, file, prompt, kind or time across every version. page:make pages the shelf. \
            evidence:"ref@n" checks saved reads now. Scripts get evidence rows with state and value. from resumes parts or evidence.
            """,
                  [.optional("ref", .thing(StudioPiece.self)), .optional("from", .integer), .optional("find"), .optional("kind", .options(MakeStudio.kinds)),
                   .optional("since"), .optional("until"), .optional("evidence")], answers: PieceReading.self,
                  ways: [.init("newest", without: ["evidence"]), .init("piece", ["ref"], without: ["evidence"]),
                         .init("search", ["find"], without: ["evidence"]),
                         .init("checks", ["evidence"], without: ["ref", "find", "kind", "since", "until"], sample: ["evidence": .string("<ref>@1")])],
                  brief: "ref defaults to newest. find searches older versions too", tool: "make_studio", input: verb("read"), read: true),
        AppAction("make.export", "make", """
            Export \(LeavingFormat.guide). Doc images fixed at add (![alt](piece:<ref>) or nearby file). \
            Omit for original or playable film. reply.attach takes ref and format. For slides use mac.apps
            """,
                  [.required("ref", .thing(StudioPiece.self)), .optional("format", .options(LeavingFormat.names)), .optional("version", .integer)],
                  answers: StudioPiece.self,
                  subject: ["ref"], tool: "make_studio", input: verb("export"), versionExempt: true),
        AppAction("reply.attach", "chat", """
            Attach a picture or file to this reply. For ref: \(LeavingFormat.guide). \
            A file goes on Make under its path or as ref’s next version. from keeps sources, changed says what changed
            """,
                  [.optional("ref", .thing(StudioPiece.self)), .optional("format", .options(LeavingFormat.names)), .optional("version", .integer), .optional("image"), .optional("path"),
                   .optional("from", .strings), .optional("changed")], answers: ReplyAttached.self,
                  ways: [.init("piece", ["ref"], without: ["image", "path", "from", "changed"], sample: ["format": .string(Reel.leavesAs)]),
                         .init("picture", ["image"], without: ["ref", "path", "format", "version", "from", "changed"]),
                         .init("file", ["path"], without: ["image", "format", "version"]),
                         .init("revision", ["path", "ref"], without: ["image", "format"])],
                  warn: "image is a picture ID from the last 7 days. path takes a file (workspace unless Full Mac) or sheet://…/N or /all.",
                  tool: "make_studio", input: verb("attach"), versionExempt: true, voice: true),
        AppAction("sense.make", "chat", """
            \(DoorActionArguments.choices(senseWays))
            Learn a Mac app, Chrome site or file format from the last read or place. Start with mac.look, chrome.snapshot or files.read. \
            Plain text: files.read. Web: web.read. Watch folders with ability.save and file.changed:<path>. \
            code is complete sense.js (kit: Contents/Resources/Senses). keep:true with code saves on success.
            """,
                  [.optional("code"), .optional("trial_id"), .optional("digest"), .optional("keep", .boolean), .optional("place"), .optional("why"), .optional("show"), .optional("apps", .list), .optional("reach", .fromOwner), .optional("wake", .list), .optional("face", .fromOwner),
                      .optional("resident", .boolean), .optional("learned", .any), .optional("choices", .any)], answers: SenseMade.self,
                  ways: senseWays,
                  capabilities: [.appDataWrite, .safeRead, .toolCall], warn: """
                      apps declares bundle ids for sense.apps.read({bundle_id,dictionary:true}) or read-only Apple Events using event_class, event_id and \
                      parameters. Standard core getd/cnte/doex events are reads; other events are writes and need a write declaration.
                      """, tool: "sense_make",
                  readWhen: ["show": .string("material"), "trial_id": .null, "digest": .null], lifecycle: .change,
                  schema: arguments("sense_make", AbilityStore.partArgumentSchemas.merging(["code": ToolSchema.strSchema(), "trial_id": ToolSchema.strSchema(),
                      "digest": ToolSchema.strSchema(),
                      "apps": .object(["type": .string("array"), "items": .object(["type": .string("string")])]),
                    "keep": .object(["type": .string("boolean")]), "place": ToolSchema.strSchema(), "why": ToolSchema.strSchema(), "show": ToolSchema.strSchema(
                        )]) { owned, _ in owned })).holding(.others("sense", at: ["place"])),
        AppAction("sense.versions", "senses", "Read a sense's versions; current and retained", [.required("sense_id", .thing(SenseEntry.self))], answers: SenseVersions.self, subject: ["sense_id"], tool: "sense_lifecycle",
            input: ["verb": .string("versions")], read: true),
        AppAction("sense.quarantine", "chat", "Turn a sense off; keeps its current and previous versions", [.required("sense_id", .thing(SenseEntry.self)), .required("version", .integer)], answers: SenseEntry.self,
            subject: ["sense_id"], tool: "sense_lifecycle", input: ["verb": .string("quarantine")], revision: 2, lifecycle: .change),
        AppAction("sense.restore", "chat", "Turn the selected sense version back on", [.required("sense_id", .thing(SenseEntry.self))], answers: SenseEntry.self, subject: ["sense_id"], tool: "sense_lifecycle",
            input: ["verb": .string("restore")], revision: 2, lifecycle: .restore),
        AppAction("sense.drop", "chat", "Delete a sense for good; its run statistics too", [.required("sense_id", .thing(SenseEntry.self))], answers: SenseEntry.self, subject: ["sense_id"], irreversible: true,
            capabilities: [.appDataWrite, .safeRead, .toolCall], tool: "sense_lifecycle", input: ["verb": .string("drop")], revision: 2,
            lifecycle: .drop),
        ]
    }
}
