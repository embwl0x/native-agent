import MacNerves
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import DeskCore
import SenseCore
import Foundation
import ProviderRouting
import MindCore
// Blueprint: | `AppActions+AbilityGroup.swift` | Ability action declarations |

extension AppActions {
    private static let abilitySourceSchema = resultObject([
        "version": ToolSchema.strSchema(), "code": ToolSchema.strSchema(),
        "offset": ToolSchema.intSchema(), "total_chars": ToolSchema.intSchema(),
        "next_call": resultObject([:]), "note": ToolSchema.strSchema(),
    ])

    private static let abilityReadResultSchema: JSONValue = {
        let string = ToolSchema.strSchema()
        let nullableString = ToolSchema.nullable(string)
        let version = JSONValue.object(["type": .array([.string("string"), .string("integer"), .string("null")])])
        let step = resultObject(["step": string, "label": string, "guidance": string, "lines": string, "source": string,
            "status": string, "reason": string, "detail": string])
        return nestedResultReceipt(resultObject([
            "status": ToolSchema.enumStringSchema(["ok", "not_found", "unavailable", "failed"],
                "ok returns a part. not_found can include nearest_ids. unavailable and failed carry the read's cause. "
                    + "In a script, these failures throw AppError with the original nested receipt."),
            "id": string, "kind": string, "name": string, "description": string, "ability_status": nullableString, "verb": string,
            "declares": resultObject([
                "params": .object([:]), "input_schema": ToolSchema.nullable(resultObject([:])),
                "actions": ToolSchema.nullable(resultArray(string)), "reach": ToolSchema.nullable(resultObject([:])),
                "wake": ToolSchema.nullable(resultArray(string)), "face": ToolSchema.nullable(resultObject([:])),
                "resident": ToolSchema.nullable(ToolSchema.boolSchema()), "mode": string,
                "answers": AbilityStore.partArgumentSchemas["answers"]!,
            ]),
            "versions": resultObject(["current": version, "previous": version, "waiting": nullableString, "last_clean": nullableString,
                "waiting_validation": nullableString]),
            "source": abilitySourceSchema,
            "step": step, "guidance": string, "note": string,
            "unavailableReason": string, "reason": string, "detail": string, "nearest_ids": resultArray(string),
            "effects": string, "remedy": resultObject([:]),
        ]))
    }()

    private static let abilityVersionResultSchema: JSONValue = {
        let string = ToolSchema.strSchema()
        return nestedResultReceipt(resultObject([
            "status": ToolSchema.enumStringSchema(["ok", "unavailable", "failed"],
                "An unavailable digest or unreadable retained file carries the read's cause."),
            "id": string, "kind": string, "name": string, "description": string, "verb": string,
            "source": abilitySourceSchema,
            "declares": resultObject([
                "params": .object([:]), "input_schema": resultObject([:]), "actions": resultArray(string),
                "reach": resultObject([:]), "wake": resultArray(string), "face": resultObject([:]),
                "resident": ToolSchema.boolSchema(), "answers": AbilityStore.partArgumentSchemas["answers"]!,
            ]),
            "verb_links": resultObject([:]), "verb_links_error": string,
            "requested_version": string, "reason": string, "detail": string, "effects": string,
        ]))
    }()

    static let partSurfaces = (ProviderSurfaceGroups.work.members + ProviderSurfaceGroups.mind.members)
        .map { "\($0.surface): \($0.label)" }.joined(separator: ", ")

