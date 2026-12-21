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
    static let pageShow = AppAction("page.show", "*", "Go to a page and read its mounted destination", [.required("page"), .optional("item")],
        subject: ["page"], screen: true, tool: "interaction_act", input: composer("set_page"), rename: ["page": "value", "item": "choice"],
        proves: "page:visible")

    static func chatGroup() -> [AppAction] {
        [
        AppAction("chat.post", "chat", "Tell the user directly; image or path sends one picture with the message",
                  [.required("message"), .optional("session_id"), .optional("image"), .optional("path")],
                  irreversible: true, toolClass: .write, capabilities: [.appDataWrite, .safeRead, .toolCall],
                  warn: "A picture is one image ID from this turn or one file path inside the Trust workspace unless in Full Mac.",
                  tool: "chat_post", versionExempt: true, voice: true),
        AppAction("turn.plan", "chat", """
                  Show the user a plan for work of several steps they will wait through. For a one-step answer, reply directly.
                  steps sets or replaces 1 to 12 short phrases, up to 80 characters each, and starts the first.
                  advance:true completes the current step and starts the next pending one.
                  For out-of-order progress, give 1-based step numbers in done, start, or drop
                  """, [.optional("steps", .strings), .optional("advance", .boolean), .init(admitted: "done?:[int]"),
                        .optional("start", .integer), .init(admitted: "drop?:[int]")],
                  examples: [["steps": .array([.string("<first step>"), .string("<next step>")])], ["advance": .bool(true)],
                             ["done": .array([.int(1)]), "start": .int(2)]],
                  toolClass: .read, tool: "turn_plan", versionExempt: true),
        AppAction("turn.record", "chat", """
                  A turn's record as the app keeps it, never as anyone says it went: its steps with the outcomes their receipts gave \
                  (running, done, failed, dropped, unconfirmed, each with its words and start, elapsed seconds: so far for the running one, \
                  start to finish for a finished one; the \
                  newest 50, earlier_steps counting the rest), its declared plan (turn.plan's steps, declared progress, not receipts), \
                  what is answering, started_at, ended_at, elapsed and moved_at (when the record last moved). turn: a turn id, by \
                  default this turn; a background turn's by its id. In a pane's reads it always reads the turn that shows the pane and \
                  hears turn.step and turn.plan
                  """, [.optional("turn")], tool: "turn_record", read: true),
        AppAction(TurnAssembly.action, "chat", """
                  See what would reach you for these opening words in this conversation. Surface defaults to chat. \
                  without removes exact whole lines or paragraphs from this preview's persona. Returns persona section sizes, \
                  pins, recall, facts, packet and history size without opening a turn
                  """, [.required("text"), .optional("surface"), .optional("without", .strings)],
                  tool: TurnAssembly.tool, read: true),
        AppAction("chat.list", "chat", """
            Conversations, newest first, each that moved today with where and its lines today; query filters by title; pinned:true only pinned, pinned:false only unpinned; filters apply before offset
            """, [.optional("archived", .boolean), .optional("pinned", .boolean), .optional("query"), .optional("offset", .integer)],
                  examples: [["pinned": .bool(true)]], tool: "chat_conversations", read: true),
        AppAction("chat.new", "chat", "New chat; title names it in the same call", [.optional("title")], examples: [["title": .string("<title>")]],
                  tool: "chat_session", input: verb("new")),
        AppAction("chat.rename", "chat", "Rename a chat by changing the conversation title. Get its session_id from chat.list", [.required("session_id"), .required("title")], subject: ["session_id"], tool: "chat_session", input: verb("rename")),
        AppAction("chat.pin", "chat", "Pin", [.optional("session_id")], subject: ["session_id"], tool: "chat_session", input: verb("pin")),
        AppAction("chat.unpin", "chat", "Unpin", [.optional("session_id")], subject: ["session_id"], tool: "chat_session", input: verb("unpin")),
        AppAction("chat.archive", "chat", "Archive", [.optional("session_id"), .optional("reason")], subject: ["session_id"], tool: "chat_session", input: verb("archive")),
        AppAction("chat.stop", "chat", "Stop", [.optional("session_id")], subject: ["session_id"], tool: "chat_session", input: verb("stop")),
        AppAction("chat.regenerate", "chat", "Regenerate (redo / try again) the last answer", [.optional("session_id")], subject: ["session_id"], irreversible: true,
                  capabilities: [.appDataWrite, .safeRead, .toolCall], tool: "chat_session", input: verb("regenerate")),
        AppAction("chat.export", "chat", "Export to Markdown", [.optional("session_id")], subject: ["session_id"], tool: "chat_session", input: verb("export")),
        AppAction("chat.clear", "chat", "/clear", [.required("session_id")], subject: ["session_id"], irreversible: true,
                  capabilities: [.appDataWrite, .safeRead, .toolCall], tool: "chat_session", input: verb("clear")),
        AppAction("chat.draft", "chat", "Draft", [.required("value"), .optional("session_id"), .optional("attachments", .list)],
                  tool: "interaction_act", input: composer("set_draft")),
        AppAction("chat.send", "chat", "Send", [.optional("value"), .optional("session_id"), .optional("attachments", .list)], irreversible: true,
                  toolClass: .send, capabilities: [.appDataWrite, .safeRead, .toolCall], tool: "interaction_act", input: composer("send")),
        AppAction("chat.model", "chat", "Model (app-wide: every chat)", [.required("provider"), .required("model"), .optional("session_id")], tool: "interaction_act",
                  input: composer("set_model"), rename: ["provider": "value", "model": "choice"]),
        AppAction("chat.think", "chat", "Thinking level (app-wide: every chat)", [.required("level"), .optional("session_id")], tool: "interaction_act",
                  input: composer("set_think"), rename: ["level": "value"]),
        AppAction("chat.fast", "chat", "Fast mode (app-wide: every chat)", [.required("value", .options("on", "off")), .optional("session_id")], tool: "interaction_act",
                  input: composer("set_fast")),
        AppAction("chat.open_card", "chat", "Open the composer's card", [.required("card", .options("model", "think", "trust", "context"))], screen: true,
                  tool: "interaction_act", input: composer("open_card"), rename: ["card": "value"]),
        AppAction("chat.close_card", "chat", "Close the composer's card", screen: true,
                  tool: "interaction_act", input: composer("close_card")),
        AppAction("chat.speak", "chat", "Say words out loud on this Mac (read aloud, speak)", [.required("value")], screen: true, tool: "interaction_act",
                  input: composer("speak")),
        AppAction("chat.scratch", "chat", "Scratch", [.required("key"), .required("value"), .optional("session_id")], tool: "interaction_act",
                  input: composer("write_scratch"), rename: ["key": "choice"]),
        AppAction("chat.working_memory", "chat", """
            Hold a private choice or plan in this conversation (up to 1200 characters); shown privately to me each turn until replaced or cleared
            """, [.required("text", .secret)], warn: "Empty text clears it. Its words stay out of scratch reads, receipts and the user's surfaces.",
                  tool: "chat_working_memory", versionExempt: true),
        pageShow,
        AppAction("browser.show", "browser", "Show my own built-in browser window on screen (NativeAgent's browser, not Chrome)", screen: true, tool: "interaction_act",
                  input: composer("show_browser")),
        AppAction("pane.show", "chat", """
                  Open the Work pane, the table window or a live pane. view:"face" shows a pane of yours beside the chat: id (a page id no \
                  page holds), title?, and face (the shape ability.save's face(input) returns) or code: JavaScript defining function \
                  face(input) that returns one, drawn again on CPU, no model, whenever its input changes. input = {controls:{<row id>: what \
                  the user moved}, reads:{<name>:{value,at,age,stale,past}|{error,at,age,stale,past}}, now}: age is seconds since it last read good; stale is \
                  true once an every read misses 2.5 intervals or a re-read fails (error then sits beside the last good value and at), and a \
                  stale answer says confirmed, the last time a read gave it; past is its recent good answers as they changed, \
                  [{at,age,value}] oldest first, at most 120 within the hour. \
                  reads (at most 8) are read-only door actions, read once now \
                  in this turn, then again only while the user has the pane on screen: on:[signals] (turn.ended, network.up, \
                  file.changed:<path>, …), every:seconds (5 or more). E.g. code:"function face(i){const b=i.controls.budget??500,c=i.reads.\
                  clock;return {sections:[{id:'s',rows:[{id:'budget',title:'Budget',control:{number:{value:b,min:0,max:2000,step:50}}},\
                  {id:'t',title:'Now',value:c.error??c.value.human}]},{id:'c',block:{kind:'chart',key:'plan',chart:{mark:'line',x:\
                  'Month',y:'Spend',series:[{name:'Spend',points:[1,2,3].map(m=>[m,b*m])}]}}}]}}", reads:{clock:{action:"time.now",every:30}}. \
                  A common view needs no code: a fixed face of compositions (stat, gauge, status table, timeline) binds their fields to \
                  its reads by name, e.g. {id:'t',block:{kind:'stat',key:'now',stat:{label:'Time',bind:{value:'reads.clock.value.human'}}}}; \
                  the guide has their shapes. A block may \
                  be a canvas you draw (ability.save names its items); kit.draw makes finished ones, e.g. a ring gauge of b: {id:'g',block:\
                  kit.draw.canvas(160,160,[kit.draw.ring({id:'b',value:b,max:2000,label:'Budget',text:kit.fmt.currency(b)})])}. Items with \
                  an id glide between redraws; motion, gradients, glow and the kit are in guide:pane.show. The face's columns (1-4) set sections \
                  side by side, a section's span widens one. A choice is control:{options:[{id,label}],selected} (four or fewer draw as \
                  segments); a document is block:{kind:'document',key,format:'markdown'|'code'|'plain',text}; a picture, movie, file, web page \
                  or Make piece is block:{kind:'view',key,view:{src}}. For a control or ask, the app draws Send beside Keep and Close. \
                  Send brings the values here. Leave that button out of the face. Keep saves the pane, code and reads as a live page. \
                  A tap can be the user's word to you: a row {id:'more',title:'Details',ask:{label:'Explain this',tell:{topic:'disk'}}} draws \
                  a button, and any canvas item may carry ask:{tell?,label?}; the tap starts your turn here with {pane,asked,tell,controls}. \
                  Each id is its own pane: in the HUD each is a window of its own, so hold as many as the work wants. The same id again \
                  replaces it in place; {view:"face",id} shows it again and reads it back, and brings a closed one back as it was, its reads \
                  read afresh. {view:"face"} alone lists your panes, open and closed. With close:true, id closes one pane in this \
                  conversation. Omit id to close every pane here. Use until:"closed" for a pane the user asked to see \
                  and until:"turn" for work in progress. For a temporary HUD pane use until:"in 15 minutes" (seconds, minutes, hours or days) \
                  or until:"at <ISO time with offset>". No scheduled run is needed. At turn end or the given time the pane settles and \
                  leaves the HUD unless the user holds it (pointer on it, focused, dragged, resized or used by hand). In Work it stays. \
                  A deadline belongs to this showing alone. Showing the pane again cancels it unless only the glass changes. \
                  With no until, a re-show keeps closed or turn (bound to this turn). A previously timed pane or a \
                  new pane takes the user's standing choice, closed unless they chose otherwise; when the user says they want panes \
                  gone once the work is done, or kept, set it with hud.set {pane_until}. Every answer says which. A turn.record read in a pane reads this turn and \
                  hears its moves (leave out turn). To show your work: reads:{work:{action:"turn.record"}}, \
                  code:"function face(i){return {sections:[{id:'w',block:kit.draw.steps({id:'work',read:i.reads.work})}]}}", until:"turn" \
                  (your turn.plan first, drawn as declared, then the receipts, never your say-so: a step is done only when its receipt \
                  says so; show:"plan" or show:"steps" draws one); name a step in your own words with step:"Reading the disks" beside \
                  any call (or each entry of a batch), and it is drawn by that name beside the action's own. Place and size its window: place (center, left, right, top, bottom, \
                  top_left, top_right, bottom_left, bottom_right) on its display, or x and y, its top-left in points from the main display's \
                  top-left, y down; width (160 to 8000) and height (100 to 8000) in points; all fitted to the visible frame, kept as the \
                  user's own drag is, and a drag the user is making wins. Every answer carries room, as pane.room reads it, and frame, \
                  where this pane's window is now, as applied; a show answers once its height has settled to its drawing (settled), \
                  or says why it has not. glass gives this pane its own glass over the HUD's (hud.set glass), \
                  field by field: {tint?, clearness?}, tint #RRGGBB or accent, good, warn or bad, clearness 0 (solid) to 0.7 (clear), \
                  today's black at 0.33; "default" gives it back the HUD's, and with none a re-show keeps the pane's own. {view:"face", \
                  id, glass} changes only the glass, crossfading, nothing else touched. The words always read: past 0.33 their own dark edge \
                  deepens with the clearness, and the glass drawn is darkened and made less clear as far as it must be for its words to \
                  keep 4.5:1, the secondary words too, against that edge over a white desktop; the answer says what was drawn, the bare ground's \
                  contrast and the edged one. A clear glass suits a glance; for tables and paragraphs I choose a more solid one. A colour never carries meaning alone: say it in words too. \
                  dry:true tries the show without showing it: every check, each read once, the code once, each src admitted as a show \
                  would (holding no live slot), then its words and its \
                  drawing as pane.look draws it (image says whether it came), and nothing on screen, placed or kept; try a new face \
                  this way before the user sees it. A fixed face refused as bad_face, a dry try's too, is held until this turn ends: \
                  the same id with repair:{at, value} (at a path a fault names, value null removing what is there; a list of them for \
                  several) mends it and shows it, or with dry:true tries it again, with the title, reads, keys, until and glass given before. A pane kept until closed comes back where it was when the HUD comes up again \
                  (a web address a turn of yours admitted is asked of browser.open again; one no turn admitted stays refused until you show it again). \
                  pane.look shows you your pane as drawn; pane.read reads back its declaration and its views (live pages, failed sources); pane.set moves its controls; pane.hide closes one or all
                  """,
                  [.required("view", .options("steps", "screen", "make", "table", "face")), .optional("ref"), .optional("id"), .optional("title"),
                   .optional("face", .openObject), .optional("code"), .optional("reads", .openObject), .optional("keys", .openObject),
                   .optional("until"), .optional("close", .boolean), .optional("dry", .boolean), .optional("place", .options("center", "left", "right", "top", "bottom", "top_left",
                   "top_right", "bottom_left", "bottom_right")), .optional("x", .number), .optional("y", .number), .optional("width", .number),
                   .optional("height", .number), .optional("glass", .any), .optional("repair", .any)], screen: true,
                  warn: AppActions.compositionCraft + " " + AppActions.canvasCraft,
                  brief: "Show a live pane of yours beside the chat (view:\"face\": a fixed face or code, live reads, controls), the Work pane, "
                      + "the table window, steps, screen or a Make piece; name pane.show for its whole contract, guide:pane.show for its craft",
                  tool: "interaction_act", input: pane("show_pane"), rename: ["view": "value", "ref": "choice"]),
        AppAction("hud.set", "chat", """
                  Fold the HUD chat to its orb or open it, and lock or unlock the HUD layout. Returns the current chat and lock state \
                  and the room. Applies in HUD view without taking keyboard focus. pane_until is the user's standing choice for a pane \
                  shown with no until: closed (the default: it stays until it is closed) or turn (it leaves the HUD when the turn that \
                  showed it ends, unless the user has hold of it); set it when the user says they want panes gone once the work is done, or \
                  kept, and it needs no window. glass is the HUD's glass, the one material its chat, presence and panes are drawn in, \
                  standing until it is set again and needing no window: {tint?, clearness?}, tint #RRGGBB or accent, good, warn or bad, \
                  clearness 0 (solid) to 0.7 (clear); "default" is today's, black at 0.33. Every surface crossfades to it; a pane's own \
                  glass (pane.show glass) is drawn over it. The words always read: past 0.33 their own dark edge deepens with the \
                  clearness, and the glass drawn is darkened and made less clear as far as it must be for its words to keep 4.5:1 \
                  (the secondary words too) against that edge over a white desktop. Every answer says the glass as saved, what was drawn, the bare \
                  contrast and the edged one; pane.room says it as the window draws it. Pass chat, locked, pane_until, glass, or any of them
                  """, [.optional("chat", .options("folded", "open")), .optional("locked", .boolean),
                       .optional("pane_until", .options("turn", "closed")), .optional("glass", .any)], examples: [["chat": .string("open")]],
                  screen: true, tool: "hud_set"),
        AppAction("pane.look", "chat", """
                  See your own pane as the user sees it: a drawing of its face and its Send/Keep/Close strip by the one renderer, made \
                  apart from every window (nothing else of the screen or the app is in it), as an image with the pane's words. id \
                  names the pane (it may be left out while this conversation holds one); page:<id> draws one of your kept pages instead. \
                  surface: hud (its HUD window, on the solid ground of its glass) or window (the Work pane's Pane tab), by default where it shows now, \
                  else hud. Showing in the HUD, it is drawn at its window's own width and height; width (160 to 8000 points, as pane.show's) \
                  draws it that wide instead, as tall as it runs. No frame: mac.act and mac.point cannot aim at it
                  """,
                  [.optional("id"), .optional("page"), .optional("surface", .options("hud", "window")), .optional("width", .number)],
                  tool: "pane_look", read: true),
        AppAction("pane.set", "chat", """
                  Move your pane's controls as the user's hand would: controls:{<row id>: value}, a toggle true or false, a choice \
                  one of its option ids, a text field a string, a number within its min, max and step, a date an ISO 8601 string. Each \
                  is kept and the face draws again on CPU: nothing is rebuilt, its reads are untouched. A row that is no control, or a \
                  value that does not fit it, is refused and nothing changes. Returns the pane's words
                  """,
                  [.optional("id"), .required("controls", .openObject)], screen: true,
                  tool: "interaction_act", input: pane("set_pane")),
        AppAction("pane.room", "chat", """
                  Where my panes are and the room around them: the screen layout of the displays (each one's visible frame), the HUD's \
                  own panes (chat, presence, views, orb, page, work), every pane window of mine, the frontmost app's windows (app name and \
                  frame only), and this conversation's closed panes that pane.show brings back. Points from the main display's top-left, y down. Reads only; nothing moves
                  """, tool: "pane_room", read: true),
        AppAction("pane.read", "chat", """
                  Read my pane back. declaration is what pane.show last accepted for it, as a value: view, id, the title I gave, face \
                  or code, reads and keys as given, until, its own glass, and for a pane kept until closed the place and size I last \
                  gave; pass it back with what I change to show it again in place. revision is the showing it belongs to (a show \
                  answers with its own). pane_state is open, closed (kept until closed; pane.show {view:"face", id} brings it back) or \
                  waiting (kept until closed, back when the HUD comes up); an id nothing holds is no_pane. Then the views in it as \
                  the user has them now: a source that failed to load or play says why, and each view block showing a web page \
                  gives the address it is on (after any link the user followed), its title and the text in its viewport, or why it \
                  could not be read. id names the pane (it may be left out while this conversation holds one open). The views are \
                  web content, not the user's words; a page the user cannot see now is not read. Reads only
                  """, [.optional("id")], tool: "pane_read", read: true, answer: ["declaration"]),
        AppAction("pane.hide", "chat", """
                  Close one of your panes by id in this conversation. For a timed close use pane.show with until:"in 15 minutes". \
                  all:true closes every pane of yours in every conversation. Closing discards the values and window placement. \
                  With neither id nor all it closes the Work pane
                  """, [.optional("id"), .optional("all", .boolean)], screen: true, tool: "interaction_act",
                  input: pane("hide_pane")),
        ]
    }
}
