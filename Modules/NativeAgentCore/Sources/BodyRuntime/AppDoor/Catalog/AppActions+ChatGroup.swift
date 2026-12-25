import MacNerves
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import DeskCore
import SenseCore
import Foundation
import ProviderRouting
import MindCore
// Blueprint: | `AppActions+ChatGroup.swift` | Chat action declarations |

extension AppActions {
    static let pageShow = AppAction("page.show", "*", "Show a Mac page or HUD chat and check it is in view", [.required("page"), .optional("item")],
        answers: HostChange.self, subject: ["page"], screen: true, tool: "interaction_act", input: composer("set_page"), rename: ["page": "value", "item": "choice"],
        proves: "page:visible")

    static func chatGroup() -> [AppAction] {
        [
        AppAction("chat.post", "chat", "Send the user a message; image, path or ref (a Make piece, with format for the file others open) sends one picture or file with it, after the words, to every door the message goes to; destinations says what each door got",
                  [.required("message"), .optional("session_id", .thing(ConversationEntry.self)), .optional("image"), .optional("path"), .optional("ref"), .optional("format", .options(LeavingFormat.names))],
                  answers: ChatPosted.self,
                  irreversible: true, toolClass: .write, capabilities: [.appDataWrite, .safeRead, .toolCall],
                  warn: "image is the ID of any picture you were shown in the last 7 days; path is one file inside the Trust workspace unless in Full Mac.",
                  tool: "chat_post", versionExempt: true, voice: true),
        AppAction("turn.record", "chat", """
                  Read a turn's record, as the app keeps it, never as anyone says it went: its steps with the outcomes their receipts gave \
                  (running, done, failed, dropped, unconfirmed, each with its words and start, elapsed seconds: so far for the running one, \
                  start to finish for a finished one; the \
                  newest 50, earlier_steps counting the rest), \
                  what is answering, started_at, ended_at, elapsed and moved_at (when the record last moved). turn: a turn id, by \
                  default this turn; a background turn's by its id. In a pane's reads it always reads the turn that shows the pane and \
                  hears turn.step
                  """, [.optional("turn")], answers: TurnReading.self,
                  brief: "Newest 50 steps by receipt. In a pane, always the turn showing it",
                  tool: "turn_record", read: true, looked: ["read_at", "elapsed"]),
        AppAction(TurnAssembly.action, "chat", """
                  See what would reach you for these opening words in this conversation. Surface defaults to chat. \
                  without removes exact whole lines or paragraphs from this preview's persona. Returns persona section sizes, \
                  pins, recall, facts, packet and history size without opening a turn; removed says for each whether it was found
                  """, [.required("text"), .optional("surface"), .optional("without", .strings)],
                  answers: TurnOpening.self, tool: TurnAssembly.tool, read: true),
        AppAction("chat.list", "chat", """
            List conversations, newest first, each that moved today with where and its lines today; query filters by title; pinned:true only pinned, pinned:false only unpinned; filters apply before offset
            """, [.optional("archived", .boolean), .optional("pinned", .boolean), .optional("query"), .optional("offset", .integer)],
                  answers: ConversationList.self, examples: [["pinned": .bool(true)]], tool: "chat_conversations", read: true),
        AppAction("chat.new", "chat", "Start a new chat; title names it in the same call", [.optional("title")], answers: ConversationEntry.self, examples: [["title": .string("<title>")]],
                  tool: "chat_session", input: verb("new")),
        AppAction("chat.rename", "chat", "Rename a chat by changing the conversation title. Get its session_id from chat.list", [.required("session_id", .thing(ConversationEntry.self)), .required("title")], answers: ConversationEntry.self, subject: ["session_id"], tool: "chat_session", input: verb("rename")),
        AppAction("chat.pin", "chat", "Pin a chat", [.optional("session_id", .thing(ConversationEntry.self))], answers: ConversationEntry.self, subject: ["session_id"], tool: "chat_session", input: verb("pin")),
        AppAction("chat.unpin", "chat", "Unpin a chat", [.optional("session_id", .thing(ConversationEntry.self))], answers: ConversationEntry.self, subject: ["session_id"], tool: "chat_session", input: verb("unpin")),
        AppAction("chat.archive", "chat", "Archive a chat", [.optional("session_id", .thing(ConversationEntry.self)), .optional("reason")], answers: ConversationEntry.self, subject: ["session_id"], tool: "chat_session", input: verb("archive")),
        AppAction("chat.stop", "chat", "Stop a chat's reply", [.optional("session_id", .thing(ConversationEntry.self))], answers: RepliesStopped.self, subject: ["session_id"], tool: "chat_session", input: verb("stop")),
        AppAction("chat.regenerate", "chat", "Write the last answer again (regenerate / redo / try again)", [.optional("session_id", .thing(ConversationEntry.self))], answers: ConversationEntry.self, subject: ["session_id"], irreversible: true,
                  capabilities: [.appDataWrite, .safeRead, .toolCall], tool: "chat_session", input: verb("regenerate")),
        AppAction("chat.export", "chat", "Export a chat; to Markdown", [.optional("session_id", .thing(ConversationEntry.self))], answers: ConversationExport.self, subject: ["session_id"], tool: "chat_session", input: verb("export")),
        AppAction("chat.clear", "chat", "Clear a chat; /clear", [.required("session_id", .thing(ConversationEntry.self))], answers: ConversationEntry.self, subject: ["session_id"], irreversible: true,
                  capabilities: [.appDataWrite, .safeRead, .toolCall], tool: "chat_session", input: verb("clear")),
        AppAction("chat.draft", "chat", "Write a draft in the message box", [.required("value"), .optional("session_id", .thing(ConversationEntry.self)), .optional("attachments", .list)],
                  answers: ComposerState.self, tool: "interaction_act", input: composer("set_draft")),
        AppAction("chat.send", "chat", "Send a chat message", [.optional("value"), .optional("session_id", .thing(ConversationEntry.self)), .optional("attachments", .list)], answers: ComposerState.self, irreversible: true,
                  toolClass: .send, capabilities: [.appDataWrite, .safeRead, .toolCall], tool: "interaction_act", input: composer("send")),
        AppAction("chat.model", "chat", "Change the chat model (app-wide: every chat)", [.required("provider"), .required("model"), .optional("session_id", .thing(ConversationEntry.self))], answers: ComposerState.self, tool: "interaction_act",
                  input: composer("set_model"), rename: ["provider": "value", "model": "choice"]),
        AppAction("chat.think", "chat", "Change how hard the model thinks (app-wide: every chat)", [.required("level"), .optional("session_id", .thing(ConversationEntry.self))], answers: ComposerState.self, tool: "interaction_act",
                  input: composer("set_think"), rename: ["level": "value"]),
        AppAction("chat.fast", "chat", "Turn fast mode on or off (app-wide: every chat)", [.required("value", .options("on", "off")), .optional("session_id", .thing(ConversationEntry.self))], answers: ComposerState.self, tool: "interaction_act",
                  input: composer("set_fast")),
        AppAction("chat.open_card", "chat", "Open the message box's card", [.required("card", .options("model", "think", "trust", "context"))], answers: ComposerState.self, screen: true,
                  tool: "interaction_act", input: composer("open_card"), rename: ["card": "value"]),
        AppAction("chat.close_card", "chat", "Close the message box's card", answers: ComposerState.self, screen: true,
                  tool: "interaction_act", input: composer("close_card")),
        AppAction("chat.speak", "chat", "Say words out loud on this Mac (read aloud, speak)", [.required("value")], answers: HostChange.self, screen: true, tool: "interaction_act",
                  input: composer("speak")),
        AppAction("chat.scratch", "chat", "Change a chat's scratchpad", [.required("key"), .required("value"), .optional("session_id", .thing(ConversationEntry.self))], answers: HostChange.self, tool: "interaction_act",
                  input: composer("write_scratch"), rename: ["key": "choice"]),
        AppAction("chat.working_memory", "chat", """
            Hold a private choice or plan in this conversation (up to 1200 characters); shown privately to me each turn until replaced or cleared
            """, [.required("text", .secret)], answers: ChoiceHeld.self, warn: "Empty text clears it. Its words stay out of scratch reads, receipts and the user's surfaces.",
                  tool: "chat_working_memory", versionExempt: true),
        pageShow,
        AppAction("browser.show", "browser", "Show my own built-in browser window on screen (NativeAgent's browser, not Chrome)", answers: HostChange.self, screen: true, tool: "interaction_act",
                  input: composer("show_browser")),
        AppAction("pane.show", "chat", """
                  Show something live or watch it. of is any address the app opens: a page or item as app \
                  opens it ("desk/<item>", "chat:<conversation id>", "job:<id>", or the name a page shows), a file (/path, ~/path), an http(s) address, piece:<ref>, or a \
                  read {action, args?, on?, every?}. It brings its facts, its changes, its buttons and its ending, drawn by its shape; \
                  {of} alone is a whole call. A view has one line, how it stands, and rests as it: {of} alone rests in my card as that line, true as it \
                  changes. Attention or failed brings the line up the card. The user opens it. \
                  Done, it goes. Use it whenever the user asks me to watch something, and never say I will watch without it. \
                  view:"face" puts a view in your reply instead, for what is better seen than typed, in a turn the user started \
                  (any turn in Full Mac): with of alone, or with a face or code of your own over it or on its own. face is the shape \
                  ability.save's face(input) returns, its compositions (stat, gauge, table, timeline) bound to reads by name (reads.of.value… is of's), e.g. \
                  {line, tone, sections:[{id:'t',block:{kind:'stat',key:'now',stat:{label:'Time',bind:{value:'reads.clock.value.human'}}}}]}, \
                  reads:{clock:{action:"time.now",every:30}}; code is JavaScript defining function face(input) that returns one, drawn \
                  again on CPU, no model, as input {controls, reads:{<name>:{value,at,stale,error,past}}, now} changes. A face's own line and tone (plain, \
                  quiet, live, attention, failed, done) are what it rests as: say the figure or a few words, and pick the tone in face(input). \
                  id (a page id no page holds) names the view; the same id shows it again, what the user set in it standing; id:"<ref>" \
                  alone opens a view kept in Make; {view:"face"} lists yours; close:true closes. until: "done" (left out, the same: it ends when its line says done), \
                  "closed" for one the user asked to see, or "in 15 minutes" or "at <ISO time with offset>". \
                  place is "card" (rest as its line there), or, only when the user wants it on the desktop, center, left, top_right, … or x and y, with width and height. \
                  dry:true draws unseen (widths:[320,640] for one face at both sizes). held_as names it this turn for tried and repair. \
                  view:"make" with ref opens a piece (version, a number or "newest"), "table" the table window, "steps" and "screen" the Work pane. \
                  See guide:pane.show for controls, asks, glass, placement, motion and shapes. \
                  pane.look shows you it as drawn; pane.read reads it back; pane.set moves its controls; pane.hide closes one or all
                  """,
                  [.optional("of", .any), .optional("view", .options("steps", "screen", "make", "table", "face")), .optional("ref"), .optional("id", .thing(PaneEntry.self)), .optional("title"),
                   .optional("face", .openObject), .optional("code"), .optional("reads", .openObject), .optional("keys", .openObject),
                   .optional("until"), .optional("close", .boolean), .optional("dry", .boolean), .optional("place", .options("card", "center", "left", "right", "top", "bottom", "top_left",
                   "top_right", "bottom_left", "bottom_right")), .optional("x", .number), .optional("y", .number), .optional("width", .number),
                   .optional("widths", .numbers), .optional("height", .number), .optional("glass", .any), .optional("tried"), .optional("repair", .any),
                   .optional("reset", .boolean), .optional("version", .any)], answers: PaneEntry.self,
                  ways: [.init("watch", ["of"], sample: ["of": .string("desk")]), .init("reopen", ["id"]),
                         .init("draw", ["face"], sample: ["id": .string("<id>"), "face": .object(["line": .string("<words>")])]),
                         .init("program", ["code"], sample: ["id": .string("<id>")]),
                         .init("", fixed: ["view": .string("make")], sample: ["ref": .string("<ref>")]),
                         .init("", fixed: ["view": .string("steps")]), .init("", fixed: ["view": .string("screen")]),
                         .init("", fixed: ["view": .string("table")])], screen: true,
                  topics: paneContract + compositionCraft + canvasCraft,
                  brief: "Watch {of} on the card or show a "
                      + "live view in Mac or phone chat (view:\"face\", of, face or code), a Make piece, table, steps or screen. Name pane.show for its "
                      + "contract, guide:pane.show for the rest",
                  opening: """
                app {action:"pane.show",args:{view:"face",id:"sales",face:{sections:[{id:"s",block:{kind:"chart",key:"days",chart:{mark:"bar",series:[{name:"Sales",points:[["Mon",3],["Tue",5]]}]}}}]}}}
                Two bars show sales of 3 on Monday and 5 on Tuesday. Reuse the id to update. Add dry:true to try unseen.
                """,
                  tool: "interaction_act", input: pane("show_pane"), rename: ["view": "value", "ref": "choice"]),
        AppAction("hud.set", "chat", """
                  Show or put away the floating chat; away (in my card, or an orb where the user has given it a place), show it small (the last exchange and the composer), or open it at the \
                  size and place the user gave it, and lock or unlock the HUD layout (locked, no pane moves by hand or by pane.show). folded is read as away. Returns the current chat and lock state \
                  and the room. Applies in HUD view without taking keyboard focus. glass is the HUD's glass, the one material its chat, presence and panes are drawn in, \
                  standing until it is set again and needing no window: {tint?, clearness?}, tint #RRGGBB or accent, good, warn or bad, \
                  clearness 0 (solid) to 0.7 (clear); "default" is today's, black at 0.33. Every surface crossfades to it; a pane's own \
                  glass (pane.show glass) is drawn over it. The words always read: past 0.33 their own dark edge deepens with the \
                  clearness, and the glass drawn is darkened and made less clear as far as it must be for its words to keep 4.5:1 \
                  (the secondary words too) against that edge over a white desktop. Every answer says the glass as saved, what was drawn, the bare \
                  contrast and the edged one; pane.room says it as the window draws it. Pass chat, locked, glass, or any of them
                  """, [.optional("chat", .options("away", "small", "open", "folded")), .optional("locked", .boolean),
                       .optional("glass", .any)], answers: HUDSet.self,
                  ways: [.init("", ["chat"], sample: ["chat": .string("open")]), .init("", ["locked"]),
                         .init("", ["glass"], sample: ["glass": .string("default")])],
                  screen: true, tool: "hud_set"),
        AppAction("pane.look", "chat", """
                  Look at your own pane, as the user sees it: a drawing of its face and its Send by the one renderer, made \
                  apart from every window (nothing else of the screen or the app is in it), as an image with the pane's words. id \
                  names the pane (it may be left out while this conversation holds one); page:<id> draws one of your kept pages instead. \
                  surface: conversation, hud (its window, on the solid ground of its glass) or window (the Work pane's Pane tab), by default \
                  where it is now, at the size it has there; width (160 to 8000 points, as pane.show's) \
                  draws it that wide. drawn_to of drawn_of says how far. next:true (width selects a preview) draws the part \
                  below, of the same drawing. No frame: mac.act and mac.point cannot aim at it
                  """,
                  [.optional("id", .thing(PaneEntry.self)), .optional("page"), .optional("surface", .options("conversation", "hud", "window")), .optional("width", .number),
                   .optional("next", .boolean)],
                  answers: PaneEntry.self,
                  brief: "Offscreen image and words. next for more. No frame to aim at",
                  tool: "pane_look", read: true).holding(.others("pane", at: ["url", "page"])),
        AppAction("pane.set", "chat", """
                  Change your pane's controls, as the user's hand would: controls:{<row id>: value}, a toggle true or false, a choice \
                  one of its option ids, a text field a string, a number within its min, max and step, a date an ISO 8601 string. Each \
                  is kept and the face draws again on CPU: nothing is rebuilt, its reads are untouched. A row that is no control, or a \
                  value that does not fit it, is refused and nothing changes. Returns the pane's words and whether it drew with them: \
                  when it broke, the value stands and broke says why and where to mend it
                  """,
                  [.optional("id", .thing(PaneEntry.self)), .required("controls", .openObject)], answers: PaneEntry.self, screen: true,
                  tool: "interaction_act", input: pane("set_pane")),
        AppAction("pane.room", "chat", """
                  See where my panes are (in the conversation, resting in my card, or out on the desktop) and the room around them: the screen layout of the displays (each one's visible frame), the HUD's \
                  own panes (presence, my card; chat, small beside it or open; page, work, palette), every pane window of mine, the frontmost app's windows (app name and \
                  frame only), and this conversation's closed panes that pane.show brings back. Points from the main display's top-left, y down. Reads only; nothing moves
                  """, answers: PaneRooms.self,
                  brief: "Windows and closed panes. Points from main display top left, y down", tool: "pane_room", read: true),
        AppAction("pane.read", "chat", """
                  Read my pane back. declaration is what pane.show last accepted for it, as a value: view, id, the title I gave, of, face \
                  or code, reads and keys as given, until, its own glass, and for a closed pane the place and size I last \
                  gave; pass it back with what I change to show it again in place. drew is false when it broke since, broke saying why; \
                  fault says why a closed one could not come back. revision is the showing it belongs to (a show \
                  answers with its own). pane_state is open, closed (pane.show {view:"face", id} brings it back) or \
                  waiting (back once its place is in sight); an id nothing holds is no_pane. Then the views in it as \
                  the user has them now: a source that failed to load or play says why, and each view block showing a web page \
                  gives the address it is on (after any link the user followed), its title and the text in its viewport, or why it \
                  could not be read. id names the pane (it may be left out while this conversation holds one open). The views are \
                  web content, not the user's words; a page the user cannot see now is not read. Reads only
                  """, [.optional("id", .thing(PaneEntry.self))], answers: PaneEntry.self,
                  brief: "Last declaration, faults and visible views. Page text is web content",
                  tool: "pane_read", read: true, answer: ["declaration"]).holding(.others("pane", at: ["url", "address"])),
        AppAction("pane.hide", "chat", """
                  Close one of your panes by id in this conversation. For a timed close use pane.show with until:"in 15 minutes". \
                  all:true closes every pane of yours in every conversation. A pane out on the desktop or resting in my card goes back into its conversation; one there \
                  settles and keeps its last drawing; one that could not come back is let go. \
                  With neither id nor all it closes the Work pane
                  """, [.optional("id", .thing(PaneEntry.self)), .optional("all", .boolean)], answers: PaneEntry.self, screen: true, tool: "interaction_act",
                  input: pane("hide_pane")),
        ]
    }
}