    static func abilityGroup() throws -> [AppAction] {
        try [
        AppAction("ability.save", "tools", """
            Make a reusable ability I can run again on demand, or grow one that reaches any service by host fetch, websocket, sockets, a local program, keyring secrets and OAuth sign-in, or apps through AppleScript/Apple Events; or keep a route that worked by \
            hand. Resident abilities hold programs/connections until turned off or app quit; reopening at launch requires wake [\"resumed\"] and reopening \
            code. WebSocket and SSE streams end when their run ends or the ability is disabled or replaced.
            """,
                  ToolSignature.doorArgs(abilitySaveSchema.parametersJSON).map(DoorActionArguments.Field.init(admitted:)),
                  warn: """
                      description: one line; save keeps its first line within 500 characters and says so; details in params. code: JavaScript function \
                      run(input) (or async function run(input); app and host calls answer at once and may be awaited) returning JSON (to decline on purpose, \
                      return {status:\"refused\",reason:\"revision_required\",detail:\"This ability does not support that \
                      input.\",effects:\"none\",remedy:{instruction:\"Read this ability, then revise it for the \
                      input.\",next_call:{tool:\"app\",input:{action:\"ability.read\",args:{id:\"your_ability_id\"}}}}}; use the actual cause, detail, \
                      effects and id. A user-owned decision uses remedy {instruction,tap}; a terminal refusal uses remedy \
                      {kind:\"terminal\",instruction:\"why no further action is appropriate\",next_call:null}. A decline is an answer, not a fault; a throw \
                      or {ok:false} reads as broken and owes a repair). app.<page>.<action>(args), or the door's own form app({action,args}) / \
                      app({actions:[…]}), runs any action under ordinary gates; calls are derived from code. app.step(label,guidance), \
                      app.decide(question,data), app.expect(ok,what), app.expect_fail(code,fn) make a strict journal; decide hands back its question for \
                      ability.resume {run_id,answer}. Calls return action data plus call (action id) and effects (none,occurred,partial,unknown); failures \
                      throw catchable AppError with e.reason,e.effects,e.call,e.receipt. host.state.get() and host.state.set(value) read and write \
                      the default "part" entry, which supplies an authored page. For cursors and caches use host.state.get(key), set(key,value,{ttl_seconds}?), \
                      delete(key), list(prefix?) and cas(key,expected,value,{ttl_seconds}?). CAS reports swapped and the revision. The notebook holds \
                      up to 256 keys, 256 KiB per value and 2 MiB total. Keep credential values and references out of it. host.files: \
                      read/list/info/excerpt/grep/spotlight/write/copy/move/trash/patch. host.network: \
                      connect/listen/accept/send/receive/close; connect takes {host,port,tls?,transport?} or {path} for a Mac socket (localhost). \
                      host.program.start({command,args?,env?,cwd?}) runs a path or a name on the login PATH, returning {id}. host.program.send and \
                      host.network.send take {id,text} or {id,base64}, each through Trust as an effect. host.program.receive({id})/host.network.receive({id}) \
                      return {text} or non-UTF-8 {base64,binary:true}, with eof and, for programs, stream/exit_code. Ordinary reads wait for data or \
                      terminal evidence, send waits for transport acceptance, and fetch waits for the framed reply. Omit wait; Stop cancels the wait. \
                      Over 4 MiB unread program output ends the program. \
                      host.program.close({id}) ends it and its children; detached sessions can outlive it, as in the shell. Declare shell: requires Full Mac \
                      with file operations on, the same shell sandbox, and cwd inside the workspace (default) unless Full Mac lifts the sandbox. \
                      host.call(id,args) reaches exactly app.<id>(args) or the named primitive (host.call(\"network.send\",…) is host.network.send(…)), \
                      under \
                      the same declarations/gates.\u{20}
                      """
                      + "A habit that gathers and wants my judgment returns needs_me: \"<why>\"; otherwise it finishes the job itself. "
                      + """
                          host.model.call({purpose,prompt|messages,schema?,surface?}) uses the current chat model, without persona, returning text or checked JSON; \
                          declare model. messages: {role,content} strings.\u{20}
                          """
                      + """
                          host.fetch({url,method?,headers?,body?|body_base64?|multipart?,response_encoding?,read?,keep?}) defaults to UTF-8 body; read:true says this call \
                          only asks (a query sent as POST, an MCP read) and is recorded as a read; response_encoding:\"base64\" \
                          returns body_base64 and bytes. Multipart parts: {name,filename?,content_type?,text|base64}. Use one body form. Fetch and SSE require \
                          network_public (network_localhost for loopback); redirects are not followed. atob and btoa are there for base64. keep:{<new name>:<dotted path into the JSON reply>} on a request carrying a granted secret puts a credential the service hands back \
                          (an access token, a session token) straight into the keyring as secret:<new name>, for where the carrying secret goes; the reply \
                          shows [secret:<new name>] in its place and lists kept; the reply may be JSON or event-stream frames of JSON, and the path set-cookie.<cookie name> keeps a cookie the reply set (send it back as \
                          Cookie: <cookie name>={{secret:<new name>}}). A path with no text \
                          lists not_kept and withholds the reply's values, showing body_shape to correct the path. A sign-in secret the service answers 401 to is renewed once and the fetch sent again. What \
                          these calls cannot do themselves (signing with a secret, HTTP/2, a device's own certificate) a local program does: \
                          host.program with the secret granted to that program, in its env or stdin.\u{20}
                          """
                      + """
                          host.fetch.sse.open({url,method?,headers?,body?,timeout_ms?}) returns a stream id or bounded HTTP response; next({id,timeout_ms?}) \
                          yields one {event,id,retry_ms,data} or done; close({id}) ends it. The retry_ms field does not reconnect.\u{20}
                          """
                      + """
                          host.network.websocket.open({url,headers?,subprotocols?,timeout_ms?}) takes ws/wss and returns id. send({id,text|base64}) and \
                          receive({id,timeout_ms?}) exchange text or binary messages; close({id,code?,reason?}) ends it. WebSocket shares fetch's \
                          address check. Secrets require wss or admitted loopback, and send accepts secret placeholders only in text.\u{20}
                          """
                      + """
                          Use {{secret:<name>}} in fetch url/headers/body, network.send text or program args/env/stdin; declare secret:<name>. Values go only \
                          to their granted host (https, established TLS, or Mac loopback; never udp) or program, and read back as [secret:<name>]. An absent \
                          secret refuses with card.request to ask once. Secret-bearing GET/HEAD with no body is a read; every other secret-bearing call \
                          passes Trust as an effect. host.measurementSystem: us, metric or other. app.mac.system_info({person:true}) returns \
                          {here,idle_seconds} from the user's input only (never mine), away after 300 seconds idle. Use it: ioreg/event-source idle clocks \
                          count my input.\u{20}
                          """
                      + """
                          host.calendar.upcoming/create/modify/delete, host.reminders.query/create/update/delete and host.contacts.search/save use each \
                          current app action's named arguments. calendar/reminders/contacts declarations include their app action dependencies; file reach \
                          includes reads, write reach mutations. reach: {capabilities,readPaths?,hosts?,apps?}. Every effect passes Trust.\u{20}
                          """
                      + """
                          host.apps.call({bundle_id,dictionary:true}) reads sdef; events take {bundle_id,event_class,event_id,parameters}. Declare \
                          app_read:<bundle_id> or app_write:<bundle_id> in reach.capabilities. Standard core getd/cnte/doex events are reads; \
                          modifying/unclassified events require write. Calls never prompt: request permission with target applescript:<bundle_id> for the \
                          owner's macOS grant.\u{20}
                          """
                      + """
                          host.apps.call({bundle_id,script}) runs AppleScript in that app's tell context; always requires app_write:<bundle_id>. No scripting \
                          additions, resource imports, script objects or self references; every event targets that exact process. app_write grants the app's \
                          broad reach: Finder, for example, can open files/URLs in other apps.\u{20}
                          """
                      + """
                          host.app.openURL({bundle_id,url,activate?}) opens a custom URL in the unique installed match for that ASCII bundle ID, only if \
                          that app declares the scheme. Declare app_write:<bundle_id> and app_url:<bundle_id>:<scheme>; shell-level targets such as \
                          Shortcuts, Terminal and System Settings also need shell. Activation defaults to false. Secret placeholders are refused. \
                          Preview checks the request without opening it; live use goes through Trust.\u{20}
                          """
                      + """
                          host.ax.query({bundle_id,window?,roles?,attributes?,max_depth?,max_nodes?,max_text_chars?}) reads the redacted AX legend. \
                          Declare app_read:<bundle_id> or app_write:<bundle_id>, or use an active screen.watch for that app. \
                          It needs Trust Full Mac Accessibility and an existing macOS grant. It never launches, focuses or acts.\u{20}
                          """
                      + """
                          Event parameters use four-character keys and JSON descriptors: primitives, lists, {type}, {enum}, {ordinal}, {record}, or \
                          {object:{want,form,seld,from}}. {ordinal:\"all \"} selects every element with form:\"indx\"; the other absolute ordinals are \
                          \"firs\", \"last\", \"midd\" and \"any \" (spaces matter).\u{20}
                          """
                      + """
                          Omitted/null from targets the application: \
                          host.apps.call({bundle_id:\"com.apple.Keynote\",event_class:\"core\",event_id:\"getd\",parameters:{\"----\":{object:{want:\"prop\",form:\"prop\",seld:{type:\"pnam\"},from:null}}}}) \
                          reads its name.\u{20}
                          """
                      + """
                          screen.watch({app,fps?,seconds?,region?}) watches that app's front window for the run; fps up to 30 (default 10), seconds up to 600 \
                          (default 60); declare screen.watch.\u{20}
                          """
                      + """
                          screen.next(timeout?) skips older frames and returns the newest unseen {watch,seq,at,width,height,screen,read}; {timedOut:true} \
                          after timeout seconds without a new frame. Returns null when the watch ends: window gone, duration spent, Stop, screen control off, \
                          or user input with hands. Without hands, user input never ends it.\u{20}
                          """
                      + """
                          f.read([...]) batches queries in frame pixels until the next frame: {at:[x,y]} → {r,g,b}; {mean:[x,y,w,h]} → {r,g,b,l}; \
                          {changed:[x,y,w,h]} → share changed since the prior frame; {text:[x,y,w,h]} → redacted on-device text.\u{20}
                          """
                      + """
                          Declare hands for hand.click/double_click/right_click/move(x,y), hand.drag(x,y,toX,toY), hand.key(\"cmd+s\"), \
                          hand.hold(\"w\",seconds), hand.down(\"w\"), hand.up(\"w\"): frame-speed actions on that window in frame pixels, no model call; code \
                          is the reflex, args the intent. Keys held by down release on up, run end or user input.\u{20}
                          """
                      + """
                          const eyes = screen.watch({app:\"Safari\",fps:10,seconds:60}); while (true) { const f = screen.next(); if (!f) break; const [c] = \
                          f.read([{at:[120,80]}]); if (c.r > 200 && c.g < 60) hand.click(120,80) }\u{20}
                          """
                      + """
                          host.paths.home: absolute user home; resolve ~ in tool inputs. host.paths.workspace: my file folder; save there unless the user \
                          names another place. Files use app action arguments/results: host.files.write({path:\"workspace/note.txt\",content:\"hello\"}).\u{20}
                          """
                      + """
                          actions declares indirect app calls through host.call, app.call, app.read(actionID) and part.call, literal or computed; direct app \
                          dot/bracket members and reach derive the other dependencies. Save checks literal names and missing declarations before staging; \
                          computed names keep runtime checks and appear in receipt warnings. app(…) takes the door's own request forms ({action, args}, \
                          {actions:[…]}, {find}, {page, item}); other impossible prelude shapes refuse save with the supported form. Declarations grant no \
                          authority. params: input name → string/int/number/bool/list/object (optional with ?), {type,description?}, or a JSON Schema \
                          object. \
                          Revisions inherit code and unstated declarations (description,params,actions,reach,wake,face,resident,learned,choices) from the \
                          latest version; restating replaces, []/{} clears. ability.read {id} reads its code. Use edits:[{old,new}] instead of code: each old \
                          must occur exactly once; replacements apply in order and save as a revision. ability.validate intercepts calls: omit fixtures or \
                          use capture:true for one input run (default {}):\u{20}
                          """
                      + """
                          reads run live and answers are sealed; effects, nested tools and decisions return visible placeholders. Later validation replays \
                          that capture, covering only supplied inputs/reached calls; intercepted replies prove no live behavior.\u{20}
                          """
                      + "Or supply {input,expected,calls?:[{operation,args,result}]} fixtures to intercept every host call, "
                      + """
                          including app.<action> dependencies as operation app.<action>. reach.capabilities from app_data_read, app_data_write, \
                          network_localhost,\u{20}
                          """
                      + """
                          network, network_public, computer_files, arbitrary_file_write, shell, model, calendar, reminders, contacts, screen.watch, hands, \
                          secret:<name>, app_read:<bundle_id>, app_write:<bundle_id> or app_url:<bundle_id>:<scheme>.\u{20}
                          """
                      + """
                          Read-only code declares each primitive's reach; active abilities are callable from scripts under the same gates. Under Full Mac, \
                          my own save is kept and on immediately unless the user turned it off; only the user can lift that off. Active code runs as \
                          authored.<id>;\u{20}
                          """
                      + """
                          below Full Mac or on a turn started by an untrusted agent, it remains unkept; ability.enable files the user's card. wake defaults \
                          []; face {page?,action?,projection?} places the action and may name an unclaimed app action id. projection:true declares \
                          face(input) → {title?,line?,opened?:{link,title},detail?:{of:sectionId},columns?:1-4,sections:[{id,title?,\
                          span?:1-columns,style?:list|values|timeline|flow|note|waiting,footer?,folded?,filter?:label,revision?:string,\
                          more?:{next:cursor,total?,revision?},rows?:[{id,title,detail?,value?,at?:ISO,symbol?:SF Symbol,\
                          tone?:plain|quiet|attention|failed|done|live,\
                          open?:chat:|page:|approval:|card:|dream:|url:,actions?:[{id,label,role?,unavailable?:reason}],control?:{on}|{options,selected}|\
                          {text,placeholder?}|{number:{value,min?,max?,step?}}|{date:ISO},rows?:[rows],expands?:true,\
                          meter?:{value,max,start?},ask?:{label,tell?}}],\
                          block?:{kind:"document",key,text?,format?:plain|markdown|code,language?,copy?}|\
                          {kind:"leaf",key,leaf,ref,alt,revision?,cards?,choices?,ids?}|\
                          {kind:"chart",key,chart:{mark:line|bar|area|point|sector|cell,x?:axis label,y?:axis label,series:[{name,points:[[x,y]|[x,y,low,high]],ink?:1-12, not on sector or cell}],\
                          stack?:stacked|grouped|normalized,grid?,legend?,ticks?:{x?,y?},highlight?:series name,link?:word,multiples?:line and point only,\
                          marks?:[{y,label?,tone?}|{from,to,label?,tone?}|{x,label?,tone?}|{span:[x1,x2],label?,tone?}|{at:[x,y],label,tone?}]}}|\
                          {kind:"canvas",key,canvas:{width,height,items:[{kind:"rect",x,y,w,h,r?}|{kind:"ellipse",x,y,w,h}|\
                          {kind:"line",x1,y1,x2,y2,round?}|{kind:"path",points:[[x,y]|[cx,cy,x,y]|[c1x,c1y,c2x,c2y,x,y]],smooth?,closed?,round?}|\
                          {kind:"arc",cx,cy,r,from,to,round?}|{kind:"text",x,y,text,size?,weight?:regular|medium|semibold|bold,\
                          anchor?:start|middle|end,color?,width?,fit?:truncate|shrink,lines?:1-40,leading?}|\
                          {kind:"symbol",x,y,size,name:SF Symbol,color?}|{kind:"image",x,y,w,h,src,r?,fit?:contain|cover}|\
                          {kind:"group",items,x?,y?,scale?,rotate?,clip?}]}}|\
                          {kind:"view",key,view:{src|bind:{src},fit?,aspect?|height?,r?,caption?,alt?,controls?,loop?,muted?,poster?}}|\
                          {kind:"form",key,fields:[{id,label,kind:line|lines|choice|switch|number|date|secret,value?,placeholder?,required?,\
                          options?:[{id,label}],min?,max?,step?}],submit:[{id,label,role?,unavailable?}],revision?,protected?,receiver?,doors?}}]} \
                          from a frozen packet, with no host effects. A section has rows or block, never both. On leaf:board ref:table, choices \
                          holds at most 200 {id,label,detail,item|piece} entries with unique nonempty ids, nonempty labels, string details and \
                          one nonempty item or make:<ref> piece address. cards holds live facts keyed by element id. A read-only live table slice \
                          is {kind:"leaf",leaf:"table_slice",key,ref:"table",ids?,alt}; ids holds at most 64 exact table element ids, \
                          and omission shows the overview. A populated slice opens the Desk table fitted to its elements. An empty slice displays a note. \
                          A count is a row's value; progress \
                          is its meter, a bar of value out of max (max above 0, value and start from 0 to max; the words stay in value); a number control or field with both min and \
                          max draws as a slider that sets once, when the drag ends; a chart of numbers is a chart block (1 to 8 named series of \
                          1 to 512 [x,y] points, or [x,y,low,high] with an uncertainty, every x a number or every x a label, y a number), read by the agent as a table; one leading \
                          number, a bounded value, a status table or a timeline is a composition block {kind:'stat'|'gauge'|'table'|'timeline',\
                          key,<kind>:{…}} whose fields may bind to the face's reads by name (shapes in guide:pane.show); a ring \
                          or diagram drawn from the face's values is a canvas block: width and height (1 to 4000) are its own units, origin \
                          top-left, y down, scaled to fit; at most 400 items drawn in order; shapes take fill?, stroke? and line? (stroke \
                          width), a line (x1,y1 to x2,y2) stroke? and line? only; an arc's from and to are degrees, 0 at 12 o'clock, clockwise; every item takes label? (what it is, read by \
                          the agent and VoiceOver), opacity? and ask?:{tell?,label?}; a row's or item's ask is a thing the user taps to speak to you, \
                          its tell (any JSON up to 2 KB) and the controls' values starting your turn; a colour is primary, secondary, tertiary, accent, good, warn, bad, calm, attention, grid, rule, track, series1 to series12 or \
                          #RRGGBB(AA), or a gradient; an item with an id glides when the face draws again, and items take motion, glow and \
                          the rest of the craft in guide:pane.show, where kit.draw's finished pieces are too. columns lays sections side by side, left to right, wrapping, each section's span widening it, and one \
                          column on a narrow window. A picture, or a drawing kept as its own file, \
                          is a piece: an SVG, HTML and CSS with no script (previews run none) or a picture, make.add it, then lay \
                          {kind:"leaf",key:"piece:<id>",leaf:"web"|"image",ref,revision:<its version as a string>,alt:<what it shows>}. \
                          Inline document text is at most 16 KiB; longer text is read on demand. A document key declares read:{action,args?}; \
                          the action must declare itself read-only. Its frozen result enters face(input) as input.read; return the requested \
                          document block with its text. \
                          Collections use their section id's read, with args.cursor, revision and anchor from the held demand. Inline nested rows \
                          share the section's 256-row bound and nest at most four deep; expands names that row's read for deeper evidence. \
                          opened says what the page has open now: a page link, as page:<page>/<item>, and a one-line title, for the ask bar and page reads. \
                          A selected row links page:<page>/<item>; detail.of names the list section. Each held item read returns its face, \
                          outside the top-level phone snapshot. A filter searches retained rows; an owner query travels with its held result. \
                          A row that opens, acts or holds a control has an id its packet's keys declare, with only that key's open and actions; \
                          a key {open?,actions?:[{id,role?,doors?,unavailable?:reason,call:{action,args?}|open}],set?:{action,args?},read?:{action,args?},\
                          submit?:{<id>:{action,args?}}} \
                          says what each action calls \
                          (an app call, the same one you make) and what a control's change calls with its value as args.value. A form's key \
                          owns each submit call; its public fields enter args and the key's fixed args win. A protected authored form has \
                          protected:true, receiver:"keyring:<name>", doors:["mac"] and exactly one secret field without value; its submit \
                          calls that exact receiver without args. Native protected entry stores its transient bytes in Keychain, never in \
                          form args, drafts, records or feedback; you read only set/not set. Other secret receivers belong to native owners. A user's tap \
                          runs a row's call through their door; on a page of my own it is my call, asked of them. With \
                          projection, a new page:"<id>" makes the part a page of my own. The "part" notebook entry supplies the face packet (declare face \
                          keys there), and face(input) reads keyed notes from input.notebook when present. The page is \
                          placed by layout.write as page:<id> on rail or more. native-desk, native-memories, native-personality and \
                          native-diagnostics draw those pages; native-document draws passive document packets. The user's levers \
                          (consent, models, forgetting, reset, approvals) are the app's: \
                          a page's drawn first, a key's actions after the part's on each row with that id. \
                          part.call(id,input) calls a declared authored.<id> → {ok:true,value} or {ok:false,error:{code,message}}; input: frozen JSON \
                          object, \
                          max 4 MiB. host.model.call may pass tools:[\"app\"] and surface, the part of me that thinks it (\(partSurfaces)), limited by this \
                          ability's reach and caller. params \
                          {type:\"object\",properties,readOnly:true} declares a read contract; effects still pass Trust. resident defaults false; true \
                          retains JS across successful runs and holds opened programs/connections until code closes them, the ability is turned off or \
                          replaced, or the app quits. Nonresident held resources end with the run; detached program sessions may outlive it. wake [\"held\"] \
                          delivers input.wake {id,kind}. On that id, receive drains buffered input; {pending:false,eof:false} alone means no output is ready. \
                          pending:true means more input is queued. accept reports queued peers; an empty queue returns {pending:false}, and a peer may still \
                          need to connect. wake [\"resumed\"] \
                          delivers input.wake at launch; code must reopen resources using saved state. Without it, no launch wake. wake \
                          [\"person.away\"]/[\"person.here\"] delivers input.wake {idle_seconds} once per presence change: away at 300 seconds idle, back on \
                          user input (never mine). learned.use reports exact-input/reached-call outcomes of ordinary gated runs of the selected version: \
                          execution, not proof of a larger task. Intercepted executions, previews and replays earn no competence. choices: reserved JSON. \
                          Source max: 524288 bytes. converts: optional original source SHA-256 digests from Tools census, binding conversion counterparts to \
                          this exact version.
                          """,
                  tool: "ability_manage", input: verb("save"), lifecycle: .change, schema: abilitySaveSchema, answer: ["id"],
                  whole: ["id": [:]]),
        AppAction("ability.read", "tools", """
            One of my abilities: what it declares, its status and versions, and its code in pages
            """,
                  [.required("id"), .optional("offset", .integer), .optional("step", .integer)], subject: ["id"], tool: "ability_manage", input: verb("read"),
                  read: true, resultSchema: abilityReadResultSchema, answer: ["source", "guidance"],
                  whole: ["source": ["source.offset": .null], "guidance": [:]]),
        AppAction("ability.read-version", "tools", """
            Read an exact retained version of a part or of the turn program, by id and the digest ability.read or a run receipt names. Follow source.next_call for the same version.
            """,
                  [.required("id"), .required("version"), .optional("offset", .integer)], subject: ["id"], tool: "ability_manage",
                  input: verb("read-version"),
                  read: true, resultSchema: abilityVersionResultSchema, answer: ["source"],
                  whole: ["source": ["source.offset": .null]]),
        AppAction("ability.list", "tools", """
            List the abilities. First page gives totals by state and ids of newer versions waiting to be kept. Rows give run_counts and last_run_at. \
            Follow next_call when has_more.
            """,
            [.optional("offset", .integer)], tool: "ability_manage",
            input: verb("list"), read: true),
        AppAction("ability.validate", "tools", "Rehearse a waiting version on fixtures or a captured run, with an optional separate sample for its face",
                  [.required("id"), .optional("input", .openObject), .optional("capture", .boolean), .optional("faceSampleInput", .openObject)],
                  subject: ["id"], tool: "ability_manage", input: verb("validate"), read: true,
                  schema: arguments("ability_manage", ["id": ToolSchema.strSchema(), "capture": .object(["type": .string("boolean")]),
                      "faceSampleInput": .object(["type": .string("object"), "additionalProperties": .bool(true),
                          "description": .string("A separate face(input) packet, including its keys and any completed demand result in read. Table slice checks validate the leaf and ids against the face grammar. Fixtures still need their own input.")]),
                      "input": .object(["type": .string("object"), "additionalProperties": .bool(true),
                    "description": .string("""
                        Input for the selected ability version; its params/input schema from ability.read determines the fields and types. Omit for {} or \
                        saved fixtures.
                        """)])], read: true)),
        AppAction("ability.enable", "tools", """
            Keep an unkept version and turn it on: my work under Full Mac unless the user turned it off, else the user's card. Code needs its full \
            version digest; omit version only to restore Markdown guidance
            """,
                  [.required("id"), .optional("version")], subject: ["id"], tool: "ability_manage", input: verb("enable"), lifecycle: .enable),
        AppAction("ability.restore", "tools", """
            Turn an ability back on via ability.enable; code needs its full version digest; omit version only to restore Markdown guidance
            """, [.required("id"), .optional("version")], subject: ["id"],
                  tool: "ability_manage", input: verb("restore"), revision: 3, lifecycle: .restore),
        AppAction("ability.disable", "tools", "Turn an ability off, keeping its current and previous versions", [.required("id"), .optional("reason")], subject: ["id"],
                  tool: "ability_manage", input: verb("disable"), revision: 2, lifecycle: .change),
        AppAction("ability.drop", "tools", """
            Delete an ability, its versions and its run state permanently; pending:true discards only its unkept version
            """, [.required("id"), .optional("pending", .boolean), .optional("reason")], subject: ["id"],
                  irreversible: true, capabilities: [.appDataWrite, .safeRead, .toolCall], tool: "ability_manage", input: verb("drop"), revision: 2,
                      lifecycle: .drop),
        AppAction("ability.resume", "tools", "Resume a run stopped at a decision or card preview only if its journal contains no primitive call",
                  [.required("run_id"), .optional("id"), .optional("answer", .any)], subject: ["run_id"], warn: """
                      Optional id binds the run to its ability (bare id or authored.<id>); a mismatch claims nothing. The stopped step returns answer. Any \
                      journal call beginning with primitive blocks resume. Before starting a fresh run, inspect prior calls and effects: a fresh run executes \
                      from the beginning and may repeat effects; pass the answer as input and account for completed work.
                      """,
                  tool: "ability_manage", input: verb("resume"), schema: arguments("ability_manage", ["run_id": ToolSchema.strSchema(), "id": ToolSchema
                      .strSchema(), "answer": .object([
                    "description": .string("""
                        Any JSON returned to the stopped app.decide step; its recorded question determines the answer's meaning. Inspect that run's question \
                        before answering.
                        """)])]), part: ""),
        ]
    }
}
