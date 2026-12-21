# One door: the contract

The agent has one door, `app`: one always-on `app` schema. Through it the agent
reads its home and pages, does actions, finds what it has not used and runs
scripts; pages, action arguments and results travel through that door. Its hand
is the actions it can call straight. Its abilities are JS it wrote or was given;
they join its hand like any other action. The basic actions the app itself
provides (files, shell, the Mac, the Desk and so on) are the app's own actions,
and abilities are built from them. This is a design contract. The lead
maintainer keeps it right and current; a change to the agent's powers or the
user's levers is User's (User, 2026-12-02).

Home and item addressing enter the home engine directly through `app`, without
another tool name. Names such as `elsewhere`, `desk.N`, `approval:<id>`, `mail.N`
and agent/helper rooms resolve to their current owners. Every selected owner read or
send re-enters its full gates under its real name, with session binding,
own-app refusal and authored-verb routing intact. Arrivals retain their item
pointers. Room action lists name existing `app {action, args}` calls.

Home's **Today** section (`elsewhere` in layouts) lists indexed conversations that
moved today when Remember across conversations is on, excluding helpers and the
mind stream, newest first: Home shows 12 and `app {page:"home", item:"today"}`
shows 30, each with a count of the rest. The item's whole-day line counts every
such conversation, not only those listed (`HomeFace+Rows.swift`,
`AgentScreen+Today.swift`).

## One door, every action

`ToolDispatcher.alwaysOnCoreNames` contains only `app`. Ordinary chat
requests offer it alone. The schema is defined in
`AppToolExecutor+ToolSchemas.swift`; `AppActions.swift` owns the
`AppActions` registry behind it.

| Call | Meaning |
|---|---|
| `app {}` | Home's current rooms, places and glance-derived sections, then page descriptions and the action IDs that work on every page; `pages_version` identifies the page/action catalog. `find` supplies permission blockers. |
| `app {"page":"home"}` | The agent's work, arrivals, conversations and places. |
| `app {"item":"<name or ref>","args":{…}}` | Open or act on a name returned by the glance, home or one of its rooms. Message arguments are `text`, optional `conversation` and `expects_reply`. Named fields go in an action's `args`. |
| `app {"page":"home","find":"<words>"}` | Discover matching pages and actions, just like find alone. |
| `app {"page":"context","item":"<conversation id>"}` | Read Context for a conversation. Omit `item` to read the one on screen. |
| `app {"page":"<page>","item":"<optional item>"}` | Read a page or one of its items. Page reads return content first, then a version and `page_actions` with the page's own action IDs and a full catalog link. Abilities without a page stay in Tools, search and the catalog. Bound row actions carry their exact calls. |
| `app {"page":"<page>","item":"actions"}` | Read the page's action catalog for signatures, descriptions and blockers, independently of the page content. |
| `app {"find":"<words>"}` | Discover matching pages and actions. The result schema shows what each action returns. |
| `app {"action":"find","args":{"what":"<words>"}}` | The same discovery reader; `query` is an alternative to `what`. |
| `app {"action":"<id>","args":{…}}` | Run one registered action. |
| `app {"script":"<JavaScript>"}` | Compose permitted app calls in JavaScriptCore. |
| `app {…, "step":"<words>"}` | Any call (a single action, a batch, or an entry of one) may name its step in the agent's own words, one line of at most 80 characters (`ToolNameAliases.stepWords`): they are carried as the step's own `title`, beside its text (`TurnFace.Step.title`, `turn.record`'s `steps[].title`), and the user sees them as the step's name in the Work pane's steps and `kit.draw.steps`; a batch reports `ran` for executed entries and includes `ran_titles` (each executed entry's words, or its name when it has none, in the same order) only when at least one displayed title differs from its corresponding name; its finished step lists them. A named step keeps its name from start to settlement: its finished words read `<outcome>: <step>` in `turn.record`, the Work pane and the phone's transcript, and a turn another door runs gets it from its dispatch trace's `step`. A step the agent did not name is named by what it ran: a batch by its `ran_titles` or `ran`, a script by the actions it called without their arguments (an action id, `find` or `read`). They pass the same secret redaction every step's words pass. An action that declares its own `step` argument takes the flat key as that argument. A longer or multi-line `step` refuses `bad_step`; nothing runs. |
| `app {"actions":[{…},…]}` | Many calls in one, in order, each re-entering the gate chain as its own app call. Nothing is built on a surprise, and nothing the user asked for waits on a step they did not: a step the gate refuses or files on a card is reported in its place and the steps after it still run, while after a step that fails, waits in place on the user, or does not come back as the agent said, later changes do not run; later reads still run. The result names the blocking step and reason, skipped changes and what ran after it (`AppToolExecutor+DoorBatch.swift`). An action's single-valued argument given a list (`args.handle:[…]`) runs once per value when the action is folded or reads for those arguments, under the same law: a failed write stops later write values; reads fan out fully. |

Context reports `waiting` for an accepted turn awaiting its snapshot. Unreadable
evidence or an ended accepted turn without a snapshot reports `unavailable`.

Seen means shown. Home and its rooms tell what changed since the agent last looked, and a look counts as seeing a thing only when the page printed that thing's name: a row past a section's cap, or a change Home did not list, stays unseen and is told again. An older look never replaces a newer one.
[Ongoing work](agent-communication.md#ongoing-work) shares the current job
reading with Home and the turn glance. Only the work rows that reach model
input advance their scoped marks. Seeing a return leaves its judgment open.

`pane.show` takes `view:"steps"`, `"screen"`, `"make"` or `"table"`, with an
optional Make `ref`. `view:"table"` opens the independent table window with its
remembered frame. A closed Work pane does not block it; `pane.hide` leaves it open.
In the HUD, `make` (and Sense) show in the HUD's own Work pane; `steps` and
`screen` have no HUD pane and refuse `work_pane_unhosted`, naming what shows there
instead. Simple and Agent view draw no Work pane, so all four refuse the same way
there (the table still opens).
Closing the Work pane vetoes the invoking turn's non-table `pane.show` and
`pane.set` calls even after the active entry for that turn clears. A close made
before the turn roster arrives holds until the user reopens Work. Those calls
also refuse when the conversation has a different active Mac turn. For a live
face, the veto is checked before changing the held pane and again before the
window opens it.

A pane is a part before it is kept, and it is live. `pane.show {view:"face", id,
title?, face? | code? | repair?, reads?, keys?, until?, dry?, place?, x?, y?, width?, height?, glass?}` shows one
face as a pane of this conversation's: in the HUD as a window of its own, or as the
window Work pane's Pane tab, and the answer says the one presentation the window
reports (`presentation`, below). `face` is a fixed face (the
shape `ability.save`'s `face(input)` returns, with `keys` as a page packet's; its
vocabulary, canvas drawings (which glide between redraws and may move) and side-by-side
`columns` included, is [the one renderer's](designs/one-renderer.md#the-vocabulary));
face code has `kit`, whose `kit.draw` returns finished canvas pieces and whose `kit.stat`,
`kit.gauge`, `kit.table` and `kit.timeline` return the compositions and `kit.view` a view, and `pane.show`'s
guide carries the composition and canvas craft. A composition is a finished block the agent
fills with data (`{kind:"stat"|"gauge"|"table"|"timeline", key, <kind>:{…}}`: one leading
number (its `tone` and which way is `better`), a bounded value drawn as a dial, ring or bullet bar
(`form`) with its range, optional `warn` and `critical` lines (with `low_is_bad` when lower is
worse: when its exact value is past warn its arc turns amber, past critical red, each zone drawn
beside the track by weight and pattern too, its state word under the figure, named by `zones` if
the agent likes) and a `target` marker printed and said exactly, a status
table whose status is `calm`, `trouble` or `needsYou` (optional `columns` head its label and
value columns), ordered events (each with an optional `tone` and an optional `end` making it a span: the same kind
as its time, instant or clock time, never before it, every span in one timeline of one kind)), so a fixed face of them needs no code: its `bind` maps a field to a
path into the pane's reads (`reads.<name>.value.<key>…`; `[]` after a list's key gives a table's
rows or a timeline's events one element each, every field from that one list, in place of literal
rows), resolved on CPU each time the face draws, only from the same masked input face code reads,
so a credential-masked field stays masked. A stat's `trace` (at most 120 numbers, oldest
first) draws as a quiet line beneath its figure once it holds three. One given or bound with
`bind.trace` (from any list, `reads.cpu.past[].value.percent`) is drawn as it is; a stat with
neither whose `value` binds a read's `value` traces that read's `past`; and a pane's stat with
none of these (a figure face code computes) traces its own drawn values, carried from the
pane's last published drawing (`PartFace.traced(after:)`). The view keeps no trace of its own.
A line, bar, area or point chart's series may bind in place of `points`: `{name, bind:{y, x?, low?, high?}}` (low and high, both or neither, its uncertainty band, taken only
on a line, point, or single or grouped area chart; a row whose low lies above its high draws no band and is named among the misses), each a path taking every
element of one list (`reads.cpu.past[].value.percent`), at most 512 drawn. Only an `x` left
out counts the elements in order; a bound `x` that does not resolve, is neither number nor
words, or is not the kind every other x of the chart is (all numbers or all words) leaves that
point out and is named with its row among the binds that missed, and a stale read gives the
chart one stale note. A bound field whose read is stale says so with the last
time its read confirmed it; one whose path does not resolve draws the composition's empty state,
never a value, and the face's own reading (the show's answer, `{view:"face", id}`, a kept page's
words) names each such path and why, a list's misses with their row. A bad composition or bind is refused with its whole shape and one
example. A kept pane keeps the reads its binds name, so its binds stay live;
face code has `kit`, whose `kit.draw` returns finished canvas pieces (and
`kit.draw.steps({id, read | rows, show?, ended?, width?, limit?})` a whole
step-list block: a state mark for pending, running, done, failed, dropped and
unconfirmed (any other state reads unconfirmed; a done check in neutral ink, the
running step's one live dot, red only for a failure), the step's words (a leading
"Completed: ", "Running: " or "Failed: " dropped, since the mark says it; a step's
`title` when it carries one, else a bare slug spaced and sentence-cased) on up to
two lines (a canvas text with `lines: 2`, broken where it is drawn) before they
are cut and, in a column kept for it on the right, a finished step's time start
to finish when it is a number (the running step shows none: its live dot says it
is running); a summary line above when there is more than one step ("N steps ·
total elapsed", with "N failed" in red in a dark well on its right only when one
failed), the newest
12 with how many came earlier (at least, when the record counts them), and its
read's staleness or failure beneath, never a fresh read's "just now"; its canvas
stretches at its time column, so the words take the pane's whole width;
`steps()` and `steps(null)` draw "No steps"; at most
24 running marks breathe, the canvas's moving-item limit, and every row still
draws; given a
`turn.record` read it draws the record's declared plan first, when it has one,
under a small Plan caption, then the receipt steps under Steps; `show:"plan"` or
`show:"steps"` draws only the one; the plan, like `rows`, is labelled declared
progress and never draws a check; a running mark breathes only while the turn runs and the read is
fresh, and a read not yet answered draws still words, never a moving
placeholder), and `kit.draw.list`, `progress`, `tiles` and `hero` whole blocks
(a labelled list with trailing values, labels over thin tracks, a grid of stat
tiles, one big number with its change and trace: [the one renderer's
kit](designs/one-renderer.md#canvas-and-columns)), and `pane.show`'s
guide carries the canvas craft;
a view block (`{kind:"view", key, view:{src, …}}`, and a canvas `image` item for a picture)
shows any source of pixels by one string `src`: a file on this Mac, an http(s) address or a
Make piece, or a string a read returns through `bind` (today a path `files.spotlight` finds, a
`files.list` folder path and entry name or `make.read`'s ref joined in code, an http(s) address a
read holds; a screen capture from `mac.look`, `page.screenshot` or `browser.screenshot` is no
source). Every source of a pane's face is
admitted where the pane is published (`ConversationPanes+Sources.swift`), never in the view: a
file through the fence attachments keep (`SecurityCenter.fencedAttachment`), reaching the window as
a read-only bookmark; an address only where `browser.open`, previewed through the door
the pane was shown through (the call's own Trust envelope, origin and approval decision), would
open it with no card and no refusal, asked once per address each time the pane is shown (a pane
that comes back with the HUD shows again only the addresses a turn of the agent's admitted, each
asked of `browser.open` once more, previewed through the app's own background door; an address no
turn admitted stays refused until the pane is shown again; a dry show admits its sources the same way and holds no live slot); where it
would ask or refuse, the view draws it refused; a
piece at its newest or named version. A refused, missing or unreadable source draws a quiet named
state, never a blank, and the pane's words say what and why. A pane plays at most 4 live pages and
movies, all panes 8; a face holds at most 12 views. A pane holding a refused live source is admitted
again when another pane closes, and one holding a piece when Make's shelf moves (`MakeStudio.Shelf`'s
watched metadata), so it redraws without a re-show. A file's grant stays on this Mac: a pane's
snapshot is transient (`PartFaces.publishTransient`), held for the Mac door and the window feed,
never among the page snapshots the phone's `faces.json` is built from. A live page is non-persistent (not the user's
logins, not the built-in browser's session), refuses new windows, downloads and `file:`, and plays
media only on the user's gesture; a movie is muted until the user starts its sound; both pause when
they are not seen (their pane covered or away, or the block scrolled out of it). A picture is read
four at a time and stopped as it reads past 64 MB. A pane showing any source is not kept: one
calculation over its resolved face (binds included, so a `view.bind.src` counts) draws its Keep
unavailable, saying why in place, says so in the pane's words, and refuses a Keep that reaches the
door anyway `keep_has_sources`, since only a live pane admits sources;
`code` is JavaScript defining `function face(input)`, a pure projection drawn
again on CPU, no model, in the same sandboxed projection host a kept part's face
runs in (`Parts.face(source:)`: no actions, no notebook, no primitives). Its
input is `{controls:{<row id>: value}, reads:{<name>: {value, at, age, stale} |
{error, at, age, stale}}, now}`: `value` is what the read answered, for an ability
what its run returned, never the run's receipt (`ability_run`, `calls`, `effects` and the
rest), and for any other action its answer without the door's receipt. A re-read whose
value, error and freshness are unchanged publishes nothing and draws nothing; an equal
answer that clears a stale or failed state publishes. `age` is seconds since the read last answered
(stamped when the face draws, never a cause to draw), and `stale` is true once an
`every` read's last good answer is older than 2.5 intervals or a read failed while
a good value is retained; a failed re-read keeps the last good `value` and `at`
beside its `error`, a failed read with no good value before it is never stale, and a stale
answer carries `confirmed`, the last time a read gave it. Each answer also carries `past`,
its recent good answers as they changed, `[{at, age, value}]` oldest first: every answer,
first, repeated, failed or a settling turn's last, passes one bounded merge
(`LiveFaces.Outcome.after`) that keeps at most 120 within the last hour and 256 KB (an
answer bigger than that is not kept), held with the pane's live reads, gone when it closes,
begun again when a read is renewed or a pane comes back. When the face draws, samples older
than an hour are left out, and the reads' pasts share what the 4 MiB face input, less a
64 KiB reserve, has left after the current answers and controls, newest kept first, so a face that drew before still
draws.
`reads` (at most 8) names read-only door actions, each
`{action, args?, on?:[signals], every?:seconds}`: `on` takes the signals a part
hears (`turn.ended`, `network.up`, …), the turn record's `turn.step` and
`turn.plan` (heard only by a `turn.record` read of the turn that moved; one
move carrying both reads it once, and a read runs once at a time with at most
one more owed), and `file.changed:<path>`; `every` is at
least 5 seconds, refused by name below that, and held on the one clock. At show
each read runs once through the calling turn's own authority (an action that is
no read is refused `not_a_read`, naming it), the face draws once, and a face
that throws or draws no face refuses the show with its words and
`argument_path`: nothing is shown. A face whose rows do not bind to its `keys` refuses
`bad_face` after its reads have run, saying nothing was shown, its path the whole face. `dry:true` runs that whole show (the decode, every
check, each read once through the turn, the code once, the compositions' admission and
the presentation gate) and stops at its last step: nothing is published, placed or
put on screen, and nothing is kept (a fixed face it refuses as `bad_face` is held for repair,
below). It is admitted first: a dry call that is not
`view:"face"` with a face or code and no `close` refuses `dry_needs_face` before anything
runs or is listed. It answers on the show's own receipt with the show's words, prefixed as
only tried, `tried:true`, `changed:false`, `image` (whether the drawing `pane.look` would make
of it, `width` wide when given, came with it, and if not, why), and the place and size asked
as `requested`, never applied. A face is checked whole in one pass, the same walk for a show,
its dry run, code's returned face and a page's admission (`PartFace.decode`, `PartFace.admitted`):
the `bad_face` refusal lists every part refused for its shape (a section, row, control, row
action, form field or block, a block by its kind, a composition, chart, canvas item or view),
whether a key it does not take, a field it must have or a value of the wrong kind, each naming
where (`face.sections[0].rows[1].title`, an odd key quoted as JSON), only what kind of thing
was given there (nothing, null, a Boolean, a number, text of so many characters, a list or an
object of so many) and what that part takes, `?` marking what may be left out, each teaching
said once; no line repeats a supplied value, path, source or id. The first 12 by place in the
face are listed, with how many more (past 64, "more than 64"), and the first names the wrong
field as a fixed face's `argument_path`. A part that is not an object or a list is named and only
what lies inside it goes unchecked; an invalid field never hides a check of a field beside it; a
section the walk refused is not decoded again
(`PartFace+PacketValidation.swift`, `PartFace+Faults.swift`). A fixed face refused as
`bad_face` (a dry try's included) stays the agent's composition until the turn ends: it is
held on the turn by the pane's id with the title, reads, keys, until and glass that call gave
(`UnfinishedFaces`), the
refusal says `face_held:true` and its `try_instead` is the repair call at the first fault's
path, with `dry:true` when the refused call was dry, so following it tries again and never
shows what was only being tried; showing it is a later call without `dry`. Only `bad_face`
holds: no other refusal touches what is held. The same `pane.show {view:"face", id,
repair:{at, value}}` (or a list of `{at, value}`, applied in order) puts each value at its path
in the held face, `at` spelled as a fault names it (`face.sections[0].rows[1]`, `args.` before
it accepted), `value` null removing a key or item that is there (removing one that is not
refuses), an index one past a list's end appending. The door mends it before admission, so the
mended arguments meet the same checks a whole face meets, a script's credential check among
them, and the mended face goes through the ordinary show: nothing is published until it
draws, and it shows under its id with the held title, reads, keys, until and glass unless the
repair call gives its own. A mended face refused as `bad_face` again is held in its place, so
the newest refusal's paths always name the held face; a repair that cannot reach its path
refuses `bad_repair` and changes nothing held; a repair with no held face refuses
`no_held_face`, saying so; a show of a face or code under that id that succeeds, not a dry
one, lets the held face go. Code's faces are not held. The part is made for each turn's own
id where its dispatch opens (`TurnDispatchClosure.withTurn`, a helper's turn and a part's
thought included) and cleared when that turn settles, cancelled or abandoned
(`AppToolExecutor+UnfinishedFace.swift`). An id no pane holds answers
`no_pane`, saying a pane exists only after a `pane.show` of it succeeds and a refused show's
faults are in that call's result. `id` follows the own-page id rule and names
no kept page or place. A conversation holds as many panes as the agent shows, each
by its id (`ConversationPanes`, each published at
`pane/<session>/<id>`, `PageFaceKey.pane`); a pane that stays until it is closed also
has its own ask (the title only when the agent gave one, never one its face drew; face or
code, reads and keys as given, its glass, the addresses it was admitted, and the place and
size the agent last gave its window, a later place or size merged with it axis by axis
(`place` drops a remembered `x` and `y`; a dimension not given keeps the remembered one);
never the published face, so no file grant reaches the disk) written to `panes.json` in the
app's data whenever it is shown or placed. Closing it ends its presence, not the agent's
knowledge of it: when it closes (the user's Close, the agent's `close:true` or `pane.hide`,
one not yet back included) its ask stays in `panes.json` marked closed, the newest 12 closed
panes kept across conversations; it is forgotten when its conversation is archived or Keep
makes its id a page. A timed pane or one shown with `until:"turn"` keeps no ask, open or closed. Like an
open ask, a closed one is not touched when a memory is forgotten. `pane.room` (as `closed`,
each by id and the title the agent gave it, if any) and `{view:"face"}` alone list this
conversation's closed panes, never one whose id is now a kept page; `pane.show
{view:"face", id}` with no face or code brings a closed one back through the same show (its
given title, face or code, reads, keys and glass), its reads read afresh through the calling
turn, a title its face draws drawn afresh, its admitted addresses starting empty so only this
turn's previews admit them (the saved set serves only the HUD's restore), `until:"closed"`
unless the call gives another, `glass` on the call over its own, and its window placed where
the agent last placed it, merged with any place or size the call gives; the answer says it
came back. A cancelled call ends as cancelled. When the HUD
comes up (it tells the body, `FaceAct.hudUp`), each one not held comes back through the
same show, its sources admitted afresh and its reads read once under the app's own read
authority, with no turn step, published only if its ask is still kept at the show's last
step. Its window opens quietly (`PaneRoom.Ask.quiet`): ordered in behind the panes already
up, raising, reordering and focusing nothing, where the user last left it, at the size the
user's hand made exact (`HUDLayout`'s place keeps it), else where the agent last asked; one
already open is left alone. A restore that is stopped (the window process gone) keeps every
ask; one that will not show is dropped, and `pane.room` names it with the reason
(`ConversationPanes+Restore.swift`). Showing a face or code again with the
same id replaces that pane in place with a fresh revision, and a new id adds a pane
beside the others. `{view:"face", id}` alone shows it again with its existing live
feed and reads it back as prose with each read, its causes and its last answer's
time or error (`pane.read` reads its declaration back as a value, below); `{view:"face"}` alone lists this conversation's panes and changes
nothing. `close:true` retires the pane `id` names, or without `id` every pane of
this conversation. `pane.hide {id}` also looks only in this conversation. A
[scheduled thought](INTENTIONS.md) can run in a different conversation, so
give a temporary pane its deadline when showing it. `pane.hide {all:true}` retires every
pane the agent holds in any conversation (`pane.hide` with neither closes the Work
pane, as before). Closing a pane that is not open succeeds with `changed:false` and
`effects:"none"`, saying it is already closed, and asks the window only to read the room, so a
pane reopened meanwhile is never closed by it. A close answers with verb `close`, naming each pane closed; pane
actions answer and refuse with target `pane`. A pane ends with the app (one kept until
closed comes back with the HUD), when its conversation is archived, when
it is closed, or when its turn or deadline ends and the HUD lets it go.
Each end withdraws its reads.

`until` names how a shown face lives (`ConversationPanes+Until.swift`).

- Use `until:"closed"` for a pane the user asked to see. It stays until the user or the agent closes it.
- Use `until:"turn"` to show work in progress. The pane settles when the newest turn that showed it ends.
- For a temporary HUD pane, pass `until:"in 15 minutes"` on the show. The same call
  with just `{view:"face", id, until:"in 15 minutes"}` gives an existing pane a deadline.
  Use a positive duration in seconds, minutes, hours or days from admission, or
  `until:"at <ISO time with offset>"` for a future instant. The answer gives the
  resolved time in UTC. No queue step or model run is needed.

At a deadline the pane stops interval reads, keeps hearing signals and publishes
the current drawing as leaving, with the same hold check as a turn ending below.
In Work it settles and stays. The deadline belongs to the exact conversation,
id and showing. Closing, keeping or showing it again cancels that deadline.
Changing only its glass keeps the showing and its deadline. A dry try sets none.

An explicit `until` wins. With none, a re-show keeps `closed` or `turn`. A new pane
or a new showing of a timed pane takes the user's standing choice,
`hud.set {pane_until}`, `closed` by default. An id-only re-show in a later turn
binds a `turn` pane to that turn and rebinds its `turn.record` reads, reading them
once through it and serving them anew. The show reports when the pane leaves.
An invalid or past time or unknown value refuses `bad_until` at admission.
Giving `until` without a face show by face, code or id refuses `until_without_face`.

A pane's `turn.record` read, its action resolved as the door resolves it,
always reads the turn that showed it and hears `turn.step` and `turn.plan`; one
naming another turn refuses `turn_record_other_turn`, so every re-read and a
Keep stay on that turn. For `until:"turn"`, when that turn's record settles (its terminal trace
persisted, its lifecycle gone or ended, or its conversation gone; a turn already
settled when the pane is registered settles it then), the pane's `every`
interval reads stop (one that also names signals keeps hearing them), its
signal-driven reads stay heard, so a late receipt or the turn's own end time
still draws. Its `turn.record` reads are read once more first, so the drawing it
settles on is the finished turn's, and that drawing is published as leaving
(`PartFaceSnapshot.leaving`, on the same `version` the window draws); a pane
whose turn had already ended when it was shown is settled but not marked leaving.
The leave is that one fact, decided once, on the main actor, by the HUD window
drawing that version: unless the user has hold of it (the pane would receive a
click at the pointer, its window is key, it is being dragged or resized, or the user moved,
resized or acted in it, Keep included, since it opened), it closes through the
same Close the user's tap makes, which retires the pane and forgets its frame;
held, it stays settled in place until the user or the agent closes it, and that
version's mark is not looked at again. A re-show publishes a new version with no
mark, so an older turn or deadline never closes it, and a close begun on the leaving version
is checked against that version at each try, so a replacement ends it. With the HUD off (the Work pane's Pane
tab) or no window, nothing reads the mark and the pane stays settled in place.
Leaving with a line under the conversation that shows it again is not built.

In the HUD each pane is a window of its own (`HUDPane.own`, keyed by its page key;
`HUDController.framePane`), placed, sized, dragged and resized apart from every
other, as many at once as the agent shows; no cap, since nothing breaks without one.
The agent places it with `place` (`center`, `left`, `right`, `top`, `bottom`,
`top_left`, `top_right`, `bottom_left`, `bottom_right`, on the display the pane is
on) or `x` and `y`, the glass's top-left corner in points from the main display's
top-left with y down (−20000 to 20000, so any display; either beside `place` moves
only that axis), and sizes it with `width` (160–8000 points) and `height`
(100–8000), either alone keeping the other and the pane's resting corner: the top-left, or the right or bottom edge when the pane sits flush against it; a held pane eases to its new size. Given no `height`, a pane is as tall as its drawing: it opens at the drawing's height and follows it as it grows or shrinks, its resting corner held, between a floor of the title bar, one row and the strip and a ceiling of the lesser of 70% of the display's visible height and the room between its resting edge and the visible frame's far edge, so it never grows off the display, past which the face scrolls; a show of a pane that follows its drawing answers once the revision it published has measured (body, bar and strip) at the pane's own width and the window has taken that height, so the answer's frame is the settled one and `settled` is true; when it cannot, `settled` is false and the answer says why in plain words (a newer show replaced it, its height is fixed, the user's hand has it, it cannot draw, it closed, or the call was cancelled), and a pane closed before its window opened answers that its window is not open (`presentation` `closed`); the window settles every wait on a revision its pane's slot no longer publishes, once each, as soon as it sees the newer presentation published (drawn or not), and a late show of a displaced revision answers at once without touching the newer one's wait; a `height`, or the user resizing the pane by hand, is exact and ends that for the pane. Width never follows the drawing. The window process
fits them to the visible frame of the display the pane lands on; the floor keeps
the title bar's grip and Close usable. A value outside its range, or a `place` not
listed, refuses `bad_frame` naming its `argument_path` and shows nothing. While the
user is dragging or resizing that pane, the user's hand wins and nothing moves. A
new pane given no place opens on the free spot nearest beside Presence: inside the
visible frame, its glass a margin clear of the other panes, the frontmost app's
windows (when the app itself is in front, as while the user types in the HUD, the
app's whose window stands frontmost behind it) and the pointer; only when the screen holds no such spot does it step down and right past
any pane whose top-left it would share. Each window's frame, whether the agent
placed it or the user dragged it, is kept in `HUDLayout` under its key. A show
that repeats the position (or the size) it last gave an open pane does not move (or
resize) it, so a pane the user dragged stays where they put it; only a new position
or size from the agent moves it. The title
bar's Close on a live pane is the user's tap on its Close lever (the same act,
admitted the same way), so the pane retires; on a kept page's window it only hides
the window, which the places open again. Tossing the pane forgets its frame. Keep
turns the window into the kept page's (`page/<id>`) in place, and that frame is
kept across closes: the kept page opens there again. Kept pages, places and
threads stay in the single page pane; Look, Make and Sense show in the HUD's Work
pane beside it, so the page stays. `pane.room` (a read; nothing moves) reads the room, and
every `pane.show` and `pane.hide` that reaches a window process answers with it as
`room` (`PaneRoom`): `displays` (each display's visible frame), `hud` (the HUD's own
panes on screen: chat, presence, views, orb, page, work), `panes` (every pane window of
the agent's, with its `conversation`) and `front` (the frontmost app's on-screen
windows, read the same way, each named by the app, frames only, from the window list's bounds, which
need no Screen Recording grant; never the app's own; `null`, and said so, when
unreadable or when no other app's window shows), each
`{name, x, y, width, height, display, on_screen}` where the glass is, in the same
points `x` and `y` take; a show also answers with `frame`, that pane's window. A
window still settling toward a place or size is reported at the frame it settles
to, so the answer carries the frame applied. With
the HUD off the Work pane's Pane tab shows the pane the agent showed last in that
conversation, and place and size are not applied; the answer says so. A pane is
one pane wherever it shows: what the user typed, selected, unfolded and scrolled to
goes with it from its HUD window to the Pane tab and back (and is let go when the
pane is), and leaving the HUD turns the Work pane to its Pane tab when the pane it
holds for the open conversation, the one the agent showed last, was showing in its
own window. A show
(`presentation`), `pane.room` (`presentations`, one for each pane this conversation
holds, each HUD pane resolved on its own) and `pane.look` (`presentation`) all answer
with the one presentation the window reads from what it shows and from the presentation
a live host has mounted on screen, judged with the asking turn, in the window's words:
`visible` (its current presentation mounted in its own HUD window, or on the Pane tab
of the open conversation in Advanced with the Work pane on that tab), `drawing` (its
place is open but that presentation is not drawn yet), `held` (on the Pane tab behind
another pane, another tab, a closed Work pane or a hidden window), `other_conversation`,
`waiting_for_advanced` (the window is in Simple or another view that draws no Work
pane), `closed_by_user` (the user closed the Work pane during the asking turn), `closed`
(its HUD window is not open) or `undrawn` (the window could not draw it, and why). A control or
form the packet gives no setter is bound to the pane's own `pane.set`: what the
user moves is kept by row id in `controls` and the face drawn again, and no turn
runs. A face is drawn
again only when its input changed (a control moved, a read gave a different
answer, or a read went stale or fresh again), and published only when what it drew changed, except that a move
the user's hand made is always published, so the page's revision moves with each accepted move. While the user drags
a slider bound to `pane.set` at the Mac, its value goes out as it moves, one at a time, each after the last move was
accepted and its redraw arrived, and the release by the same rule. A pane is live only
while a window holds its page on screen (`LiveFaces`, told by `PartFaces` when
a page comes into or leaves sight): unseen, nothing reads; seen again, the face draws
again with its reads' true ages, missing readings run, and caused readings refresh
unless checked within five seconds, with `turn.record` exempt from that delay. Afterwards a read runs as a page's own read
(`tools.pageRead`'s path, the app's authority, the same action and args); a
failed read reaches the face as `{error, at}`, beside its last good `value` and
marked `stale` when it had one; a read that stops answering on its interval is
marked `stale` by its own hold on the one clock, the one redraw time alone
causes; a face that throws shows one
plain failure row in its place until it draws again. The stem's levers beside
it are the user's: Send, Keep and an ask first set the edits still pending in the
pane's own setters (its text fields, folded, filtered or not, and its forms, through the
form's own validation), one at a time, each from the revision the last one published and
only while the same presentation still holds that control, then act at the newest
revision; when one is not taken the fields keep what the user wrote, the act says so and
nothing is sent or kept. A setter the packet gives is never run this way: its draft waits
for the user's own submission, and protected entry is never touched. Send (drawn only when the face holds a control or an ask; a
pane that only shows has nothing to send) starts one hidden card-answer turn here
with the words
`The user sent the pane "<title>" (<id>). Its values now: …`; Close retires it,
bound to the presentation it was drawn on (`shown`), so a Close drawn before a re-show
refuses `pane_replaced` and the newer pane stays;
Keep saves it, with the tap's authority and through the same `ability.save` and
`ability.keep` doors and their gates, as a part of the same id
(`face:{page:id, projection:true}`, reach empty); then the pane retires and the
kept page opens where it was. A fixed face is kept as its packet with current
values and setter-less controls bound to `authored.<id>`, and with the reads its
compositions' binds name (none when it binds none), so its binds are fed the same way; code is kept as the
same code, with its reads declaration and control values in the notebook
(`{controls, reads, keys, title}`), and the kept page is live the same way, by
the same feeder: its notebook's reads are read while the page is on screen and
reach its face as `input.reads`. A failing face is not kept, by the same one
calculation (`face_failing`). A refused step is
Keep's answer and the pane stays. A link on the pane (an approval's included) is
followed through the page's own link handler, an approval opening its detail sheet,
and a link that fails says why under the pane.

`hud.set {chat:"folded"|"open", locked:true|false, pane_until:"turn"|"closed", glass:{tint?, clearness?}|"default"}`
takes any of them. `chat` and `locked` change the HUD through its own controls
without taking keyboard focus and return both current values and the
`pane.room` reading; they require an attached window in HUD view and name the
current view when they refuse outside HUD. `pane_until` is the user's standing
choice for a pane shown with no `until` (above): `closed`, the default, or
`turn`; the agent sets it when the user says they want panes gone once the work
is done, or kept. It is a preference (`nativeagent.paneUntil`) read at each
show, set without a window and answered as `pane_until`; any other value
refuses `bad_input` before it runs. Beside `chat` or `locked` it is saved once the window
has applied them. `glass` is the HUD's glass look (`GlassLook`), the one material its chat,
presence and panes are drawn in: `tint` is `#RRGGBB` or a tone token (`accent`, `good`,
`warn`, `bad`), `clearness` how much desktop shows through, 0 (solid) to 0.7 (clear); with
none set the glass is today's, black at 0.33, and `"default"` goes back to it. It is a
preference (`nativeagent.hudGlass`), saved without a window like `pane_until`, and every
HUD surface crossfades to it. A pane's own `glass` on `pane.show` is drawn over it, field
by field: `"default"` gives the pane back the HUD's, and with none a re-show keeps the
pane's own; `{view:"face", id, glass}` changes only the glass, in place: the held pane's
look is published and nothing else (its face, reads and presenting turn untouched, a quiet
pane left quiet, its window neither raised nor reordered). The look rides on the pane's presentation (`PartFaceSnapshot.glass`). The
words always read: the words' own dark edge (`GlassLook.edge`) is today's halo up to
today's clearness and deepens and widens with it past that, and the ground drawn is derived
from the asked look in one place (`GlassLook.drawn`), over a white desktop under the whole
stack words can sit on (the pane's ground and brightest sheen, a nested surface's ground and
sheen, and the 14% hover wash), the clearness capped and then the tint darkened, its hue kept,
until the white words and the secondary words both read at 4.5:1 against their edge. Every
`hud.set` and `pane.room` answer says the HUD's glass (`glass`: what was asked and what was
drawn, with the bare stack's measured `contrast` and `secondary_contrast`, the `edge`, the
`edged_contrast` and `edged_secondary_contrast`, `edge_carries` when the edge is what holds
the words past the bare stack, `solid` and `solid_contrast` for Reduce Transparency's solid
ground, and its `source`): `hud.set` knows only what it saved (`source:"saved"`; each window
draws it once it reads the change), while `pane.room` gives the look the window resolved and
whether Reduce Transparency draws it solid (`source:"window"`), and a pane's own glass in the
room is resolved over that; a show that gives `glass` or holds its own says the pane's, and
`room` names a pane's own glass beside its frame, and what keeps a pane from drawing
(`issue`) when something does. Keep carries the pane's glass to its kept window. A bad look refuses `bad_glass` naming
`args.glass`; `glass` on anything but `pane.show view:"face"` with an id refuses
`glass_without_face`. A colour never carries meaning alone.

A tap can be the user's word to the agent: the same door as Send, with the tap's
identity added. A face marks what the user may tap to speak. A row's
`ask:{label, tell?}` draws a button in that row (the renderer's ordinary button,
`label` one line of at most 40 characters; a row that asks holds no control), and any
canvas item, a group included, may carry `ask:{tell?, label?}`, named by its `id`,
`label` or `text`: its drawn bounds, at least 28 points square, become a tap target
(the topmost asking item wins, the pointer is a pointing hand) and an accessibility
button; at most 40 items of a canvas ask. `tell` is any JSON value the face chooses,
at most 2 KB written out. `PartFace.bound` binds each ask to `page.ask {asked, label,
tell}`, and no packet key may call or name `page.ask`. The tap is admitted as any row's
is, its call matched to the face as shown (`PartFaces.actOutcome`), and then starts
Send's one hidden card-answer turn with the user's authority in the pane's
conversation, delivering `The user tapped “<label>” on your pane <id>.` and
`{pane, asked, tell, controls}`, every control's current value
(`NativeAgentEngine+Asks.swift`). It never cards and adds no authority beyond a message
from the user there: the turn is an ordinary turn under the conversation's Trust. The
pane stays open and unchanged; the turn may `pane.show` or `pane.set` it. While a turn
runs in that conversation (its `busySessions` slot), this one included, the pane's asks
are held: drawn dimmed, read `(held: the agent is answering)`, and a tap is refused, not
queued. Only the user's tap at the Mac fires one: `pane.set` moves controls only, no
own-control name rings an ask, and another door refuses it. A kept page keeps its asks
and holds no conversation of its own, so its tap speaks in the conversation the tapping
window has open, naming the page (`page` in place of `pane`), and is refused
`conversation_required` when none is open; a kept page's asks are not dimmed, and its tap
while that conversation answers is refused. The pane's words name what on it asks, its
reading marks a row `[asks: <label>]` and a canvas item `asks`, and `pane.look` draws
them as they look.

The agent sees and moves its own pane without the user's hand.
`pane.look {id?, page?, surface?: "hud"|"window", width?}` (a read) has the
window process draw the pane (or `page`, a kept page of its own) with the
shared `FaceView` and its Send/Keep/Close strip (on the HUD look the bar carries the
title and Close, so the strip there draws neither; held at its foot, as the live pane
holds it: the face scrolls above the strip, which no face pushes out of view and no filter hides; a drawing past the height cap cuts the face, never the strip) in a window never ordered in,
at 2x (`drawPane`, `PaneLook.swift`); on the HUD look its glass is the solid ground of its look (the pane's own over
the HUD's). `surface` defaults to where the pane shows
now, else the HUD. When `width` is omitted, a pane showing in the HUD is drawn at
its window's own width and height (the glass, as `room` gives it), the visible Work
pane at its measured width, an offscreen window drawing at the Work pane's stored
width, or 420 (HUD) or 520 (window) when no such width applies; with `width` it is
drawn that wide, as tall as it runs. A widthless look at the visible Work pane
reports `pane_layout_pending` while its first measurement is pending. Widths are
`pane.show`'s, 160–8000 points (`PaneRoom.widths`), and the answer identifies a
measured width limited to that range. It also says, for a pane, the same one
presentation a show answers with (`presentation`, judged with the looking turn), and for
a kept page whether the user has it on screen (`PartFaces.seen`). A look at a closed pane a show brings back
draws nothing and reopens nothing: it refuses `pane_closed`, saying how to bring it
back. The image reaches the turn the way a look's pixels do, with
no frame_id, beside the pane's words, and stays with the turn even when another step of
the same call fails: a call's delivered images are dropped only when it was stopped
(`TurnEngine+DispatchRound.swift`); with no window process it refuses
`no_window`. Kept page lookups return inventory and claim failures from the
page owner, including `page_claim_conflict` for competing claims. A successful
inventory read with no matching claim returns `no_page`. The pane lookup
covers this conversation's panes; `id` may be left out only while it holds one, and
otherwise refuses `pane_id_required` naming them.
`pane.read {id?}` (a read) reads the pane back. Its answer key is `declaration`: what
`pane.show` last accepted for the pane, as a value the agent can pass back (`view`, `id`, the
title the agent gave, `face` or `code`, `reads` and `keys` as given, `until`, the pane's own
`glass`, and for a pane kept until closed the `place`, `x`, `y`, `width` and `height` it last
gave), masked as the turn's trace masks arguments (`TurnTraceRedactor`), whole
(`declaration_has_more:false`), needing no window (`ConversationPanes+Declaration.swift`).
`revision` is the presentation identifier that `pane.show` also returns. A re-show gives a new
one. Live redraws, glass-only changes and the user's moves can keep it as the content changes.
When masking changed any part, `declaration_masked` is true and those parts must be given again, not passed back. `pane_state` is `open`,
`closed` (a pane kept until closed, from its ask in `panes.json`, with `closed_at` and no
revision) or `waiting` (kept until closed and not back since launch: it comes back with the
HUD); an id nothing holds refuses `no_pane`, since a pane shown until its turn or a time keeps
no declaration once it closes. Then it reads each view in an open pane as the window holds it: a source
that failed to load or play after admission says why, and each live page gives, from one
snapshot of the page the pane was admitted with, the address it is on after the user's
clicks, its title and the text in its viewport, or why it could not be read (refused, not
seen, an earlier source still in the window, failed); every field and the words built from
them pass the redactor `browser.read_text` uses, an address loses its user and password, and
the answer is marked as web content; with no window process the views are said unread
(`views_unread`) beside the declaration.
`pane.set {id?, controls:{row: value}}` moves controls as the user's hand does
(the control state is kept, the face drawn again, reads untouched) under
`pane.show`'s gate and fence, never carding; a row that is no control, or a
value that does not fit it, refuses naming `args.controls.<row>` and moves
nothing. It answers with the pane's words. Send and Keep stay the user's;
`close:true` and `pane.hide` are the agent's Close.

A step in `actions` may carry keys of its own beside its call (`expect`, `as`,
`cleanup` and `step`, its name in the agent's words); they are read by the batch
and never reach the action, except that an action declaring its own `step`
argument (as `ability.read` does) takes the flat `step` as that argument. `found` and `only` are one-key reference values
accepted inside `args` or in `page`, `item`, `find` and `expected_version`. The `app` schema's `actions`, `expect`, `then_say` and `with`
descriptions (`AppToolExecutor+ToolSchemas.swift`) are the grammar, and
`AppToolExecutor+DoorBatch.swift` the receipt fields. The laws:

- A bare string `expect` over the whole result is looked for in every value
  the action returned. The match skips field names, receipt bookkeeping such
  as `action`, `status`, `execution`, and `decided_by`, and values that only
  echo a step argument. When the door wraps an action's answer in `result`,
  its outer `page`, `label`, `owner`, `side_effects`, and `underlying_call`
  are stripped before unwrapping. `found` and `only` read the projected answer.
  Script action calls add `call` and `effects` to projected objects and
  receive the original receipt when the projection is a list or a scalar.
- A step that ran and is not as expected stops the deed as a failure does:
  the batch is not `ok`, and `surprise` shows what was actually at each place.
  A step that runs after the stop is not judged, and its receipt says so.
- A `found` or `only` reference that cannot be resolved means the step does
  not run and the deed stops there. `only` never picks among several: a list
  of none or of several is a value that is not there, and so is a list of one
  that is not the whole collection. The object holding the list decides, and a
  list is whole only when nothing there says there is more or that it is unknown
  (`AppToolExecutor.doorReadsOn`), judged in this order. First the whole result:
  a partial or incomplete read, `total_is_complete: false`, incomplete coverage,
  a retained result that was not kept whole (`full_result_retained: false` or
  `omitted_bytes` past 0) or a source that continues is never whole; coverage
  that says complete speaks for the scan, not the list. Then the list's own
  markers (`<list>_has_more`, `next_<list>`, `<list>_offset`, `<list>_count` or
  `<list>_total`, `<list>_omitted`, `additional_<list>`, `<list>_truncated`
  beside it) decide when it has them. Otherwise the holder's explicit marks of
  more: `has_more` true; any nonempty next offset, cursor, page or page token,
  `next_after_id`, `continuation`, `earlier_before`, `older_before_*` or
  `source_continues`, even beside `has_more: false`; an `offset` past 0, or a
  `start` or `skip` past 0 where it holds a list; a `page` past 0, or a span
  beginning at `page` and covering `pages_read` (one when absent) that ends
  before `page_count`; `truncated` true or a nonempty list of reasons; `at_limit`,
  `limit_reached` or `more_matches_in_page` true; `omitted` past 0; a stray
  `*_has_more`, `*_omitted`, `additional_*` or `*_truncated` naming no other
  field it holds. Only after all of those does a total count, and only when the
  holder holds exactly one list and declares no other `unit` for its counts: a
  `total`, `total_size`, `matched_count`, `matching_sections`, `matching_total`
  or `total_pending` larger than that list is more, a `total` equal to it proves
  it whole, and without either a list as long as its declared `limit` or
  `row_cap` with no `has_more` is unknown. A total speaks only for the collection
  it belongs to, so a holder of several lists gives each that needs one its own
  `<list>_total`. `only` resolves an actual list of one: a path that picks the list's
  member by index does not satisfy it (`found` chooses a member), and a path
  that reaches no list is read as `found` reads it; an index may locate the parent of a nested list that `only` then
  checks. Any object reached by name, such as a `record`, is judged by its own
  markers when it carries any; one that carries none is not whole when an
  enclosing object, up to the item it sits in, fails the whole-result marks
  above. Producers keep that evidence: a page returns its own starting `offset`
  (a raw `result.page` page in bytes, saying `unit: "bytes"`), a capped list its
  total or `has_more`. `result.page`'s `select` keeps, beside what it names, each
  enclosing object's whole-result marks and coverage booleans, and the named
  list's or field's own paging fields and `<list>_*` markers, never other
  siblings; when the holder has several lists, no count unit and no marker
  belonging to the named list, a larger unassigned total becomes
  `<list>_has_more: true`, and a number selected from an object that is not whole
  comes with `partial: true`, so a projection may weaken the proof and never makes it.
- `cleanup: true` marks a step that puts back what the deed moved; it runs
  after a stop through its own gates, never after the user stops the turn.
- Under `preview`, a step that was only described has no result: its `expect`
  is not judged and a `found` into it cannot be resolved.
- A batch that qualifies for one card checks the grouped changes through action
  argument admission. When the user's own words authorize the batch, the steps
  run in order through ordinary admission. Otherwise the first grouped argument
  refusal ends the batch before any step runs or any card is raised.

Each step's owner reports whether it ran or was previewed; the batch aggregates
those outcomes. A list that fills its requested page counts as complete even when more rows remain. The receipt keeps its continuation and any independent coverage gaps. A read step that returned part of what is there has landed: the batch counts it as completed and its `detail` says how many read a part. When every step's ending is known and one failed or was refused, the batch ends as its worst step did, never as unknown; a step still waiting on an answer leaves the batch unknown.
A preview beside a completed change never relabels the batch
as `preview`. An empty `find` does not stop later changes. Stop before the
first step returns `canceled`; Stop after a step retains `partial` and the
individual receipts.

`then_say` beside `actions` (or beside a single `action`, making it a batch of
one, or beside a `script`) holds the agent's closing words; `with` fills their
slots from results. One judge settles all three (`doorClosing`,
`AppToolExecutor+BatchValues.swift`): the words stand only when everything the
call did is settled and proven by receipts. In a batch, every step ran and landed
fully, each supplied `expect` held, and each step without one supplied a read to a
later step. In a script, the script returned normally and every call it made
landed in its ledger (`ok`, no card, no side effect, nothing stopped, unknown or
owed), and the host's own receipt of each call, as it came back before the ledger
recorded it, is a complete fresh read. A held observation, a partial or open
answer, an unknown effect or a wait leaves the words unproven.
A script's calls carry no `expect`, so a call that changed something, or a script
that made no call, keeps the words from standing. What the script computed or
returned never fills a `then_say` slot or proves anything: beside a script, `with` binds
from those receipts by call number, in the order the script made the calls
(`{found: "2.title"}`, the batch's path syntax over its step results), and with
one call a `{slot}` that `with` leaves out is `1.<slot>`, as a batch of one takes
it; words that need a value the script computed itself do not stand. A read that
lands with more behind it, or that began partway, proves only what is on its
page: a slot may read a field of an item on that page, or of a record reached by
name, but a slot that speaks for the whole result (an `only` as above, or a
number read outside any item from an object whose markers, judged as above, say
there is more or leave it unknown, including any of its lists' own `<list>_*`
markers, such as a count or total) keeps the words from
standing, because the read was one page of more. The supplied
`with` is checked, its shape and each reference's step, before anything runs or
any slot is inferred. Words that come out blank never stand, and a Stop raised
while the words are judged keeps them from standing.
A preview, Stop or hand-back keeps them from standing. So does a deed that only read when `with`
fills no slot from it: words that carry nothing it read are never the answer, and the agent answers from the result. So does any receipt or
script call marked `irreversible: true`, or a readable, untainted message from
the user waiting at settlement, or an arrival the turn has
joined or a person waiting when the turn takes the words. The words can stand
while a peer's message waits. Unfilled `{slot}` words never reach the user. The shipped turn says standing
words and ends with no further model call when the round's only call is the
single action, batch or script that requested or returned them. See the
[turn anatomy](ANATOMY_OF_A_TURN.md#5-the-model-answers-or-requests-a-tool).

A script may end the turn in the words it formed. With no `then_say` beside it,
a script whose returned object carries `say` as text that is not blank offers
those words, trimmed, as the agent's closing words. The script holds the real
results as values and its own code checks them, so the same judge settles its
words by one rule: nothing happened that the script did not account for. They
need no slot, no complete read and no call, and a script that changed something
or only read may say them. They stand when it is not a preview; the script
settled as above (it returned normally and every call it made landed in its
ledger, with nothing stopped, unknown, partial, waiting or owed); no call is
marked `irreversible: true`; no arrival or waiting person keeps them; they are not
blank, no longer than one result page, and carry nothing that reads as a secret;
and no Stop was raised while they were judged. Only the turn's own script is
judged: a script run as a batch step or from another script returns `say` as an
ordinary field. The result carries
`then_say: {stands: true, words}` or `then_say: {stands: false, because}` as for
requested words, and `returned` still carries `say`. Braces in the words are said
as written. `then_say` given beside a script keeps the rules above and wins over
a returned `say`.

A readable, untainted message from the user waiting in this conversation
hands an `actions` batch back before its next step, including a read
(`reason: person_arrival`), with all earlier receipts. With no started
entries it is `skipped`; otherwise it is `partial` unless an earlier receipt
failed. That failure keeps the batch failed, its remedy and failure detail;
failures nested in receipts count too. The hand-back adds the unstarted steps
without erasing that evidence, and earlier effects stay in their receipts.
This arrival is not a failed action or a Stop. Running
calls finish; peers and the agent's own arrivals keep their ordinary boundary
reading. See [turn admission](ANATOMY_OF_A_TURN.md#1-a-surface-admits-the-turn).

Home names belong under `item`; registry action IDs belong under `action`.
A home item can change state or send a message immediately. Read its room
first: home items do not support `preview` or `expected_version`.

`record.read` reads the agent's own committed history through `ExperienceStore`;
[Experience](EXPERIENCE.md#reading-the-agents-own-record) owns its filters,
fields, order, page bounds and absence semantics. A page holds at most 200 rows and stops before 256 KiB,
always keeping one row (a detail too large for one answer comes clipped); its `next` continues by
`before` and `skip` without naming an anonymous row, covering every match once.
An exact `id` adds `history`: each obligation's phases in order with their `at`
and `attempt`, and the outcome's `at`, collected in the read's own checked replay. In a turn an untrusted peer steers, both reads keep to that turn's own conversation: a readable row from another conversation is left out, and an unreadable row, whose conversation cannot be verified, is an anonymous gap without its id or words. Missing storage fails
without initializing it. For repeated work, `record.read` can follow a trace kind in
commit order with `review_for`. [Work reviews](EXPERIENCE.md#work-reviews) defines page coverage,
the explicit acknowledgment on `desk.note` and why reading alone never advances it.

`turn.plan {steps:["Read the brief","Make the change","Check the result"]}`
shows the user a plan for work of several steps they will wait through. Pass
1 to 12 nonblank phrases of at most 80 characters. `steps` alone sets or
replaces the plan and starts step 1. `advance:true` alone marks the doing
step done and starts the next pending step, wrapping to any earlier pending
step if needed. For out-of-order edits, pass `done:[n]`, `start:n`, or
`drop:[n]`, using 1-based step numbers. These edits can share a call if
they name different steps. Starting a pending step returns any other doing
step to pending. Updates require an existing plan. The action refuses a
missing live calling turn, invalid arguments, starting a finished step, or
advancing without a doing step. The reply lists each step and its state.
The plan clears at turn settlement.

`turn.record {turn?}` (a read) reads a turn's record as the app keeps it,
never as anyone says it went (`TurnRecord`, folded by `TurnFaceProjection`
from each turn face it posts): `turn`, `conversation`, `state` (running or
ended), `phase`, `started_at`, `ended_at`, `elapsed` seconds, `answering`
(the model call answering now), `doing`, `plan` (`turn.plan`'s steps, each
`{id, n, text, state, said, started_at, elapsed?}` with state pending, running,
done or dropped; a step still running when the turn ends reads unconfirmed),
`steps` (the steps taken, one per call the agent made: a call run inside another
(an `app` call's action, a batch's or script's steps, a pane's first reads) folds
into the call that ran it, which carries the worst outcome of what it ran (a
pane opened whose first read was refused reads refused, and says so) and is
named by the `step` the agent gave it, else, when it is a batch, by the steps
that ran, as the batch's `ran` lists them (each step's resolved action, page,
item or find), or, when it is a script, by the actions it called without their
arguments; a pane's later reads run as the app's own
and are no step of any turn; gathered by their stable ids across the whole turn,
the newest 50 with `earlier_steps` counting at least the rest the app saw
(the turn's presentation holds 12 finished steps, so steps that came and went
between two of its updates are not counted) and `n` counting from there, each carrying its stable `id` (the same step keeps it as the list moves, so a row drawn from it can name it in its `tell`; a plan step's is its position), each with the state its receipt gave: running, done, failed, dropped or
unconfirmed (an unknown outcome is unconfirmed), its words as the turn line
says them, its start and its elapsed seconds: so far while it runs, start to
the moment the record first saw it finished once it has), `moved_at` (when the
record last moved) and `read_at`. Its start and end come from the turn's
lifecycle. `turn` defaults to the calling turn; a background turn is read by
its id. The app keeps the record each conversation shows and the newest 32;
another refuses `no_turn_record`, as does another conversation's in a turn an
untrusted peer steers. The receipt the conversation saves of this read leaves
out the declared plan, in a batch's or script's answer too. When a record's steps, phase, doing, answering, clock or
end move it says `turn.step` once on the live faces' bus, and `turn.plan` when
its plan moves (no payload); a turn settles its record when its terminal trace
is persisted, its lifecycle ends or leaves, or its conversation goes.

`turn.assembly {text, surface?, without?}` lets the resident agent read what
would reach it for an opening in the current conversation. It is the agent's
own action wherever the agent itself is working; in a conversation with another
agent or a turn someone else steers it answers `resident_turn_required` and
reads nothing, and a helper or bot has no such action. The surface
defaults to `chat`. It uses normal context preparation and returns character
counts for the persona and its rendered sections, the pins, recall text,
current facts, packet text, and the turn program's history size. Recall and
packet text each stop at 12,000 characters and carry their own truncation flag.
Pass up to 64 exact whole lines or paragraphs in `without`. Each is removed
from this call's assembled persona in order and reported by zero-based index
with `found` and `removed`. The read needs no card and the opening earns no
delivery credit. The calling turn keeps the read in its ordinary records.

`chat.working_memory {text:"…"}` holds one private choice or unspoken plan in
the serving conversation. The agent reads it in its live context each turn while it is held; the action's
receipt contains no choice text. The session is transport-bound, never selected
by an argument. Nonempty private text must be a single app action; saved script
source refuses it. [Turn anatomy](ANATOMY_OF_A_TURN.md#3-nativeagent-prepares-the-working-set-in-parallel)
owns delivery and privacy.

`claude.worklog` reads the writer's real `~/.claude/state/claude-worklog.jsonl`
tail. A shortened summary ends at a word boundary and carries `cut:true` and
a `read_with` locator. Pass `time` alone, exactly as listed, to read the
complete entry across the file. A missing or ambiguous timestamp is unavailable.
Missing, unreadable or malformed source
returns unavailable with its cause and repair path, never a claim that Claude
has done no work.

`app {page:"chat"}` reads the selected conversation once for its message count,
tool folds and saved cards. The count and folds include the same live rows as the
display. This text read leaves each window’s loaded range alone. Attachment previews
belong to visual readers. A failed transcript read makes the page incomplete.

`app {page:"chat", item:<conversation id>}` reads saved chat and bridge sessions
and contact conversation ids through their existing owners; it does not select
the user's conversation. The [conversation contract](session-conversations.md)
owns resolution, bounded history and reply eligibility. A failed or incomplete
read part makes the page `partial` while retaining that part's cause; a readable
page shell never labels a failed conversation read `ok`.

`chat.search` returns an array in `hits` on every page, including empty pages.
With a time bound (`after`, `before` or `since`) across conversations, no query and
no message filter (`role`, `author`, `speaker`, `relay` or `attribution`),
`mode:"day_digest"` groups matches into one hit per conversation. Otherwise each hit is a
message with its exact-message locator. This includes reading one conversation
(`session_id` or `scope`), with or without a time bound, or
using `role` or `author` with `sort`. `hit_count` counts matching messages before
grouping. `returned_count` counts rows on this page. Follow `next_call` to continue.

To find who said something, use `speaker` with `owner`, `peer:<id>`, `myself`,
`helper:<id>` or `unknown`. Only the speaker recorded on that message can match.
A trusted contact quoting the user remains the speaker of the report.
`speaker:"owner"` finds the user’s own words. `speaker:"unknown"` finds a
recorded unknown speaker. Use `attribution:"missing"` without `speaker` or
`relay` to find messages with no attribution.

`relay` matches every supplied field exactly. Give one or more of `surface`,
`via`, `contactID` and `conversationID`, with or without `speaker`. For example,
`relay:{contactID:"abc"}` also finds messages that contact delivered with an
unknown speaker. With no query, `speaker`, `relay` or `attribution` returns
messages newest first unless you ask for `sort:"oldest"`.

When a message has recorded `attribution`, its `chat.search` hit shows the same
evidence as `chat.message`. A read that withholds the words withholds attribution.
`speaker` identifies who wrote the words, `relay` records how they arrived and
`evidence` says how the speaker was identified. A known relay can carry an
unknown speaker. When a contact name resolves, `speaker.peer.name` accompanies
`speaker.peer.id` and `relay.contactName` accompanies `relay.contactID`, each
from its own ID. Existing author, authorship and origin fields keep their
meanings. A message without attribution gains no field. The agent can read
the same evidence on the [heard experience](EXPERIENCE.md#who-spoke).

Assistant rows from Chat items, `chat.message` and `chat.search` can include
`based_on`, the turn's outcomes from its retained dispatch receipts
(`ConversationReader.basedOn`). The [conversation contract](session-conversations.md#recent-reads-and-reply-routes)
describes what missing evidence means.

`context.expand` opens an exact `history:<id>` across saved conversations,
including agent conversations, without pinning it to the serving conversation;
an accompanying `agent` cannot narrow an exact id, and collisions and
unresolved names still refuse. It also dereferences `memory:`, `result:` and
`kg:` handles through `memory.recall`, `result.page` and `graph.search`
(`ContextExpandRoute.swift`). Each delegated prefix re-enters
its named action's exact dispatch admission gate on the dispatch surface and
holds exactly the rights that action has when called directly: `result.page`
keeps its own rule on the paging read (an untrusted-steered turn reads only
results its conversation, or its sessionless turn, produced), and mismatched
paging arguments refuse.
Context atom pointers remain limited to the serving turn's offered generation,
and `# Deeper context` association pointers carry their verified graph bridge
scent after full-label redaction and untrusted-data attribution when an unmasked
bridge entity links the seed to the associated memory.
An unreadable transcript remains a named coverage gap, never proof of absence.

For actions, `preview:true` reports proposed effects without performing them.
Native preflight decodes the arguments the way the run will (every check the action makes on its arguments refuses a preview too), then checks policy and selected targets. An authored preview passes
the ability's own admission. An `ability.save` preview runs the save's own parse
and refuses with the parser's message and line. Registered reads run live when their arguments are
read-only and serving them preserves read positions, learning and follow-ups.
Other steps stay previewed. Resume preview only inspects
stopped work. See the [read decisions](skill_manifest_spec.md#preview-read-decisions).
Before a Trust refusal or approval, argument-only preflight validates the declared
schema and returns without executing an authored part or reading its live targets.
An unresolved action refuses without opening a corrected read.
`expected_version` can guard against a page changing after it was read.
Trust's cloud voice, screen capture and image generation settings require a
readable features policy; an unavailable policy cannot acknowledge a no-op.

A call is read into its canonical `{action, args}` once, where it is admitted
(`ToolNameAliases.doorCall`), so gates, receipts and advice see the same call.
A call that has `args` keeps each other key where it was sent, to be refused
rather than merged. With an action the action is what runs: an `item` left
beside it is refused (`beside_action`), never opened in its place.
Argument names bind against the action's declared contract through one shared
binder (`AppActions.boundArguments` in `AppActions+Discovery.swift`), never a
per-action parsing path: an unknown name binds only to one declared meaning or
one missing argument of its type, an irreversible action takes only a declared
meaning, and two targets, a collision or an unresolved name leave the call
unchanged for admission to refuse. The receipt says what was understood;
normal validation, Trust and effect gates still judge the bound call.
Authored calls use the same binding at inspection and execution.
An action receipt presents the underlying tool's `$.field` as `args.field`,
using the public argument name and keeping nested fields and list indices.
The same spelling appears in its remedy and list of argument errors.
A `why` in args is the agent's own reason: when an action neither declares it nor
names it as an alias, the shared binder drops it before anything else, so it never
fills a missing argument or travels on, and the call is not refused for it.
A `session_id` in args that is a unique prefix (8 or more characters) of one
conversation's id, archived conversations included, names that conversation.
The Chat page reads a conversation by its id, archived and agent conversations
included, or by a title exactly one active conversation has; an item naming none
is refused with the `chat.search` read and the `page.show` that would show it.
Argument evidence uses that same binder before redaction: transcript, trace,
approval and receipt projections see canonical names with secret values removed.
An unreadable binding contract withholds the arguments and reports its cause.
Approval replay keeps secret characters only in memory under those same bound names.

Resolved-action receipts, refusals included, carry one compact `argument_form`
line rendered from the exact admitted `args_schema`, never a handwritten
signature. When showing a successful script to the model, a successful executed
or held call can share the previous such call’s byte-identical form for that action
within the same ledger. The app omits only that repeated field. Failed calls,
other execution states, action results, continuation arguments and saved receipts
retain their details. There is no per-turn copy of the catalog. Suggested actions
list read-only ones first and each names its `effects`, so taking the first
suggestion never posts, sends or changes anything by accident. An unknown
action id is read as intent words and ranked by the same checked semantic
index and ranking owner as `find`; a shared catalog/index or
query-embedding failure reports its cause and repair rather than word-only advice.

The door's own judgment of the agent's call is a refusal; an owner's evidence is a
failure. When the door finds the agent's call wrong (route, arguments, version,
ambiguity, a name not found) and nothing changed, it answers with
`ChatToolOutcome.refusedBeforeRunning`, which owns the refusal shape and keeps
its `remedy` and `try_instead`. An owner's repair remedy,
and any result after partial work or settlement, keeps the failure shape and its
effect evidence, so owed repairs still file.

An [ability repair](EXPERIENCE.md#repair-is-owed) on **OWED** needs evidence that the
failed operation succeeded. A different branch, changed input or missing operation record
leaves the repair open for judgment. Read the comparison on Home and reconcile earlier effects.
Never repeat an effect for proof. To release the repair deliberately, use `repair.let_go`
with its id and a reason.

When a result leaving the door already determines the next call and that call
is a read, the agent's body makes it. At the shared top-level slot return, an owned
`remedy.next_call` of `{tool:"app", input:{…}}` follows only when
the door classifies the whole call read-only (`AppToolExecutor.doorReadOnly`); a thrown
classification follows nothing. A `script` step's and an `actions` step's own
app call follow the same way where that step returns; other parts, other nested
calls, previews and paging (`has_more`) are excluded. An action route correction
uses the door's active catalog. With an alternate data root it offers `try_instead`
for an explicit call. A name reserved by the process default catalog but absent
from the active catalog returns `action_route` with no suggested call.
Each followed call re-enters the nested
door's full gates, Trust and taint on the same turn and is recorded as a call
by the agent's body. Following ends when no further read is named or its serialized input
has already been called in this chain, without a chain counter or clock. An identical app read
already made in this turn is not made or copied again: the turn's existing dispatch
records supply a `repeat`/`repeat_note` pointer to its earlier result.
A refused, `effects:"none"` answer to a call that was itself a read, or an
`action_route` refusal whose corrected call is a read, becomes the read's
result, its notes naming the agent's call and the call it ran as. Otherwise
every original field and its error verdict stays intact, with the read beside
it (`TurnEngine+DeterminedReads.swift`). Writes, user decisions and
terminal results stay as returned. A Stop that cancels the followed read leaves
the step its own original result, at the top level and in a script or batch
step alike, and a batch stops there. The model sees only results that leave a choice.

Inbox cards read through `app {page:"inbox", item:"<card id>"}` with their details
and answers. Today and Inbox share one resolver, so every spelling of a card's
id reaches the same Inbox card, and the approval page names resolve to Inbox
(`AppDoorNames.swift`). Today and Desk open that Inbox item directly; a Desk item of
its own keeps its own read.

`trace.recent` rejects blank selectors. An event row lists its available payload
keys. Requested fields appear in `payload` when present. The selection for one
row uses the full 8 KiB field budget. If it fits only on a fresh page, that row
starts the next page. `payload_truncated` marks fields that exceed the per-row
budget or a withheld nested trace result. A single summary too large to page
reports an error without advancing the cursor.
The calls view takes the same conversation filters as receipts, requires one action and returns kept arguments in `calls`.
For dispatch events across actions, omit the view and select `kind:"tool.dispatch"`.
Receipt pages show one line per dispatch, with their coverage
explicit (`ToolDispatcher+ContextTrace.swift`); they never show a dispatch's
`called`, which only the calls view gives back ([scripts](#scripts)). Absence from an incomplete
page proves nothing. Receipt matches count before pagination. An offset beyond
the last match returns an empty page and preserves the match count. A read
that its restrictions empty names, in `emptied_by`, how many rows in its window
each restriction alone shut out. The completed turns are selected once for
the permitted scope. Restrictions applied by storage (since, before, session,
receipt_id, kind when pushed into the read, and exact `turn_id`) report
`matches_without_it:null`.
For a named action or receipts with an explicit `since` and no kind, exact
turn, receipt ID or completed-turn filter, the source window holds only
`tool.dispatch` rows. The scanned count, missing rows and filter diagnostics
describe that window. Names and aliases still match within those rows.
When bounded, the read applies the session, turn and inclusive `before` cutoff
before selecting the newest rows. A continuation keeps its time boundary
and the actual conversation when Trust narrowed the original read. A turn
restricted to its own conversation gets a refusal if it lacks a conversation
or requests another one. An empty result requires a completed read of the
permitted window.

Within one script, the next page of a dated action lookup can reuse up to 256
matching dispatches from one complete selection. Each page checks access again
and binds the action, conversation, data root and both time boundaries.
Detail rows are appended with increasing sequence numbers and can expire.
A new row within the window advances its highest sequence, even when dated
earlier. Removal alone lowers the count. The reader checks both in one database
read before reuse and keeps the original scan count. Receipt views, selections
with message witnesses and incomplete reads always use the current records.
Page limits, field selection and read references are applied afresh.
An event recorded later with an earlier time can still change that window.
An exact turn miss leaves the candidate lists empty. An exact receipt uses
the closing dispatch index. When `completed_turns` also applies, a separate
read selects terminal events in the same scope through the same cutoff.
Either read can establish incomplete coverage. A later write with an earlier
timestamp can appear between those reads. For an exact receipt or
turn showing message facts, the reader can look up later observations of
those message IDs within the same scope and time boundary. It reports
incomplete coverage when that additional window reaches its limit.
A returned receipt carrying `message_facts` gains
`later_facts` from the later receipts in the same scanned window that carry its
id: for each fact, the latest observed state when it differs from the send's,
with its evidence id, `at` and the witnessing `receipt_id`, never the answer's
words and never in place of the send-time facts ([agent communication](agent-communication.md)).
Event reads with default or conversation scope use a
nonblank `session_id` or the verified calling conversation. A call missing both must
select a conversation or explicitly request `scope:all`.

Cross-field refusals keep their owner's proposed call. Stale versions keep
their reread remedy. A malformed batch refusal carries a `try_instead` that
keeps the supplied values; each proposed entry still passes its own admission
and gates. A missing file path's failure names its nearest existing ancestor
and a `files.list` of it (`VerifiedPath.swift`), never an invented path. Other
failed reads report that the read changed nothing; a change's recovery asks to
check what took effect before repeating it.

An action's argument declaration exposes the shape its handler enforces,
declared once at its domain declaration; an open record declares its purpose.
Structured arguments use the owning validator's schema; cross-field timing and
accounting relationships remain checked by their owners. Discovery, binding,
credential redaction and the launch hand use the public action's projection.

The engine holds the native action owners. Each native descriptor supplies its
parameter schema and handler; dispatch carries the held turn and invocation to
that handler. The desktop courier takes its schemas from the same
descriptors. The model-facing `app` schema draws the launch forms from `ToolSignature.call`.

Ability saves take `params` and `reach`; retired `input_schema` and
`permissions` arguments refuse.
`params` accepts description strings, `{type,description?}` declarations or an
object schema; `Parts+Parameters.swift` owns the reading of a description
string's type word and optional marker. Description text does
not supply a runtime default. An object schema's `required` still governs its
properties; a required property with an optional declaration is refused.
Parameter schemas retain constraints such as `items` and `enum` through saving
and run admission; the shared JSON Schema validator checks them. Saving stores
canonical params and the derived input schema; runs use that stored schema.
Omitted params inherit, and null or an empty map clears them. Values that truly
accept any JSON say why.

Desk writes serialize under the store's lock. Conversations, turns, native operations and
ability inputs acquire no holds. Only a stopped part-run with a retained
checkpoint reserves open Desk items, those its journaled edit receipts name
by stable handle. Reservations last until the run is resumed or released; no
clock expires them. A refusal on a reserved item names its holder and offers
that run's resume. `DeskHolds.swift` and `PartRunStore.swift` own the hold
editor, resume claims and abandoned checkpoints. A live claim owns its bytes
through settlement. Reservation bookkeeping failures retain the produced result and owe Desk repair.

The `native-morning-brief` part returns a proposed card; no brief clock publishes it.
Ability JavaScript exceptions carry the ability, version, engine-reported line,
source expression and cause, with a read/repair call. A missing engine line stays explicitly unavailable.
A TypeError or JSON parse error carries, in `holding`, what the failing line
read and its shape: the invocation's input when the engine says the failing
expression reads `input`, otherwise the result of the last value-bearing call as
the ledger settled it, replayed calls included. A shape holds types, counts and
lengths, names only identifier-shaped keys (at most 24) and counts the rest,
never content, within a byte cap; it does not assign fault. Its guidance is
added after the run's recovery instruction, which stays first
(`OwnedProgramRunner+Journal.swift`, `CallLedger.swift`).

Mac integration pages expose their `trust.mac_integration_<id>` setting
through the shared settings projection, alongside the integration's actions.
This is the same setting shown on `mac_integration`, with the same authority
and write checks.

In a search such as `find my Codex sessions`, a standalone leading `find`
introduces the search. It does not count as a word match or return the search
action itself. Asking for `find` alone still shows its contract.
In deliberate searches the full phrase still drives meaning, names and exact IDs.
Word matching uses memory's English plural handling and skips its common
function words. This keeps phrases like “on my” from favoring a longer label.
Action discovery gives exact action IDs first priority, then actions for a
named contact or helper in order of semantic similarity. A contact name or
taken conversation label points to the general contact actions and the session
actions its contact advertises. A shared name gathers the supported actions of
each matching contact. Only names attached to the Claude Code route also
identify the Claude worklog. This identifies candidates, never the recipient
or permission to send. The roster and its host recipes come from one checked read.

Naming just a page or Mac integration brings all its actions forward. With more
words, only its actions matching those words in the ID or label get that priority.
Semantic matches come before lexical-only matches. Warning text counts toward
lexical matches. Each action appears once, and `-<action id>` excludes one.
Discovery shares ordinary memory's relative standout threshold
(`ContextSelectionConfiguration.memoryStandoutDeviations`). The default `0.05`
relevance floor applies to memory selection when fewer than three relevance
scores are available. Pages rank by meaning with the discovery index and
threshold. Active authored abilities and current on senses
share this ranking and appear in
`actions`, not separate lists. `AppActions+Ranking.swift` owns the order, and
`AppToolExecutor+DoorReading.swift` the rows a find returns: an exact-id find
carries the action's `args_schema`, example and `result_schema`. An action that
declares examples (`examples:` on its `AppAction`, calls it accepts) shows its
first as `example` and, when it declares several forms, every one in `examples`.
A refused call's proposed form starts from the one sharing the most supplied
arguments. The best match and any action ID the words name also carry the
schema and example. Other rows give the line and `result_schema`. An action with
a `brief` uses that short discovery line. For example, `pane.show` names what it
shows and points to the full contract and `guide:pane.show` for composition details.
An action the agent has called before carries `gave_back`, the shapes its results had (keys
and type names, never values). Known service blockers are saved setup
verdicts, not network-health checks, and do not change execution admission.

Every action line the door prints (a `find` row, a page's `actions` item, a
`guide:` read, the reads that come to mind for an ask, the hand's most used
actions and a refusal that quotes the line) ends with what the action answers,
as `→ items[{is_directory, name, size_bytes}], has_more`: field names only,
one level down for a list of rows (a declared object shows its declared
fields; one only seen shows `{…}`), the declared answer key first
(alternatives joined by ` / `), then fields holding objects or lists, then the
rest, about 160 characters with `…` for what is left out
(`ActionAnswers.swift`). What the action declares comes first (its answer keys
and its result schema's own fields); the names of the successful answers it
gave at the door fill in what the declaration leaves out, top level or inside
a script, single valued, never a preview, a batch receipt or one of the
agent's own abilities. They are kept per action in `chat/answers.json`: names
only, identifier shaped, none that reads as a secret, added to and never
narrowed by a shorter answer, written when they grow, read once and held and
checked by the same rule when read. A new agent starts with the declared names
and learns the rest by living.

Discovery requires the checked semantic index and embedder; their failures return
the source cause and repair, with no word-only search. Lookup, page actions,
policy projection and ranking use one checked inventory. `find` uses the same
checked ability catalog read for active action status and disabled matches. An
unembeddable page or action, or a selected action's parameter-schema failure, is
reported alongside the usable matches; a gap is never evidence of absence. That
action's admission still refuses, without manufacturing arguments from display
text. Shared inventory or semantic-index failures still fail the search.

Before answering about its own pages, parts or permissions, the agent reads
home or uses `find`. Page and action descriptions use the words people ask
with. Texts are in Messages (`messages.recent`), visible calendars in
`calendar.calendars`, and standing helpers on Helpers (`bot.list`). Read Trust
for what the agent can do on this Mac and what still needs the user.
Read home first for the iPhone's last-reported senses and their ages.
Page item descriptions live in `AppDoorNames.swift`.

A saved helper keeps what it learns. A helper at work (its standing session, or a line
of the agent's commissioned `as` it) keeps a note with `bot.learn {text}`; only the agent writes a note to a helper or clears its
notebook, with `bot.update {id, fields:{notebook}}` (an empty string clears; a helper
at work is pointed to `bot.learn`). Writable runs see the enforced 600-character limit. Steered runs see read-only guidance. The notebook
is whole dated notes on the helper's saved definition, the newest kept within 4,000
rendered characters, the oldest whole notes dropping. Every note records the run and
conversation that wrote it; a `bot.learn` note is refused, saying why, when the helper was
deleted or its assignment (brief or personality) rewritten since that turn began; runs
under the same assignment all keep theirs. It rides in the helper's
system instructions every time it works (`BotChatContract.instructions`, "What you
have learned doing this work:"), and only `bot.list` with `details` shows it, never
to a turn carrying untrusted steering. Both writes refuse a turn carrying another
agent's steering, or the wrong writer, at preflight, before any card.

Fields whose `args_schema` declares `format: "date"` or `format: "date-time"`
accept period words (`today`, `this week` and so on) in the Mac's time zone;
Calendar and Reminders date ranges use the same words
(`NativeTimestampFormat.swift`, `LocalPIMConnectorActions+Calendar.swift`).
For `mac.activity`, the requested `timezone` governs calendar words in `range`,
`from`, and `to` and defaults to the Mac's time zone. The named ranges
`this week` and `this_week` both begin at the calendar week boundary.
`last_7_days` and `past_week` cover the previous seven days.
An action argument reaches its action as written; each action reads an instant
with its explicit offset. The model reads whole UTC
timestamps on the Mac's current clock, with the local offset and any fractional
seconds. Dates inside longer strings, such as cursors or filenames, keep their
spelling. [Intentions](INTENTIONS.md) owns how `schedule.list` reports watches.

`graph.search` counts and entries reflect the calling surface's memory disclosure.
Graph search checks disclosure in the same database snapshot as the rows it reads.
A filter-only scan that reaches its coverage bound before filling the requested
result limit reports `partial`.

The always-on description ends with the agent's launch hand. **Their hand is what
they have done. An action their own mind completed is in their hand from the next
turn on, a native action and an ability they wrote alike. A turn's hand never
changes while the turn runs.** (User's word, 11-13.)

The agent's hand is the verbs a hand is born knowing (`AppActions.bornKnowing`) and
everything the agent's record still holds of what the agent's own mind has done,
native and authored together, each once, as its `id(args)` form from the
current admitted schema, the form every receipt's `argument_form` carries.
Successful direct calls by the model count. An ability the agent calls directly inside a top-level
`app` script or `actions` batch counts once when both calls close successfully.
Both receipts must carry the model, belong to the same turn and link the
child's parent ID to that exact wrapper. Calls the ability makes underneath
earn no place of their own. Previews, automatic calls and incomplete outcomes
earn none. This keeps out a runner's ability, a part's wake or carried habit,
the user's tap and a page's own reads. A live face reads under the app's
read-only authority only while its page is on screen.
`TurnTracePersistLane.Deed` recognizes the wrapper and its immediate children
for both the hand and [carried habits](HABITS.md#learning-a-handling).
The hand keeps only the action ID. The record's detail horizon is the window.
The two dozen hand actions the agent has used most, counted once at launch over
the same record's successful calls with calls inside scripts included, end with
what they answer, as their action lines do; the hand is drawn once, so these
stay fixed for the life of the process.
A verb the agent stops using fades the next time the hand is drawn.

The door reads the record for past deeds through `TurnTracePersistLane.doneVerbs`.
A failed read is reported and the next request tries again. A successful read completes
the in-memory set. A committed direct call updates it immediately. When either
side of a possible pair closes, the next read checks that turn's committed
receipts by the same rule as a fresh drawing. A turn's catalog is
collected once (`modelSchemas`, which the dispatcher serves) and that turn's
rounds keep it. **Once the door has drawn forms, its tool schema is frozen for
the process. Abilities added, changed, removed or disabled after launch are
listed in the volatile catalog appendix until relaunch. What they can call is
unchanged.** (User's word, 2026-11-22.) Later done verbs also ride the appendix.
A relaunch that keeps the drawing, below, keeps those changes in the appendix
until the hand is drawn again.

The hand outlives the process, so a relaunch leaves the contract a warm prompt
cache was written over as it was. `chat/hand.json` (owner-only, written
atomically) keeps the drawing's data root and life, the verbs it was drawn
from, the digest of the drawn `app` schema, each ability's content digest and
the authored actions as they stood at the drawing, and a use stamp:
`ModelRoundKernel.streamRound` marks use before streaming every round carrying
`app` of resident, helper, ephemeral and part-thought turns and standing helpers,
written at most once a minute and advanced only once written; the mark alone does
not prove the provider received the request, and a manifest, capabilities or
phone read never marks it. A launch keeps that drawing when its saved use stamp
is no more than 3,660 seconds old (the hour of the longest provider cache
lifetime plus the stamp's minute), belongs to this data root and life, and its verbs drawn from this build's declarations and
the current inventory give the same digest. The dispatcher then confirms it at
its first collection for a model through `ToolDispatcher.offers`, the
availability it applies to every catalog: a kept form it would not offer that
turn draws the hand afresh, and so does a part thought that collects before
any confirmation. Abilities added or changed since the drawing, and authored
actions since removed, ride the appendix as they would have without the
relaunch. Otherwise the hand is drawn afresh from what the record holds, which
costs nothing: the cache is cold, or a build, an ability or a lever changed the
contract anyway. A drawing made with a hand gap is not kept.

A completed native Anthropic round without native calls reads calls written as
markup outside quoted examples with the text-marker reader. Both wires accept
the offered `app` with its usual object or a registered action ID with its
argument object. A written call that gives one parameter more than once is
refused and runs nothing. A malformed call, including a broken opening after prose,
gets one format correction in resident and helper turns. A violation in the
round right after a correction ends the turn with a provider failure. Bare call-attribute lines and dangling
call openings are stripped from reply prose.

Both native-tool and text-marker requests carry current forms and the IDs of
removed or disabled abilities seen in the checked catalog. If the launch
inventory cannot be read, the next collection attempts the first drawing again.
A newborn agent's hand is
what it was born knowing; an unreadable record, an unread inventory or an
unrendered verb is traced as `app.hand` and never fails a turn. Checked schemas
and examples still arrive through discovery. Each turn's context also carries
the read actions, pages and write call forms the ask touches. They use the same
index as `find` with stricter evidence for an automatic suggestion. A page's
`+N more` in this list counts only omitted matches
([ANATOMY_OF_A_TURN §3](ANATOMY_OF_A_TURN.md#3-nativeagent-prepares-the-working-set-in-parallel)).
The personal ability list uses that same ranking plus explicit names. It keeps
relevant last-run problems. An empty list stays out of the turn, while the
preview still counts abilities that run on their own. A form already in the working set appears
again only when its row has last-run problem evidence. The volatile catalog
appendix still carries the current forms and IDs described above.
The turn's contact glance keeps each name and its Trust and Table grants.
Full rows cover the sender, contacts named in the message, displayed waking
or due Desk work, or selected resident-work evidence in the context packet.
Contacts with delivery limits or current health problems also get full rows.
The Agents page offers `app {action:"agent.contacts", args:{details:true}}`
to read the roster with details in one action. See [Agent conversations](agent-communication.md#agent-facing-actions).
For [local Codex sessions](agent-communication.md#codex-sessions), use
`codex.sessions` and `codex.read` to identify a chat. `agent.job` starts a
new Codex chat or takes one turn in `codex_thread`. The separate
`codex.queue` and `codex.stop` actions address the chat's own client.
An optional `pickup_by` on the queue asks for a single notice if the
exact submission is still waiting at the requested time.
For [local Claude Code sessions](agent-communication.md#claude-code-sessions),
`claude.sessions` lists live and saved sessions, `claude.read` reads saved
conversation text, and `claude.send` reaches a loaded session through its
own inbox. A [live send](agent-communication.md#live-session-jobs) commissions
a job before dispatch. An observed request for a decision reaches the
commissioning conversation through that job. Its ending returns once with
the permitted question, evidence and exact read. An unwatchable or
unconfirmed send reports the uncertainty through that same return.
After relaunch the job checks the original turn and resumes observation
if needed, without sending again. If the watch can no longer establish
the outcome, the return says sight was lost. Verified delivery remains
separate from the watch outcome. Read the receipt's `job` with `agent.read`.
A Claude job with a saved relay result includes its initial `relay_delivery`.
An unbound job read or cancellation without a peer scope returns
`conversation_required`. [Job scope](agent-communication.md#jobs) also
governs waits for the agent's own lines.
`agent.cancel {job}` stops a live observation or releases
an unjudged ending. [Judgment](agent-communication.md#ongoing-work) also
travels with the next act on the commission.
Use `codex.stop` to withdraw queued input or interrupt a running Codex turn.
The receipt's `read_with` reads the remote session.

Settings propagate unavailable model/account catalogs, Trust/Slack policy, helper
definitions, shelf and trigger reads. Thinking levels come only from the selected
model's descriptor; a declared empty list offers no levels, while missing
capability evidence is unavailable. An OpenRouter model with no effort selector
can run with its provider's default, omitting that optional request control.
An absent view preference uses Simple, without reading saved chats. UI and action
reads share the checked preference resolver; an existing invalid value stays
unavailable until the user explicitly chooses a supported view.

The phone's settings snapshot isolates each row's value/choice read failure:
that row has no `value`, carries `unavailableReason`, and is read-only; the
phone shows its cause while healthy rows still publish. A failed required
settings-catalog read or cancelled snapshot still fails the whole read.
Setting writes retain their throwing write/readback boundary.

An action that returned keeps its effect receipt when its page-version readback
fails: `readback_failure` names the cause and `readback_note` asks for a page read,
never another write. Page versions hash only successfully serialized bytes.
Chrome field batches require a checked fresh same-tab page between fields and
before submission; a read failure stops later effects while retaining completed
field receipts. Navigation-observer failure leaves the completed act intact and
reports why no fresh page is attached. Sense-watch selection failures report a
capture error rather than presenting the watch as switched off.

`chat.post` reads the current conversation and optional Telegram route before
posting; `session_id` names another open conversation with the user instead,
such as one the agent just opened. Preview and execution both check that a named
session still exists, is open and belongs to a conversation with the user.
A successful named preview returns `checked_session_id`. Preview leaves the
default destination unresolved and sends nothing.
Route reads are bounded recent reads, independent of total transcript size;
the [conversation contract](session-conversations.md) owns their bounds and
field-level evidence gaps. A route-read failure stops the post instead of
substituting another destination. A Telegram route outside the recent tail is
unknown, not proof that the door is absent; without a proven Telegram route,
the post retains the checked conversation's attention policy.
`chat.post` has no hourly quota: a correction or amendment can reach the user
immediately through the same action, without a guessed correction classifier or
a new argument. The speech owner deduplicates identical content within the
same turn and conversation and reconciles uncertain appends at their recorded destination.
Changed content in that turn has a different content key. Trust, exact-call
approval, route checks and the user's notification policy still apply.

`chat.post` carries one picture with its words when given `image` (an image ID from this turn) or
`path`, admitted exactly as `reply.attach` admits it; a refused picture posts nothing and the
receipt's `carried` names what went. `chat.post` returns the committed session and run, including for a verified
duplicate. Its `message_facts.accepted` records transcript commitment. The
exact run's `knock_id` and destination outcomes describe the notification
attempt. A knock leaves reach and read of the chat message unknown.

`chat.reply` returns the exact `delivery_id` and a `chat.message` locator
for the saved transcript row. Its `message_facts` records transcript
commitment and any independently evidenced reach. Local refresh and CloudKit
acceptance leave recipient reach unknown. A recipient-side receipt can
establish reach. Human read remains unknown without a read receipt or
correlated answer.

Senses serve `mac.look`, `mac.read`, `files.read`, `web.read` and browser pages through the same door: named things, addresses, verbs and `via sense …` provenance.
An authored part's file mutations compare protected app stores, persona and
their containing folders without letter case, including destinations not yet present.
[Senses](SENSES.md) owns raw/wrong reads, authoring, repair, corner discovery and turn-gated verbs.
The `mac.look` and `mac.act` action descriptions (`MacActions+Perception.swift`,
`MacActions+Act.swift`) own the verbs, forms and options; the laws:
An empty named-app look is a successful observation; it launches nothing and
creates no window. Acts keep their preconditions, except that an act naming an
app that is not open opens that app behind, through `mac.go`'s application opening
(`MacFourVerbs.openApplication`), and acts only once it has landed verified on the
app's process, by its bundle id, raising it as for a running app; the reply says
"Opened <app> first" only when the opening launched it, and an opening that fails or
does not land verified is the act's reply with nothing sent to the app. A resumed
stopped batch does not reopen its app (`MacFourVerbs+Foreground.swift`,
`MacFourVerbs+Navigation.swift`).
A look finds an app by a partial name too; an act takes a running app's exact
name, bundle id or bundle path, or an installed app's name (`MacAppActGate.swift`). A successful look, menu read or
windowless look names the app it read and the identity an act takes: its bundle
id when that alone picks out the read process under the act's rule, otherwise
that no name picks it out (`MacAppActGate.actingLine`).
A look and an act take `window`, one of the app's windows by its title (a panel
such as Fonts), and read or act there instead of its focused window; a missing
title is answered with the titles on screen. A look's first lines name the app's
other titled windows ("Also open: …") and which of the app's windows the agent's own
acts opened ("Windows you opened in this app: …"), held by window number for the
app's life through tab merges and title changes. A window is the agent's only when it
appears, during an act by name or by handle or a `mac.go`, in a process the act's input was
delivered to: a key down, a press or a release (a pointer move or drag does not
count), a completed accessibility action or window raise, or the app the act
launched or brought forward; a window of any other process never is. An app
launched during an act may restore old windows, so the windows it shows are named
as of unknown origin ("Not known whether you opened: …"), never as the agent's,
except the one new window of a `mac.go` whose requested document arrived, which is the agent's;
the look names only what was settled and never says which windows the agent did
not open. An act that closes a shown window, titled or not, of a process it acted
in says whose it was: the agent's ("Closed: "Report" (you opened it)"), or not known,
since what the agent opened before the app started is not held; a window inventory that could not be read
whole, or an acted process whose window list could not be read, changes nothing
(`MacOwnWindows.swift`). An act in a named window is by name, or at
a point of that window's picture: a point lands where the picture shows it, so a
point on a floating panel over the document goes to the panel, while a key or
another hand gesture by name lands on the window in front and is refused, and a
batch of steps takes no window (`MacControl+SemanticLook.swift`,
`MacFourVerbs+SemanticAct.swift`).
`mac.go` on an installed `.app` path opens it through the same application
resolver as a name. An app landing is read from the process the open returned,
bound before reading, so another process's window is never the landing; a path
landing also needs that process to own the window read and still run that
bundle. `verified` and `verification` say whether it landed; activation is
reported apart as `activation_verified` (`MacFourVerbs+Navigation.swift`,
`MacControl+SemanticLook.swift`, `MacApplications.swift`). A file or web address
lands only when it arrives as the receiving app's document, read from the process
the open returned, whose window alone the reply shows: a file when that app's focused
or main window's AXDocument is the same file, a web address when the connected
browser's active tab, read since the request, or else the window's AXDocument or
AXURL equals it after scheme and host case and a trailing literal slash of the encoded
path. A redirect, another address or a file whose identity cannot be read stays
unresolved, never matched; `app_arrived` and `document_arrival` (`arrived`,
`elsewhere`, `awaiting`, `unreadable`) say the app's and the document's arrival apart
from activation. The wait goes on while the app is still launching, its window is new
during this go or the connected browser's tab has not answered; an established window
that exposes no address ends it at its first read (`MacFourVerbs+DocumentArrival.swift`).
A requested visual read that fails, or has no capture timestamp, remains
unavailable with its cause and repair alongside any structural evidence.
Structural evidence never substitutes for a successful visual observation.
A look that pictures a window carries its own `detail.pixels` verdict beside
the words: `attached`, `unchanged` (the same image as before) or `unavailable`
with a `reason`; a picture that could not be delivered leaves the structural look
successful and says so there (`ToolDispatcher+MacVerbs.swift`, `FourVerbPixelAttachment.swift`).
A named-app `mac.look` picture is checked against its captured window's
identity and frame; if the captured window changes or cannot be confirmed,
`capture_window_changed` withholds its picture. Screen Recording and secret masking still apply.

`mac.point` is speech, not a hand: in a turn the user began (`Turn.askedByUser`),
it rings one control or spot a look found (`frame_id` with `handle` or `at`)
with a one-line label, by reads alone. It takes no driver lease, moves no
pointer, raises no app and types nothing; a stale look, a moved, changed or
covered control (for an image point, by the same rule as an act's image point),
a secret field or NativeAgent's own window refuses with "look again".
NativeAgent's own windows stay unseen: to show one of its own controls the agent
gives `own` with a name from a fixed vocabulary (`OwnControlName`: send, stop,
trust, the pane's Send/Keep/Close…) instead of a look, and the window process rings
that control itself (`OwnControls.swift`); the reply says only whether a visible
control by that name was ringed, never anything read from the window.
The one exception is `pane.look`: a drawing of the agent's own pane or kept
page, made by the window process apart from every window, holding nothing of
the screen or the rest of the app and no frame `mac.act` or `mac.point` can aim at.
The ring stays until the user clicks, scrolls or switches app, or the agent acts
or points again; `clear:true` takes it down (`ToolDispatcher+MacPoint.swift`,
`MacPointMark.swift`, `AgentMark.swift`). The user's mirror lever is "What is
this?" (⌃⌥⌘W by default, `nativeagent.whatIsThisShortcut`). It asks about the
redacted control under the pointer with a picture of that spot, in the
conversation selected when the shortcut was pressed. It refuses if a different
conversation is selected at send. It also refuses over NativeAgent's own
windows, over an excluded app, or while secure input is on. It checks app
exclusions before looking and after collecting the pointer details and picture
(`PointerAsk.swift`, `MacPointerSight.swift`).

Unknown, noneditable or secure focus refuses typing. Point objects take only
`x` and `y`. An undeclared field in a batch step or its points refuses the batch
before any act runs. Batch handle steps re-resolve the recorded identity live,
stop when it cannot be confirmed or the declared effect mismatches, and judge
each effect against the current before-observation. The post-action observation
supplies the next act's view of that window while the owner, foreground state,
focus, window geometry, document and frame lifetime still match. A pointer
move or press travels there first, from where the agent's hand last was, along
one deterministic minimum-jerk path in 70 to 260 ms, and the on-screen agent
pointer shows that path; the pointer passes over everything on the way without
an event, so the user's cursor is not moved by the reach, and a press posts one
move at its target inside the window it lands in. A hover keeps the cursor at its
point through its dwell, as a resting hand does, so a menu item stays lit and opens
its submenu and a tip can show; the user's cursor comes back when the dwell ends
([event-mac-control.md](designs/event-mac-control.md#the-pointer-travels)).
Pointer input rechecks the live window and any named accessibility target at the
point of emission. A gesture in flight belongs to its press: once a button is down,
the moves it carries and a plain release go where the press went and are not checked
again (the menu a right-click opens does not obstruct its own release), and a drop's
release is checked against what lies under it, with what the press raised (its menu,
its drag image) set aside. A gesture stopped before its release lets the button go
where it was pressed, so a refused or stopped drop drops nothing. A drop is let go
once the app shows its drag in flight, so a busy app does not take the release for
a click. A drag pressed on a window's title text takes the window by the nearest
open part of its title bar, keeping the asked travel. A system layer above the window (the Dock's full-display
window, the menu bar) is an obstruction only where input at that place reaches
it. A point that another window covers while its own window is in the
background is refused as `needs_front`: a pointer lands on whatever is on top,
so the reply says the act needs the screen and names `front:true`; a point
covered while its window is in front stays `target_point_obstructed`. A drag
checks live obstructions and secure controls. A drag may drop into another
on-screen window of the same app named by that window's title; that window is
not raised, and the drag goes ahead while either of its two windows is the app's
focused window with the app in front. A drop on a window lands on its open ground,
never on an item inside it nor where another window covers it. An image point
on a control the look recognized (its role and label read back at that point)
is judged at each input, the wheel of a scroll included and after the act's own
earlier steps too: the same control in the same frame goes ahead; anything else is
refused (`stale_frame`), naming what is there now and, when exactly one readable
control like it stands elsewhere in the window and a hit test at its center finds
it, where it is now (`"Play" moved to screen point 420,310: act there or look
again`). The point is never moved to follow it. A point where the look recognized
no control (a canvas, an unread surface) stays a coordinate
(`MacImageCapture+Provenance.swift`). An image point
takes a scroll like any pointer verb, the wheel turning over that point. A
triple_click is three clicks at one point, as a person selects a line or
paragraph, and a double or triple click is judged by the text it selects once
the selection has the gesture's shape (a word, a whole paragraph). A window's
tabs read by their names, as a person reads them, and a tab is pressed by its
name: macOS window tabs take no synthetic click. A press whose name matches
several controls asks among those controls alone, and a key's effect includes
its window's title changing, as a page loads. A type into a web page's field
goes by real keystrokes, as a page hears only those, and typed text the app
recased (auto-capitalization) reads as arrived once the field changed; a field already holding the
text in another case is still typed. A chord presses its modifier keys
around its key, as a person does, so cmd+tab switches apps. The front is where the
keys go: a system panel raised above the windows that holds the keyboard (Spotlight,
an open menu-bar panel) is the front a look reads and typed keys bind to, and typed
keys go on while the same window holds the focus and its document, however the window
moves or grows (as Spotlight's results do). A point
on a whole-desktop picture that falls on the menu bar or on a Dock item stands as
the screen shows it where the picture showed no window there, so a click there lands
as a person's does, even when the app in front shows no window (its window minimized,
restored from the Dock); where the picture showed a window and chrome now lies over
the point, it is refused as `window_drifted`, naming what covers it, when input there
would reach a process other than that window's owner, and is judged as any image
point when it still reaches the owner; a
point on a Dock icon follows that icon where it is now when the Dock has shifted, and is
refused when the icon is gone; and its answer reads back: an app come forward, a window back on screen, a menu or panel
opened or closed. A whole-desktop picture shows the system's own surfaces (the menu
bar, the Dock, Mission Control) as the screen does, and Mission Control's window
thumbnails show when they are drawn too small to read (under 0.3 pixels per point
of the window's content) or when none of the windows they could be holds a secret
field; a
click on a thumbnail lands as a person's does. An arrow or
function key carries the Fn and keypad flags a keyboard sends, so system shortcuts
such as Mission Control answer. A key's effect, or a click's on the window's own title-bar buttons, includes its window
minimizing, entering or leaving full screen, moving or resizing. A key, sent to a
focused window or to a focused element alone (a menu-bar panel), is answered by the
first change it makes: those window effects, another app or window coming forward
(as a double-click's is), or the focus, the focused element's value or its selection
moving, which is said as observed (`verification` `not_required`, `verification_scope`
`readout_only`), never as the effect asked for verified, and is not counted as a
verified effect of repeated keys. A change is two successful reads that differ; a
failed read never counts, and a field's value is read only once its role and subrole
read as not secure. A key that changes none of them waits at most a second
(`MacControl+HandGestures.swift`, `MacFocusAnswer.swift`). A window's picture shows the app's own pop-ups over it (a list, a menu), as a
person sees them, and a point in one is a point on what the picture showed; a
click on a pop-up's item waits for the pop-up to close before the after-look, so
the reading shows what the item did; letters typed while the app's menu is open go
to the menu as type-ahead, with no text field asked for. A
drag from an image point may end beyond the picture, as a person drags a
window's corner or title past its edge; its release over the window it moved or
resized is the drag's own and is not judged again. A named
click on a thing that offers no press is done by hand at the thing, and a named
open in the window in front is a double-click by hand, as a person clicks what
they see; a double-click waits, for at most a second, for the window or app it
opens to come forward before it is judged. Neither needs a readable enabled state:
the app itself ignores a click on what is disabled. A thing drawn by another
process inside the window, such as a file in an Open panel, is under the pointer
when the hit test stops at the view that holds it and the point is inside it. Matches of one name nested
one inside another, such as a row and the text written in it, are one thing,
and the act goes to the innermost. With no window, a menu path goes to the app
that owns the menu bar. The reading of a focused text shows what is selected in
it. A key
burst uses its initial observation to establish attention, checks focus after
keyboard clearance, and observes once at the end or when a change stops it.
An act's result says what the body saw after the input, in `detail.saw`:
`changed` (the window changed, and the words show what it now shows),
`unchanged` ("Nothing in the window's reading changed."), `elsewhere` (another
window is in front, and the words name it) or `now` (there was no earlier look
to compare). What was seen is the act's answer: the act is `acted` and ok.
An accessibility action that was sent but answered with an error, as a panel
drawn by another process does, is judged the same way: if the window changed
or another came to the front, the act is `acted` and ok. Input that may or may not have gone out, or input after which the window
could not be read, is `outcome_unknown`, and so are the held doubts below. A declared expectation (`after`, the
exact typed text, a save panel's placement, an answer readout) is judged apart
in `detail.expectation`: `met`, `unmet` (`acted_mismatch`) or `unread`, which
leaves a seen act ok with one sentence naming the check that could not be read.
Typed text that reads unchanged or different (`text_unchanged`,
`text_differs`) and an unread or unchanged answer (`answer_unreadable`,
`answer_unchanged`) keep their verdicts and stay unknown. In a batch, unconfirmed keys, typing
and clicks name the dispatched input and what to inspect before repeating it,
both per step and in the batch message.
For literal typing and a completed burst of printable keys without `after`,
the same focused editor can verify the insertion. Its complete value must
match the prior text with the characters inserted at the caret or replacing
the selection. A burst reads the value and selection at keyboard focus
before input and makes one final comparison. It reports the match without
quoting the insertion.

One top-level `after` judges a single act, all `steps` or all repetitions
after the last input. When the task explicitly requests `front:true`, the app
comes forward before the act and `after` runs before foreground restoration.
With a top-level `handle`, omit `front:true` because the foreground retry
cannot carry the condition. An `after` object excludes `again:true`; the plain text `after` takes it. `after` excludes native surface
targets. A step carries no `after` of its own; its `until` is a wait (below).
A refusal or mismatch still stops the movement.
The easy form is plain text: `after: "Saved"` means that text is on the window
the act was admitted for, after the act; a number is turned into its text at the
door, before anything keeps it. With a top-level `handle` that window is the
handle's look's window; an act whose admission names no window (a named or key
act on the app) takes it from a read of the app before anything is sent. A window
that cannot be established refuses `after_target_unavailable`, nothing sent.
Inside the act and before any restoration the body waits for the text on that
window as `mac.wait` does, up to two seconds: `met` (showing the view that
matched and its `frame_id`) or `unmet` (`MacFourVerbs+WorkspaceControl.swift`,
`judgingAct`). If that window is gone or another window of the app is selected,
the expectation is `unread`, neither met nor unmet, and a blind last read gives
no `frame_id`. Text matches only what the window itself shows (its title,
labels, values and static text as the reader saw them), never words the reader
writes around them. Expected text that contains text the same call types (its
`text` or any step's) is called "the typed text" in every result, record and
trace, and text that is itself secret- or OTP-shaped is withheld. A takeover's
remedy for an act with a plain `after` or a step's `until` carries no
`next_call`: send the original call again.
Every other form of `after`, and everything about `cleanup`, `again`, `front`,
frame ids, handles, targets, secrecy and identity, is admitted, refused and
judged as it was before the plain form: an `after` object the body cannot read
refuses the act with nothing sent.
For `after: {expect: "text", text}`, write the complete expected text plainly
(on one type into a `handle` that replaces, `after: {expect: "text"}` alone expects the text typed; on any other act, a type at the keyboard focus (which inserts at the caret; cmd+a first replaces there, and a select-all waits for the app to apply it before it is judged, as a key whose window change has not shown yet waits for its window to close or its sheet to come or go) or with `steps`, it is refused as a bad argument before anything runs);
`value` takes its lowercase SHA-256 instead. Omit `target` for the editor with keyboard focus
at the end, or name an editor or readout handle from the same look. A match
verifies the whole movement even when individual inputs were unconfirmed.
A different reading gives `acted_mismatch`. An unavailable reading gives
`expectation: unread` whether or not the act was seen: a seen act stays ok and says the check could not be
read. With `cleanup` declared that rule does not apply: an unread check fails the
act as before the plain form, and cleanup runs as it did. The verdict names the location and the readable result
is in `answer.value`. Missing enabled state does not prevent a read. When
the label is unreadable, the look must show the complete editor value
byte for byte. A value equal to the declaration is not a secret from the agent:
when the description is the only attribute that could not be read, the
comparison reads the real value even where the shape rule withholds it, and a
match returns it in `answer.value`; a different value withheld that way gives
`acted_mismatch` saying the reading is withheld, and is published nowhere. That
read is never made when the title, help, placeholder, caption or a nearby label
names a secret, for any other withheld shape, or for a text restore. A field
secret by what it is (a secure role or subrole, a secret entry or record, a
withheld label, an unread title, caption or subrole) is never compared and
its expectation stays unread. Only a single exact
handle type/replace can add `cleanup: {verb: "restore_text", when: "mismatch"}`.
Restoration requires an observed mismatch on the acted field while it still
holds the write. Name that handle in `after.target` to check it even when focus
moves elsewhere. Stop skips cleanup.

When an image-targeted act or thin accessibility leaves the result dependent on
sight, or no check of the effect was met, the result can carry a masked crop in
`detail.result_image` and its delivery verdict in `detail.pixels`. The result
names the picture in one clause: its ID, its size, the screen area it covers,
and its pixels per point only when that is not one. How a picture's pixels map
to the screen, and that `reply.attach {image}` shows one to the user, is said
once in the act's description. Every act
result names the latest look in `detail.frame_id`. In a script, an act whose
outcome is unknown throws `outcome_unknown` with unknown effects, never
a failure with none. Such a call has still answered: any call that ran
(`execution: executed` or `attempted`) with its outcome unknown throws with
`answer`, what it returned (for an act, its text with the look taken after the
movement, and its detail), on the caught `AppError` and in an uncaught script
error as `error.answer`. It is the host's own receipt of that call, never
fetched again, and it is redacted and paged with the rest of the script's
result; a call that did not run (refused, blocked, held, previewed) carries
none. When the act's look was taken, its words say the window as it is now is
in the answer instead of sending the agent to `mac.look`. A batch
carries the crop from its latest step that needed visual evidence and names
that step in the delivery verdict. Comparable masked images can identify the
changed area and its surroundings. When a change cannot be localized, the
picture can show the aimed area or the available window view. When the
before and after pictures the act already took compare, the result says in
words how large an area clearly changed and where its nearest clear change is
from the act's point: at it, just beside it (within 64 points, naming the
side), or elsewhere in the window. A difference too faint to be a clear change
is named as no clear change with its area; when no sample differs it says no
difference was detected in the picture at the sampled resolution, never that
the window is unchanged. The same reading is in `detail.picture_change`
(`changed`, `changed_area` or `faint_area` in screen points, `nearest_change`,
`relation`), and the attached picture is cropped to the whole changed area;
the change is evidence to read, not a target, and pointing into that picture
goes through the picture's own checks. When a stopped batch's later look
replaces the picture, the interrupted step's own comparison is kept. No capture
is added for it. Mechanical evidence of the declared effect needs no
attachment.
Screen Recording, window identity and the normal masking checks govern the
picture. Visual evidence by itself never meets a declared expectation: a
changed picture is evidence beside the receipt, never its verification.
A drag of a named element the accessibility reading identifies says how its
frame moved between the look before and the look after ("It moved 84 right,
12 down; still selected."), with both frames in `detail.dragged`; a drag whose
input stopped after the button went down reports the same beside its failure,
and a batch carries each step's drag in `detail.dragged` as a list naming its
step. A move too large to count says only that it moved.
Result images take an explicit image ID for pointing and leave the session's
implicit look image in place. A stopped batch preserves that original image
identity for its remaining implicit points. A handle step without `frame_id` is
read on the latest look when its call is admitted and is recorded without that
look, so an identical call resumes after the step that went out instead of
sending it again. Its remaining handle steps are read on the latest look then,
when that look is of the window the stopped batch recorded (same app process,
kind, title and document); any other window refuses them with nothing sent. A
call that is refused before any step leaves a stopped batch as it was.
A batch holds every look and image its steps name before step one; one no
longer held refuses the whole batch with nothing sent, and live geometry is
still checked before each emission. Waiting is part of a movement: any step may
carry `until: "<text>"` (`within` seconds, default 5, at most 15, and only
beside a nonblank `until`; a blank `until` or a `within` without one refuses the
act with nothing sent; a step's wait is short because the act holds the hand
while it waits, so a longer value waits 15 seconds and its timeout names
`mac.wait`, which holds no hand), and after that step's input the body waits, by
the same event-paced wait as `mac.wait` (`MacFourVerbs+Wait.swift`), until the
text is on the movement's window, then runs the next step. A movement holds one
window: the window of its last sighting, or else the window of the wait's own
first read; if that window closes or another window of the app is selected, the
wait ends `window_changed`, the flow stops there and later steps are not run.
`{verb: "wait", until, within?}` is a step that only waits and takes nothing
else: without `until` the whole act is refused with nothing run; `sleep`,
`pause` and `delay` are not steps, and their refusal points at that form or
`mac.wait`. The wait ends at once on Stop, a hand-back, the person's own
input (the driver's input generation moving) or the turn's cancellation. One
absolute deadline, taken once when the wait begins, covers its signal pacing
and every read, the first included: no read starts after it, each read ends by
it (a browser's renderer admission and a picture's secret-field inspection
included), a text wait's signalled change is read before it passes, and a wait
for quiet keeps its settling interval. What a completed read shows is judged
as read; a read that ends blind at the deadline reports the window unread,
never an earlier sighting. It ends before what is
left of the act's time with the settlement reserve outside it, so its receipt
always settles. The window it last read is the act's
current evidence and picture; when that last read is blind, so is the result,
and it publishes no earlier `frame_id`. Text not seen in time stops
the movement there like any stopped flow, with the window as it is and the step
that waited; done steps are reported done, and a resumed flow waits again for
the last kept step's text before the next step is looked for. The act's
deadline grows by the waits its steps declare, to at most 180 seconds. Awaited
text that contains text the call types is called "the typed text", and an OTP-
or secret-shaped value is withheld. A movement stopped at a wait, or whose
expectation was not met, says `effects: occurred` only when every step was seen
and input left the hand (events emitted or accessibility delivered); a write the
field already held sends nothing and is not `occurred`. A step's
`within` is kept in the flow's record as declared (up to 60), so a flow stopped
under an earlier build is still recognised and nothing is sent again. A step
seen after its input is done (`verification: not_required`), its own operation
record (a standalone act's too) settles so at that verdict, before any declared result judges the reply,
and the flow goes on; a settlement that fails is carried as
`operation_record_error` in the step's and the batch's result; a step whose effect stays unconfirmed
(no read after it, or a held doubt about typed text or an answer) stops the
flow there (`step_unconfirmed`) with the window as it is, before any later step
runs, and a resumed flow stops the same way at every kept unconfirmed step that
is not the last. Whether Return follows a write is judged on the next step that
sends input, past any wait-only step, so an inserted wait never turns a refused
background write into an allowed one. A batch that
ran every step reports its
execution and its effect apart. Without a declared result, a last or kept step
whose effect is unconfirmed makes it
`status: outcome_unknown`, `execution: executed`, `verification: unverified`,
naming `first_unverified_step`; an absent optional step is skipped, never
counted complete (`steps_skipped`); in a door batch, as one unverified act, it blocks
subsequent ordinary changes, while reads and declared cleanup remain eligible
until the user stops the turn. A stopped batch counts what went out across all
its steps (events emitted, AX delivery, unresolved effects; a skipped optional
step is not input), so an earlier emission never reads as `effects: none`. A
refusal after a changed world (`window_drifted`, `stale_frame`,
`front_raise_failed`, `front_window_changed`, `needs_front`, `window_not_key`,
`focus_moved`, `target_point_obstructed`, `unknown_image`) keeps its own reply;
a refused dispatched act that shows the view read before it says that view is
from before the act (`MacFourVerbs+SemanticExecution.swift`);
when input already went out it adds that the input was not sent again and the
state must be established before acting again. The dispatch receipt of every
`mac.act` keeps a compact `verdict`, read from the final result after its
outcome projection (deadline and continuation refusals included): reason,
status, verification, what was seen (`saw`), how a declared expectation was
judged (`expectation`), world, effects, the given app, handle, frame or image and
target, and the step and event counts, each a redacted scalar of at most 160
bytes, kept inside the receipt's bound (`MacFourVerbs+Act.swift`,
`MacFourVerbs+Batches.swift`, `ChatToolDispatchTracer+MacActVerdict.swift`).
Effect comparisons require complete affordance coverage on both sides to use
control additions or removals as evidence. AX truncation and omitted affordances
each make that coverage incomplete. An affordance cap alone leaves independent
modal and readout evidence available. Readout evidence keeps each element's
identity through the comparison, even when another readout displays the same words.
A change outside the acted control verifies nothing on its own. An act,
sequence or burst can name one other readout from its own look as where
its answer arrives (`after: {expect: "answer", target}`). A
structured look lists the handles of readouts eligible for this in
`detail.controls.readouts`. A label such as `display` cannot stand in for a handle.
That readout's native element is held before emission and
read again after, within the act's own budget, with every app notification
judged. Its change verifies the movement. The receipt returns the new reading only as
`answer.value`, which retained records keep redacted, and its verdict sentence
never quotes readout text. A secret, withheld or unreadable readout is refused
before anything is touched (`MacControl+ActAnswer.swift`). A handle scroll is
judged by every scroll position change whose nearest owning scroll area is the
requested one.
Semantic handle presses and opens use that control's advertised handler;
missing support refuses the operation, never selecting an ancestor, an Open
chord, a click or a double-click.
AX read failures carry their cause; they never establish enabled state, an empty
subtree or a clear screen. Named activation and gestures such as hold require
enabled-state evidence. Named scrolling can use a control with unknown enabled
state if the usual target checks pass. A look's coverage is one verdict: its words,
`detail.partial` and `detail.coverage` (`complete`, `missing`,
`optional_attribute_gaps`) read the same gaps, and a partial look also carries
top-level `partial: true`, so it never counts as complete read evidence. Cut
accessibility content, unreadable action names, an unreadable enabled state or
label (which withholds that control's verbs), unreadable editor values, failed
OCR tiles and a capped or failed menu read are missing; a menu read scoped to its
top-level names is not. Other unreadable attributes are metadata, named and
counted, and leave the look whole. The AX reader classifies the gaps
(`MacAXValues.swift`, `MacFourVerbs+LookCoverage.swift`). An authored app sense
keeps the admitted observation's `partial`, `coverage` and `pixels.status` beside
its page, with no further capture (`SenseDoor.swift`).
A wait that cannot subscribe to the app's changes refuses rather than
sampling after subscription failure.
An AX write, including an unsupported one, returns its own outcome and readback;
it never triggers physical typing or another AX writer. An unchanged value
leaves the write unverified; inspect the readback before another write.
AX focus must actually take before keyboard delivery.
Identical menu paths stay ambiguous unless only one is enabled or a supplied
chord selects one; the menu owner (`MacMenuBar.swift`) shows the choices.
An unnamed menu act from a windowless look stays with the process sighted in
front. Popup readback requires a matching popup in the original window. A capped
menu listing reports incomplete coverage.
A call stopped before starting reports `execution: not_run` and `effects: none`,
while an interrupted call reports `execution: attempted` and retains a confirmed
effect (`effects: occurred` with its id) when its owner can establish one,
otherwise reporting `effects: unknown` with instructions to check before
repeating it.
Foreground, Trust, Write and capture identity checks retain their existing owners.

When a read returns an answer described as `partial`, `answered` or `accepted`,
the door can write `result_class: succeeded` and `execution: executed` on the
receipt. A read that was refused, not run, waiting on the person or failed
keeps that ending. The shared result classifier gives a recognized
`result_class` precedence over the receipt's `status`. When `location.read`
returns `location_unconfirmed`, the door preserves `result_class: unknown`.
A batch containing only that step reports `outcome_unknown` with zero
completed steps. An ordinary script records the location step as unconfirmed
and can catch its reported reason to handle it in code.

Relative file paths resolve once from the canonical workspace root. Signed
bundled `docs/` paths select their namespace before resolution; a failure there
returns that cause and never tries a same-named file under another root.

Sense-served replies identify the material actually captured, with their own
continuation and provenance (`SenseDoor.swift`). Explicit raw file reads return
the reader's own envelope without consulting the sense registry. A failed sense
returns as itself, never with a second read behind it. Basic and Full Mac file
reads return that failure unchanged; `raw:true` is the caller's explicit view.

## No loading lifecycle

There is no model-facing catalog/load/unload flow, turn-start schema preload
or per-session active-tools store. Installed schema updates apply next turn.

`ToolNameAliases` binds current internal executors to app actions and translates
only their declared public/internal argument names; [`ToolNameAliases.canonical`](../Modules/NativeAgentCore/Sources/DeskCore/ToolRegistry/ToolNameAliases.swift)
is the single name declaration. Retired tool-call names, action spellings and
discovery/load names are unknown calls, except the action spellings
`ToolNameAliases.retiredActions` still names: `mind.pin_concern` answers as
`mind.care`, the agent moving a care of its own
([Subconscious](SUBCONSCIOUS.md#a-thought-about-a-care)). Argument interpretation belongs to the
shared action binding described above; provider-safe wire names remain a
separate transport encoding.

The door checks normalized arguments against the owner's schema before
execution ([DoorArgs.swift](../Modules/NativeAgentCore/Sources/BodyRuntime/AppDoor/Arguments/DoorArgs.swift),
[ActionDescriptor.swift](../Modules/NativeAgentCore/Sources/BodyRuntime/AppDoor/Catalog/ActionDescriptor.swift)).
The invocation holds the decoded arguments for the exact call so preflight, approval
wording and execution read the same value. Native transport metadata stays
outside the public argument object: resident and helper
model calls and their batch entries lose every `__` root field at their shared
wire boundary, before the host adds session and execution metadata. An unavailable or
unreadable contract refuses execution. Runtime-supplied public fields are declared
by the receiving schema too. Folding an action does not add a second input
contract; authored wakes receive `input.wake`, and native actions they reach
still check their own args. A resident part returning `needs_me` on
[`held`](skill_manifest_spec.md#wake-signals) asks for judgment once per
delivery through an owed `body` happening. The run's peer provenance
travels with the request, which grants no authority.

Contact reads retain unavailable state and its cause; a failed peer read never
becomes an empty directory or an old contact binding. If an effect committed
before a fresh projection failed, its receipt keeps that committed effect and
marks the projection unavailable. A declared reply file that cannot
be read reports that failure with the command evidence and repair; stdout
never stands in for its promised reply.

Internal executors and saved Trust keys still exist where actions need them.
A folded action re-enters the gated dispatcher under its underlying executor
name; home likewise re-enters its internal executor. Saved blocks and domain
gates continue to apply. Internal names are not additional request schemas
offered to the agent.

Studio-wander and bridge execution paths can have their own declared lists
for the provider request's tools field. Their internal dispatch contracts do
not enlarge the ordinary chat request. The Tools UI reads the manifest rather
than calling discovery.
Catalog/schema and result-section encoding errors surface with their owner;
there is no invented empty contract or empty successful result. Inline model
choices require the offered `provider::model` option ID; a bare model is not a
provider selection.

## Extending the agent's reach

- Built-in capabilities are the app's own actions: registered app actions, not
  additional request schemas.
- The built-in search action appears as `web.search`. `web.read`'s arguments,
  selection, paging, source receipt and failure codes are declared by its
  action (`BrowserActions.swift`, `ReadPageArgs.swift`) and served by the
  research fetch (`ResearchFetchRecord.swift`).
  The source receipt records the read. Pruning runs separately. Only an
  outstanding pruning failure adds `receipt_retention` to the live answer,
  with its cause and remedy. A successful pass clears it.
  A web read reports the whole text only when both transfer and extraction
  are complete and the selection returns everything retained.
  Stop releases the fetch immediately even while synchronous DNS is outstanding;
  that lookup may finish later, but its result cannot resume the fetch.
  Research HTTP requests use a private ephemeral session with no shared app
  cookies, cache or credentials. A fetch beginning at a public address refuses
  HTTP and meta-refresh redirects to loopback, unspecified, private, link-local
  or shared addresses, or hosts whose addresses cannot be resolved. Every resolved
  redirect address must be public. Fetches beginning local keep their network reach.
  An HTTP redirect to an `http:` address is followed as its `https:` address.
  Admission checks the resolved addresses; URLSession resolves again for its
  connection. Connections are not pinned, so DNS rebinding remains a residual.
  A successful thin/JavaScript-gated HTTP extraction opens the page in Chrome
  through the same app door (`chrome.navigate` with `new_tab:true`), which owns
  the settled page readback; the result keeps the HTTP evidence beside Chrome's
  page or actual blocker, and the longer served text wins
  (`ToolDispatcher+ActionDispatch.swift`). That navigation carries the read
  as its occasion, so it opens no Chrome news watch of the tab; the tab and
  its readings stay reachable, and a `chrome.navigate` the agent makes itself
  watches as before. Chrome may use the signed-in
  session; no consent is dismissed. HTTP failures do not select Chrome.
  Chrome's [read contract](../Extensions/NativeAgentChrome/README.md) owns
  bounded settlement, overlays, graphics and continuations.
- `maps.search` and `maps.route` declare their query split, steps and timing
  in `ToolDispatcher+MacIntegration.swift`; route timing states
  `traffic:"not_included"` and never claims a traffic-aware ETA.
- `persona.write {kind, content}` returns `content_digest`, the SHA-256 of the words
  it committed. `persona.read {kind}` returns `content_digest`, the SHA-256 of the
  words it read, alongside `content` and `size_bytes`; `persona.doc {doc}` reads
  SOUL, USER, AGENTS, VOICE, GROWTH, MEMORY or `surface:<surface>` the same way.
  The self is what the agent holds in mind, and it lives nowhere else
  ([the self](AGENT_IS_THE_APP.md#the-self)): a write, append or rest is one
  change in mind, and no result carries a `path`. USER is the agent's picture of the
  user; it comes from pinned memories, and these verbs do not write it.
  `persona.append {kind, title, content, from}` takes optional `from`, the ids of
  memories the section takes into mind; they leave recall as graduated and the
  result adds `held_from` (the ids that graduated) and, when any stayed recalled,
  `still_recalled` (`{id, why}`). An id not recalled now refuses with
  `memory_not_recalled` and changes nothing. `persona.rest {kind, passage, because}`
  rests one paragraph, or consecutive paragraphs, exactly as held: they leave mind
  and become one memory, still recalled. It returns `status:"rested"`, `memory_id`,
  `held_since`, `content_digest` and `bytes_rested`; it refuses with
  `passage_empty`, `passage_not_held`, `passage_held_more_than_once`,
  `passage_rest_unfinished` (an earlier rest saved part of it; rest that part
  first) or `passage_not_kept` (memory does not keep it), changing nothing, and
  fails with `passage_rest_pending` while memory has not finished admitting it or
  `passage_still_held` when the document changed underneath (the memory is kept
  and the passage stays held; a retry rests into it). A rested GROWTH line REM
  approved is not offered again. Resting is not removing
  ([the self](AGENT_IS_THE_APP.md#the-self)).
- Grow executable abilities with `ability.save`; `ability.enable` keeps a draft
  or turns an ability back on. Run it as `authored.<id>` or its declared
  `face.action`; read it with `ability.read`. A part whose header declares
  `answers` is run only through the door verbs it answers. Every ability verb accepts `id`
  bare or as `authored.<id>` and receipts name the bare id; unknown ids return
  the nearest three available ids. Resume keeps its required `run_id`, with
  optional `id` binding it to that ability before claiming the run. Under Full Mac
  the agent can keep its own save immediately; other keeps require rehearsal
  (`ability.validate`) and the user's exact-version card. Only the user can lift
  an off mark they set. Code, reach, input schema, fixtures and sandboxed ESTree
  analysis share one candidate and admission, checked on every run. Retained admissions keep their identity and their exact body supplies any analysis still needed. Authoring uses only these current action names; retired names
  remain unknown under the [dispatch contract](#no-loading-lifecycle).
  At launch, a changed bundled seed replaces an untouched installed seed,
  keeping the old version as previous; authored edits are preserved. The seed
  path also seals the turn at launch and missing-turn installation. An authored
  turn hears the shipped description and source beside the agent's. The agent's
  own revision stays authored, including when the agent adopts shipped code.
  Launch logs each seed's installed and bundle program digests and ownership without rewriting an
  unchanged seed. Persona, guidance, memory, diary, Desk and settings stay outside it. The seed
  catalog's shipped ids and `native-` are reserved for new parts; installed
  shipped abilities can be revised through normal admission. Turn records are
  a separate kind. Future shipped parts use `native-`. See the
  [manifest spec](skill_manifest_spec.md). A [practice note](HABITS.md#h3--keep-what-repeats-not-what-happened-once)
  can name active authored abilities whose current versions completed the same
  consecutive calls. A familiar read sequence can match a whole run, and a distinctive
  opening can bring one ability to mind while work remains. The agent decides whether
  to reuse it, keep a sibling or continue by hand. A match never runs an action.
- A line of the agent's own (`agent.job {agent:"self"}`) is shaped at birth
  through the same action, no other door: `as` a saved helper (its words and
  pinned model, the agent's whole turn with that helper at work, a fresh
  conversation), a pinned `model` and `effort` (`provider` only when more than
  one connected provider offers the model), `from:"here"` (born knowing this
  conversation as it stood at the call) and `result` (a JSON schema of type
  object or array; `agent.read` returns `value` or `value_error`). Its read
  shows `as`, `model`, `from` and `result`; the contract is
  [Jobs](agent-communication.md#jobs).
- An ended line continues through the same action:
  `agent.job {agent:"self", continue:"<job id>", brief}` from the
  conversation that started it gives the line its next turn in its own
  conversation under the same id, keeping what it was born with (the shaping
  fields, `done` and `desk` are refused with `continue`), narrowed by the
  sender's file access and peer sources. A working line is refused: wait for
  it with `await_with`, then continue it. Reads of an ended line that can
  continue name `continue_with`; the contract is
  [Jobs](agent-communication.md#jobs).

`web.search` searches SearXNG and returns its results or an explicit failure
with setup or repair guidance (`ResearchSearchResponse.swift`). Malformed
results, engine entries, answers and infobox fields produce named `gaps`.
Valid siblings still return. An empty result with gaps cannot establish
no matches or confirm that the search service is ready.
Required response/envelope failures still fail the search. Without configured
SearXNG, search is unavailable; it does not select a browser route.
Cancellation stops the search.

## Where actions come from

An action is declared natively through `AppActions` (the registry's declaration and group extensions), by a part's header `answers`
([manifest spec](skill_manifest_spec.md)), or, for every runnable ability, as `authored.<id>`. An answered verb keeps its action id, arguments and class; the door registers it on the
part's `face.page`, admits its args against the declared schema, judges it by its declared class with the Mac integration switch of
the part's app reach, and runs the part with `{verb, ...args}`. No native schema, alias or route row remains for it, and a native
declaration of the same id wins until it is deleted. Mail, Notes, Messages, Music and Chrome history are answered by parts
(`native-mail`, `native-notes`, `native-messages`, `music`, `music-library`, `native-chrome-history`) that the agent can revise; the stem
keeps the AppleScript executor and its per-event write checks, Trust and the cards. A verb declared read runs read-confined. A verb a shipped seed
answers never ranks below that seed's class (send stays send, irreversible stays irreversible), whatever a revision declares. Its Mac
integration switch gates it as the native verb's did: before any card, at preview and at the part's run, with the user's inline grant request;
a verb that reads the user's files with no app switch over them needs admitted Full Mac and is refused without a card.

The Memories page and `memories.search` include [what my hands learned](MEMORY_SYSTEM_MAP.md#what-my-hands-learned).
Read the item's `memory:hands-…` key on `page:"memories"` for the actions behind it.
`memory.forget` accepts that key or its `hands-…` ID. These items have no pin or rewrite action.
An explicit `page.show` or `pane.show` bypasses learned restraint and leaves the existing host and user holds in force.

`memory.rewrite` takes an `id` and can change `text`, `pinned`, `restore`, `roots`
or `context_topics`. On a correction, instruction or preference, `context_topics`
replaces the whole set with up to eight phrases of 1–120 characters each.
An empty list clears the scope. Omit the field to keep the current topics.
The receipt returns the saved `context_topics` when the field is supplied.
A rewrite of the same set writes nothing when there are no other changes.
The receipt's `effects` is `occurred` when the memory changed and `none` when
nothing was written; a committed `memory.forget` answers `effects: occurred` with its `id`.
Topic equality ignores order and case. The first spelling of a repeated phrase is kept.
A peer-steered turn cannot restate topics. Saving the same words with
`memory.commit` merges topics into the kept set, with the kept topics first.
The [memory commit receipt](MEMORY_SYSTEM_MAP.md#writing-memories) reports which
supplied topics fit, which replacements landed and whether the saved memory
awaits vector admission or is archived.

## Scripts

`AppScriptRunner` binds the door to [`OwnedProgramRunner`](../Modules/NativeAgentCore/Sources/SenseCore/AuthoredCapabilities/OwnedProgramRunner.swift) for fresh JavaScriptCore execution with
`app.<action>(args)`, `app.call(id, args)`, `app.read`, `app.find` and `app.log`.
No direct filesystem, network, process or timer API is exposed; every nested app call re-enters the same gate chain.
Script calls read the call the door's way, by the same keys a saved
ability's literal `app({…})` calls are read with (`OwnedProgram.Calls.requestKeys`
in `OwnedProgram+Calls.swift`), so its fit check sees the same arguments; a
malformed call refuses before execution. `preview:true` on either a batch or an
entry dominates: an entry cannot disable a batch preview.

Every registered action is callable from a script under its ordinary gates. Script
method lookup accepts the door's page prefixes without regard to case, as in
`app.diagnostics.doctor.run({})`.
Script composition has no effect class of its own: each nested call reaches
admission with its own class and the held request ceiling. Read-only requests
can compose reads; any write, send or destructive step is refused before it runs.
Each write retains its gates and receipt. A refused call throws `AppError`,
which the code can catch. When a top-level `app` script (not a script inside
a batch, an ability or a part) ends on a `TypeError` of its own code after calls landed, its
result can carry up to six entries in `answered`. Each distinct landed action gives
field names for its answer in this run. A successful read of a held observation
counts within those six, keyed by `result.page` and its handle, with the source's
coverage. Its fields come only from the page the script received, after checking
the same authority and observation again in the script that received it.
A typical field list is `items[{name, size_bytes, …}], has_more`. A declared answer key comes first
only if it is among that answer's safe field names. Nothing remembered fills it, and a call
whose answer holds a redaction anywhere is left out. If every call was a successful read
and the script changed nothing, the generic recovery instruction points to up to six
still-authorized observations by call number, `result.page` handle and original coverage.
Specific remedies, including those for approvals and uncertain effects, take precedence.
A call that raises an approval card, like
`card.request`, is held for the user: the script stops there with the card's
pending receipt. What Full Mac runs without a card, and what still asks or stays
the user's, is stated under [authority and receipts](#authority-and-receipts).
Home may be read;
use named actions for its items. Secret arguments still require a single action.

A script that did the work and checked it returns `{say: "<the answer>"}` to end
the turn in its own words, judged as described beside `then_say`: when they stand
they are said and the turn closes with no further model round; otherwise the
result comes back to the agent with `then_say.because`.

Object answers from the app door in scripts, saved abilities and parts carry
`form`. `form.covers` names the answer's field and `form.value` is that same value:
the action's declared answer key, the first group after the arrow in its action line,
when the answer holds it; otherwise the one plainly named field of the answer that holds
its rows (a non-empty list of objects), leaving out receipt, paging, coverage and part-run fields. When no declared key
is present and no such field or several stand, `form.covers` is null and `form.value`
the whole answer. Coverage and `r.more()` read the same way for either key; only a
declared key has a declared whole-by-nature verdict. For the supplied arguments, `form.complete`
is `true` when the owner confirms the value is whole, `false` with `form.why`
when the owner reports a cut or more remains, and `null` with `form.why` when
the owner gives no verdict. An owner confirms it in the answer's own markers,
or in its action's declaration for an answer that is whole by nature (a time
reading, a returned id) or whole unless named fields of that answer say
otherwise (a helper's read when its status is ok and no further cursor is given). When the owner marks the cause, `form.why` names it:
the field that was cut, bytes dropped at retention, a limit reached, items left
out or the gaps its coverage lists. `form.next` is null unless a declared read has
owner evidence of more of the same answer and different arguments for another
read of the same action. In that case, `r.more()` makes the call through the usual gates
and limits. Both properties are non-enumerable. The handover computes the
form on live and replayed calls. Serialized answers, receipts and journals omit it.

A call the agent made that landed is a value it keeps. The closing `tool.dispatch`
record of one action's call, top level or inside a script or batch, keeps `called`:
the call's own arguments exactly, written only when the call landed (not a preview,
not automatic), no redactor would alter them, its action declares no secret argument
and writes no credential, and they fit 16 KiB; otherwise the call is not a value.
`trace.calls {action, limit?, before?, scope?, session_id?}` gives them back newest first as `{action, args, at}`
(limit 1 by default, at most 20), with `why` when none is kept. A call made earlier
in the same turn is already there. Calls span all conversations by default.
Use scope "conversation" for the verified calling conversation or name one
with session_id. A scoped read without a verifiable conversation fails.
The conversation and the inclusive `before` cutoff apply before the limit. Calls remain unavailable under untrusted steering.
`app.past(action)` in a script is the newest kept call, an ordinary nested
`trace.calls` call, and throws `AppError` when none is kept; `app.past(action, n)`
is an array of up to `n`. Each call value, wherever a `trace.calls` answer reaches
script code, carries a non-enumerable `again(changes)` that makes
`app.call(action, {...args, ...changes})` under the ordinary gates, cards and
receipts: it grants nothing, and serialized answers, receipts and journals omit it
as they omit `form`. A turn an untrusted voice steers gets no past calls: they can
hold the user's words.

Each successful read-only call in a live top-level script, including `app.read`
and `app.find`, leaves an entry in the script receipt's `observations` even if
later code throws. Match `n` to `calls`. Each new read has its own short
`result_handle`, `observed_at`, `coverage`, byte count and one-line `shape`,
written as an action line's answer is (`items[{name, …}], has_more`), or as a
type and count when the answer is not an object with named fields. The same
ordering as `answered` keeps a primary list such as `traces` ahead of
bookkeeping fields in the one-line budget.
Calling the source again always runs it and keeps the two answers separate.

In another script this turn, use the handle from the receipt.

```js
const before = app.result.page({result_handle: "oa12b34-1"})
return [before.held.observed_at, before.value.record.title]
```

`value` is the original structured script answer with the door's masking and
redaction. `source_call` gives the redacted call and arguments. Add
`select:"record.title"` for `selected` or `page:0` for sections. The usual
`query`, `pages`, `raw` and `next_call.input.args` rules apply within the same
script scope. Paging cannot complete a partial or clipped source. Reuse is
marked `held` with the original handle, time and coverage. It creates no new
observation, proves no closing words, grants no authority and supplies no
current version check. A write still meets the live gates and version check.

Only live top-level scripts in the same turn under the same authority,
steering and audience can use these names. If a script adds a steering
source, its receipt withholds new handles from before that change and gives
the reason in `not_held`. Reads made under the final sources keep their
handles. These names expire at settlement or process loss. The turn keeps up to 256 whole observations and 8 MiB of
encoded answers and calls. The entry that needs room lists oldest names
released in `dropped`. An answer too large to keep whole, or one that cannot
be held safely, says why in `not_held`. An unavailable name refuses without
calling the source.

`setting.set` takes `setting`, `value` and optional `because`. The Settings rows for
the agent's mind say the agent can set them both ways; they need no quoted request
or Trust posture. The agent can also set `settings.sidebar_hidden` (Boolean) and
`personality.user_name` (1 to 80 characters after trimming, without control
characters) without a quoted request or card. The sidebar follows the saved
value live. The preferred name updates `memory/profile.json.userName` and
preserves earlier names for exact matches on existing Desk waits.
For other settings below Full Mac, a turn the user started
runs on its ask; any other model turn's `because` quotes at least three words
of the user's or trusted agent's request, unless restoring the agent's previous
change. The agent can lower a Trust row at any posture.
**Under Full Mac a lever a card can carry is the agent's, unless an untrusted voice steers the turn.**
The agent's call follows its ordinary class and reach, with an agent receipt and undo where its owner supplies one;
the destructive class still asks. This includes settings raises and user-only rows.
Below Full Mac a raise, a change to a user-only row (including a raise to Full Mac) and a lever a card can carry
stay the user's: in a turn the user started, every one the
agent calls runs on that turn's ask as the user's act (decided by the user,
their message on the receipt and consent record, no quote and no card), and in
a turn an untrusted agent steered, the agent's own thought started, or a Mac
Ask, Query Memory or Remember intent started, it asks
the user on one card for the exact call. Mac intent arrivals always wait for
their own turn; they cannot join a running turn and inherit its ask.
A card still waiting for a call the user's ask decided is withdrawn as decided,
with their message. Only what
needs the user's own hands (a secret, a sign-in, a code from another device,
a macOS prompt) stays theirs alone. The declaration's `asks == false` class stays unchanged:
system dialogs and privacy answers, the user's own chat words, answering their card, pairing by code,
damaged-policy Safe authorization and resetting identity require the user. Safe allows none of these.

`OwnedProgramRunner` owns source, read and action limits and the shared
progress clock: a renewable no-progress window (`ProgramProgressWindow`),
excluding host waits.
Its receipt retains completed effects if a later step fails; a script is not
an atomic transaction or a rollback mechanism.
Stop ends the helper immediately and cancels its host call, then waits for
the host's actual terminal result. The final journal retains that result, and
the receipt its effects and returned handles, even when it arrives after
Stop. A completed call replays from its saved answer rather than running again.
Program returns stay whole until the shared
[result boundary](ANATOMY_OF_A_TURN.md#5-the-model-answers-or-requests-a-tool) retains and bounds the
model view; a program receives each step's whole answer, and each journaled
step's answer stays in the private journal ([receipts](#authority-and-receipts)).
A long provider result names its durable `result_handle` and `next_call`; `result.page` pages,
joins or selects fields from the retained body (`ToolResultPageArgs.swift`,
`ProviderToolResultRecoveryStore+Paging.swift`). The paging call in `next_call`
carries its page and read mode across turns and relaunches, and it is the only
continuation: no read position is kept between calls, and every read names its
`result_handle`. When more search
pages remain, the literal query is in `next_call.input.args`. Search pages are
a function of the result and its query alone, so a search page that exists is
returned as asked, after a relaunch too; a search page past the end of that
query's matches answers its page 0 with `page_asked`, the query's `page_count`
and `page_note`, in every answer form. Section and raw pages past the end are
refused with `page_out_of_range` and their page count. The read is limited
to the retained body and preserves the call's receipt, settlement and trace
(authorized 11-26 as a field projection; built on `result.page` so it cannot
change what a call recorded). Retention failures are explicit and do not
establish the action's outcome. An unavailable handle offers a scoped
`trace.recent` lookup, using the receipt ID when available. The global
preflight scan and its unsupported expiry claim are retired.

## Authority and receipts

Each new call starts at `DoorPipeline.dispatch` with its held turn. In order, the
pipeline intersects the request's file ceiling, binds the call and its re-entry
door, opens its dispatch trace, checks peer provenance, and binds helper or
waiting-host work. Trust then judges the exact call, checks any claimed replay
against the spent approval, and decides whether to refuse, ask or run. An
admitted call runs with its own injection capability and verified session.
`executeAdmitted` consumes one `SecurityToolAdmission` holding the tool, input,
surface and turn. It cannot be stored on the invocation or passed on to a nested
call. If argument normalization changes that input, the executor still refuses it.
Outcome accounting and peer labelling finish inside the trace. Workspace tab
cleanup and arrival notices follow it.

Work that resolves or completes an admitted call keeps that admission.
Only the exact call named by a card can
spend its approval. Full Mac still respects authenticated origin, the request
ceiling, explicit blocks, integration switches and macOS grants.

`PermissionLaw.workRefusal` owns admission under **Pause everything**. An exact
user act can pass the door's Pause check. Chrome effects, raw remote Mac control,
and Full Mac authority checks refuse while paused. Chrome reports the Pause
reason and points to the same **Pause everything** control to resume. If Pause
interrupts a dispatched Chrome change or reload verification, its effect stays
unconfirmed. Work admitted through `UnattendedWork` is held while paused. With
saved Autonomy on or an explicit `full_mac_os` permission level, the hold keeps
causal offers owed and admits user-authorized helper recovery. When Pause is off, that admission requires
saved Autonomy or Full Mac posture. The automatic night uses presence and rest
checks for admission and runs dream and REM under their own cycle switches.

A helper, timed part, or carried queue step can report its own blocker with
`app {"action":"repair.report","args":{"problem":"what failed and what would unblock it"}}`.
Describe the evidence and omit secrets. The action goes through the normal
door checks. `RepairOwed` records the report under the originating work, with
its steering, and Home shows it on **OWED**. Repeating the same problem for
that work links the new report, its turn evidence and its steering to the open
debt. This also works when a carried queue step runs through Thoughts. A later
successful run alone leaves the debt open.

Native actions and tool schemas declare their effects as `CapabilitySet`
members. Trust judges those bits directly. Receipts encode their sorted wire
names, and decoding an unknown effect name fails. A part's JS header declares
its reach through `PartReachGrant`, including exact app and secret grants.
When a native caller limits a part's reach, every declared permission must
match a wire name in the caller's ceiling.

Every entry that can start a call re-enters `DoorPipeline.dispatch` with its
held turn and is admitted there, never on its own: batch steps and determined
reads, script calls (after the script checks credentials), authored and part
calls (with their declared reach and originating turn), host primitives (their
deferred body runs inside that admission), part thoughts (with the original
user text), the desktop courier (after its call budget and target check),
folds and plural calls, Home and page names, permission remedies, contact
messages, helper runs, Desk mutations, undo and approved replay, native calls
and user taps, peer wakes and carried work, and model calls. The batch checks
steering and Stop between steps. A pending contact send records its card on
the exchange so approval resumes the same send. Only a helper run's queue call
spends its grant. Approved replay re-enters with the card payload: the inbox
spends first and the pipeline verifies the exact call and origin. A tap
verifies the sender before supplying the user's act. A tainted write-capable
wake ends before dispatch. A traced call settles its terminal event on the
originating bus, including after Stop.

Every action and internal executor declares its effect where it is defined: class (read, write, send, destructive), reach (the agent's or the user's), capabilities and an argument policy.
The forms carry the common case: a read is a safe read; a door action is a read when it says `read:`, else a write to app data unless it says otherwise.
The security profile projects that declaration, and argument policy only narrows it; nothing is inferred from an action's or executor's name.
The execution result owns its effect verdict; receipts preserve it and the outer door fills only missing metadata.
Nested part calls combine receipt effects using the shared verdict order of unknown, partial, occurred, then none.
An unrecognized explicit verdict is unknown. Missing evidence still follows the enclosing call's read or write policy.

`app.install` and `app.restart` return `world: "settling"`, the owner's `runId`
and the original `dispatch_receipt_id` after the helper takes the handoff.
`left_behind.audit_path` names the retained audit. The
replacement launch advances that receipt and posts one “running build X”
happening. Read the same ID with `record.read` using `of: "experiences"`. An
observed receipt includes the replacement `pid`, `build` (the same identity as
`agent.introspect.identity.build`) and `happening_id`. A failed or stopped
handoff carries `world: "unknown"` with the reason. If a launch might already
have been requested, a later matched launch can still settle the receipt.
`page.show`, the foreground restore in `mac.act` and the Desk writes whose
committed operations `desk.read` can establish (`desk.close`, `desk.wait`,
`desk.note`, `desk.set_status`, `desk.blocked_on`, `desk.work_log`) declare an
owner read with `proves`. Those Desk writes hand the door every operation
they committed, and one read of each affected item establishes them; other
Desk writes, and a `desk.wait` that declares a cause without a note, carry an
effect verdict without an observation
([Desk](DESK.md#my-queue-and-waits)). The door projects
`world`, `world_evidence` and `left_behind` before classifying the call.
Folded actions carry this evidence into the inner dispatch trace, and scripts
and batches receive the same verdict. `observed` means the read matches the
postcondition. `mismatch` carries the result of a conflicting read.
`unknown` gives the reason confirmation was unavailable. Both stop the
call from counting as successful while preserving the owner's execution and
effect evidence. The compact trace retains the verdict, and beside it, bounded
and redacted like its other fields, what the owner established for the next
reading: each `message_facts` state and identity, its `read_with` locator
(the action and identity arguments only), and `next_offset` beside `has_more`. Actions outside this
coverage and calls that reach no covered effect carry no `world` verdict.

`page.show` checks the mounted scene against the destination resolved by
navigation, including a selected item when the renderer can identify it. Chat
compares the resolved conversation ID with the mounted selection and reads
the open conversation's ID and title in `world_evidence.readback.conversation`.
A different observed conversation ID reports `world: "mismatch"`. In Simple,
Knowledge lands on the graph sheet over Memories. The page-content read
follows the mounted destination. The landing proof waits at most 5
seconds, or less when the enclosing deadline comes sooner. If
that time ends before the proof is complete, the receipt explains why and
gives `status: "outcome_unknown"`, `world: "unknown"`, and `effects: "unknown"`.
A completed proof gives the resolved destination and the one the scene reported.
`left_behind` records residue the proof can account for, with
unread residue identified separately.

**A receipt shows only what its call's own output is allowed to show.** A nested
call (a row of a script's, ability's or part-backed action's `calls`) keeps its
identity and outcome, never its raw result; a generated image appears only
when the enclosing output names its path. A top-level script can reach its
redacted [observations](#scripts) during the turn. The private replay journal
is separate. A stopped strict run's receipt names it by
`journal_ref` and never carries it, so no trace, transcript or experience holds
it. `CallLedger` is the
allowlist: the journal publishes its ledger through it, and a reader of a row
stored before this law reduces it the same way. What a program wants seen of a
call, it returns.

Ability admission, Trust/consent, input and part gates, wake admission and resume
refusals use the same dispatch completion writer as executed calls. Their receipts
keep the owner's reason, checker and remedy; `abilities/state.json` retains that
evidence in `lastRun` with the refused attempt's own time. Runner provenance prevents
outer app receipts from counting the same run again. An unavailable identity stays
unattributed, with its accounting failure visible, rather than selecting another
ability or version. Home's refused-run rows read this owner directly.
If ability run state is unreadable, call `abilities.restore_state` without
arguments to get the checked digest and readable accounting rows. Restore with
both `state` and `expected_digest`. Keep readable rows unchanged and use
established evidence to recover damaged rows. The action preserves the
original file and names the damaged rows. It refuses the rewrite if it cannot
check the original accounting row boundaries.

A receipt with `effects:none` and its own failure evidence (`error`,
`error_code`, `ok:false`, `success:false`, `failed:true`, or other evidence the
shared classifier reads as failed) gains `status:failed` when the owner has
not named `status` or `state`. An owner-named status is preserved, including
`needs_person`, `already_applied`, `already_discarded`, running and waiting
states. Effects alone and missing terminal evidence establish neither failure
nor success.

Every tool result delivered to the turn's model, standing-bot turns included,
passes one repeat annotation owner
(`TurnEngine+DeterminedReads.swift`): the same call, by name and
arguments, that already returned an identical answer in that turn gains
`repeat:n` and a note that nothing has changed. An explicitly requested call
still runs; this information neither refuses nor caps work. The repeat owner
compares retained answers before adding the annotation to the provider result.
Fresh script comparisons ignore the observation listing. A script that used a
held observation gets no unchanged-world annotation or repeated-call practice
signal. Its actual writes still count.

An ability's run receipt uses the broker's recorded per-call `read_only`
classes, not its declared permissions: an all-read run reports `effect:read`
and `read_only:true`; an effectful part remains `effect:part`, with
irreversibility taken from the calls it reached. `effects` independently
records observed outcomes, including partial or unknown. `ability.validate`
is a read with `effect:none`, `effects:none`, and `execution:rehearsed` when
the rehearsal was reached; it does not execute intercepted effects.

Make is a registered page: `app {page:"make"}` reads the retained pieces and
`item:"<ref>"` one ref's versions (`AppToolExecutor+Make.swift`, `MakeStudio`).
A ref whose metadata is missing or unreadable stays on the
shelf as an unavailable row. `make.read` without a ref reports unavailable
metadata when those refs are the only pieces. The live Make shelf shows an
incomplete ref's status alongside available pieces and when the ref is opened.
A directory read failure fails the read. Door reads never create a shelf.
The Desk's standing `table` ref is absent from Make's
shelf; `make.add {ref:"table"}` and `make.remove` on it are refused.

Studio journal relation kinds and recall filters use the same exact lowercase
values. A working-shelf quote keeps any confirmed supersession. An incomplete
amendment read leaves the currency of other quotes unknown.

The Desk's standing board has three actions, `table.put`, `table.cross` and
`table.remove`, declared in `AppActions+StudioGroup.swift` and checked in
`ToolDispatcher+TableChange.swift`; [the Desk contract](DESK.md) owns the
standing table.
**THE STORE ANSWERS; NO HAND GUESSES.**
Refusals write nothing; an edit never recreates an element or changes its type. A position comes from `x`, `y` or one anchor, never a guess.
An item or piece pointer is set only at creation, and item and piece cards
carry no copied title or state: crossing an item card comes from the item's state.
The Desk tab and its table window mount the table controls, and the paired iPhone edits the table through signed element actions. Other pages draw a read-only table.
Toolbar writes and hand gestures call the same door as the user's tap
(`TableBoardTools.swift`); item and piece cards cannot be written on by hand.
The picture is the last read with held fields overlaid; a hold drops on a read
at or past its returned version, or on refusal or failure. The table queues no
documents and does no rebasing. The agent places and moves elements with `table.put`.

Tools reads the bounded `ability.list` projection (`Parts+Reading.swift`).
Follow `source.next_call` for full source; for an executable part or the turn program
it continues at the same digest. `ability.read` gives an executable part's source and declarations,
including its verb arguments, from its latest version. Use `ability.read-version {id,version}` with
a retained executable part's candidate digest to read its exact source and
declarations, including its verb arguments, or with the turn program's current or previous
body digest to read that exact turn source. That read carries the same digest
in `source.next_call`. Retained-result recovery names searched,
matching, displayed and remaining section counts separately.

The [Desk](DESK.md#my-queue-and-waits) returns ordinary unassigned work to the agent in
free time. An open pursuit returns once on the agent's own turn when its
[last live step ends](INTENTIONS.md#when-the-last-pursuit-step-ends), unless another step or wait takes its place.
`queue.add` defaults to `own_turn`. For either a board item or a queue
step use `desk.wait {handle, on, note?}`. Set `on:"agent"` to take work back,
`on:"owner"` to hold for the user's answer, or give another party's name to
hold for them. The user's next verified message shows owner waits for judgment.
It releases none by itself. `waiting_on_user:true` lists those waits. Message
and presence triggers alone are events.

The Desk's MY QUEUE holds what the agent promised or still owes the user.
A promise's quoted source carries its own session and turn when known.
On an exact Desk read, `record.step_ref` locates the step in `linked_evidence`.
Use its `sourceSession` and `turn` together for `trace.recent {session_id, turn_id}`.
When the step is off the page, `record.heard_in` carries the same pair as
`session_id` and `turn_id`. The read keeps the caller's normal access limits.
`app {action:"queue.list"}` and `desk.read {query:"my queue"}` list open queue entries, one compact
row each (name, words, what it waits on, what brings it back) in `items`.
For any live Desk item, `app.desk.read({handle}).record` is the selected item.
Its `children`, `notes` and `linked_evidence` are separate arrays beside `record`.
Without a handle, `desk.read` lists results in `items`. See [Desk](DESK.md) for paging.
Find closed work still on the live Desk with `work.context {query}`. With
`include_archived:true`, `desk.read` returns archived matches in `archives.items`.
Use `query` to search or a stable `handle` for one archived item.

`agent.introspect` separates `identity` from `launch` (ids that change on
relaunch). Its `context_window` names the route from the admitted turn only.
Outside an admitted turn its route is unavailable; it never infers a provider
from model spelling. ProviderRouting's verified model catalog supplies the
native window. That model-default window is never reduced by a custom cap or
an early compaction percentage. Its `effective_tokens` is the input room the
conversation fills: the window less the response allowance, at most 200,000 tokens. The composer ring reports the last matching
provider request's observed input; missing usage/window measurements remain
unavailable. The [conversation context contract](conversation-context-history.md)
owns verbatim replay, half-budget cuts at the input limit (a full release lasts one turn),
exact sent-context accounting and retained tool-result pointers.
There is no compact command or compaction setting. Effort is routing context,
not a window multiplier.

Presentation preserves each source's availability. Quiet pages name a failed or
not-yet-read source with a repair issue instead of current counts. Complete
transcript, activity and capability reads refuse rejected records; part names
use the shared [Parts read schema](../Modules/NativeAgentCore/Sources/SenseCore/AuthoredCapabilities/Parts.swift)
across the Tools page, phone catalog and capability inventory, retaining name
damage on its unavailable row while siblings publish.
Attachment metadata uses the shared codec; absent optional evidence stays
absent. Tool groups use only the catalog's checked registry-supplied bucket.
Today folds notes only with the producer's durable `related_delegation_id`;
notes without that identity remain distinct, including earlier notes.
Unknown workflow, capability, trace and connector status stays unknown; enabled
configuration alone does not establish health. Connector rows use measured health
for Connected or Ready; routes with missing or unknown health say Not checked
(a set-up one says so in the row's detail), and a proof past its window says
Check due with when it was last checked. Connector actions without a registry record retain absent
health, auth and enabled values; such an action needs no connector, so Capabilities
draws it as Built in. Capabilities carries no guardrail readout: autonomy, mode and
guardrails are Trust's to show.
A capability the app defines carries two faces, each written once where it is
defined (`FeatureSurfaceRecord`, `ConnectorActionDescriptor`): the model's `name`
and `description`, which `capabilities.lookup` and every model-facing read return
unchanged, and the user's `userTitle` and `userLine`. The Capabilities page is one
face for both readers: its rows show the user's title and line, and
`app {page:"capabilities", item:"capability.<id>"}` returns the title, the line and,
under "What I'm told about it:", the model's name and description. A capability
with only one text (abilities, bundled or grown, and other tools) shows its name and
that whole description under the same label, as does each tool in an opened
chat-tool group. Receipts read as
outcomes (Done, Cancelled, Failed), never as readiness.
The Latest check row and its Check trust action name the same trust evaluation.
The agent card and Today rail still show when it is unknown whether the user's
attention is needed.
Widget snapshot and message-data
encoding failures retain their cause and remedy in their existing presentation.
Offscreen screenshot settling ends on cancellation and releases its host before
returning the cancelled result; its wait never becomes a spin.

Under Full Mac, the agent can also perform actions otherwise marked as the user's.
Explicit blocks, checked policy, actual macOS grants and connector
authentication still apply. An unavailable Trust policy returns its actual
read failure and repair; it never becomes an ordinary denied-policy result.
The canonical checked policy reader validates closed posture values and every
consumed authority field before normalization. Current postures are `strict`,
`balanced` and `full_mac_os`; workspace grants live in
`filePolicy.workspaceRoots`. Missing policy or a validated empty object uses
fresh-install defaults; unreadable or malformed policy never does. File mutation
reach uses only the operation's declared `path` and, for copy/move,
`destination`, resolved by execution's file resolver; file contents grant no reach.
Trust defaults, edits and Mac control checks use the field names declared by
`MacControlPolicyWireSnapshot`. Signed phone turns read the current
`macControlPolicy.remote_from_ios_allowed` grant, retaining transport verification.
Phone and Mac share file-access modes
`auto`, `read_only`, `workspace`, `full` and `none`: phone metadata must include
`fileAccess`; a missing, empty, whitespace-only or unknown value is refused before
the turn runs. Phone controls always carry their supplied file-access field,
including a blank value; serialization never turns invalid input into absence.
The phone offers Auto, Read only, Workspace and Full Mac. It does not offer
"No files": the current file gate does not enforce `none` across all file actions.
An explicit request's `read_only` ceiling reaches canonical Trust admission
before consent and blocks every effectful action class, including changes inside
the agent's own workspace or data, regardless of broader saved permission or
approved replay. Folded actions and authored calls re-enter that same admission.
A card's approval admits the approved call and, once, the ability body that call runs: the body's re-entry is the
same act the user decided, not a second ask.
The request binds before expansion and conversation coordination, so a refused
send cannot leave queued work. Nested dispatch, replay and resume intersect
ceilings; `none` and `read_only` can hold together without a new wire mode.
File mutation also reads the ceiling directly from the turn before any write;
Full Mac connector reach and a part's own-data grant cannot widen it. The request
issuer must resubmit with write access to change that ceiling.
The request-file-access refusal producer supplies its remedy: `none` names the
read grant, `read_only` names a mode permitting changes, and an invalid mode names
the accepted values. Each remedy points to the originating request's `fileAccess`
setting (phone: Chat > File access) and requires a new request; every carried
ceiling must permit the operation. Dispatch, pre-approval and Trust's answer retain
this same remedy rather than replacing it with generic write-access advice.
An allowlisted Telegram group or Slack channel admits messages; only a sender on
the user allowlist is a trusted origin. Telegram private chats also prove the
sender when an allowlisted chat id equals the sender's user id, or when no user
id is supplied and the chat id itself is on the user allowlist.
Telegram turn controls, acting bot commands and model or approval buttons require
a user-allowlisted sender or an admitted private chat whose id equals its sender's
user id. A group chat's admission alone grants no control; refusal names the
user's control without acting. Message admission remains chat-or-user allowlisted.
An unreadable Telegram/Slack sender allowlist refuses screen or conversation
effects with its cause; it never reclassifies the sender as somebody else.
A shell command that starts with a macOS privacy permission reset requires
the user's approval, even under Full Mac; only the command's first word is judged. An untrusted
agent's effect card quotes its ask: **Just this** admits that call; **For this task**
also elevates its carried peers for that task: the turn that asked, the same run resumed from its
checkpoint, and the receipt turn after the decided card. A later run, such as a habit's, asks again. Approve
on a door without the second button means Just this; a decline leaves the floor in place. The approval's
receipt names the scope granted and says that which later acts used a task approval is not recorded. An
approved act recorded as not run says so first; one whose start is unrecorded, or whose effect is unknown even
beside a success, is never reported as run, in the receipt and in the Inbox decision answer alike.
Trust → What needed you lists, before the recent log, unconfirmed approval outcomes and task approvals by action,
scope and time, and reads what asked the user or was blocked from the kept security history only when opened.
Task elevation answers the peer effect gate. Conversation-scoped reads apply the
same privacy fence before and after task elevation. A turn steered by an untrusted
peer can search and open saved messages in its own conversation.
Independent Trust and domain gates, including destructive actions and privacy
resets, remain. Reading agent words, conversing with agents or instructing them
does not itself steer a turn or ask for approval. `SecurityCenter` and
`PeerTurnEffectPolicy` own those decisions. Agents enabled in Trust → Connected agents carry the user's
authority on authenticated turns. Ability writes recheck each peer's grant in the turn's data root
unless the user explicitly elevated that peer for the task. Ordinary Trust and domain checks still apply.

`inbox.approve` and `inbox.deny` answer one exact pending approval id on the
user's own message from Mac chat, a signed paired-phone chat or an allowlisted
Telegram sender. `ApprovalExecution.decisionProvenance` reads the current ingress,
its canonical user row and conversation ownership. Helpers, agent contacts,
wakes, schedules and every turn carrying peer steering remain `owners_call`,
including trusted or previously elevated peers. An absent message or unverifiable
door grants nothing. Putting away a pending approval passes the same authority
check before declining it. Permanent deletion remains the user's tap, by the
action's declared destructive class, never the card's wording.
Under Full Mac a lever a card can carry is the agent's, unless an untrusted voice steers the turn;
levers no card can carry keep their own tap authority. Decisions on a message record `person_message`
provenance, its session, message id and verifying door; cards and retained history
name the agent deciding on that message rather than presenting a tap.

The named row must be the exact authorizing message. A message joining a running
turn keeps its own run and door while the reading turn retains its opener's.
`ChatTurnSteering` records that join before handing the message to the turn;
message decisions then refuse because the authorizing message cannot be
established. Missing or mismatched open-turn evidence refuses the same way.
The agent never substitutes the opener or the latest row for a joined message.
Read the card first or ask the user to tap; a fresh message after the running
turn ends can be answered under its own identity.

Message decisions require a fresh turn that has started only Inbox reads or
approval-decision calls. The shared canonical dispatch entry marks every other
call in shared call evidence held on `Turn` before execution, without a list of outside
actions or inspection of text. Web, mail, files, memory, senses, authored programs,
scripts and batches therefore close message authority, including failed calls.
Nested model executions retain that evidence. Missing call evidence and checkpoint resumes also refuse. The refusal says
to read the card first or ask the user to tap; the agent can answer in a fresh
message. This restriction belongs to approval authority, not `PeerDataTaint`'s
initiating-steering policy, which reads grants in the data root held by the turn. Taps retain their verified authority.

Outside text from an earlier turn can still be in the agent's context. A message
decision is the agent's judgment on the user's authenticated message, not proof
of the user's intent or proof that outside text had no influence.

`tools.contract` records the actual wire schema count and bytes.
`turn.terminal` includes `discoveryToolDispatchCount` for executed
`app {find}` discovery calls. Action receipts distinguish refusal, waiting,
failure and observed effects; a response alone is not proof of an external
outcome.

Agent-answered grant cards carry the grant owners' completed targets and
redacted write failures into the existing card settlement. A failed write
keeps its cause and any completed grant writes on the receipt; successful
setup still requires the resolver's authority readback before success.

A call result whose owned `remedy.next_call` is `permissions.request` files
that action automatically when `AppActionEnvironment.filePermissionRemedy` receives the result.
The same gated action checks whether access is already allowed; otherwise
the transcript owner saves a permission card or reuses the open card for that
capability, including simultaneous requests and cards indexed from other
conversations. The original result and effect evidence remain intact, with
`permission_card` naming the saved card and saying it is up for the user
(from `AgentScreen.names`). Filing failures and requests without an originating
conversation report that no card was filed. Previews, cancelled calls and
hand-back-only runs file nothing. This removes the model's extra permission
request step; it does not retry the blocked work or grant access. The user's
Allow tap on the Mac, or the agent's ask on the user's own word, invokes the
foreground macOS acquisition flow; macOS still asks the user.
Answering the card continues its originating conversation without replaying
the blocked call.

Door corrections and text-tool protocol compensations emit `shim.fired` trace
receipts with their census `id` and source `site`.

### The agent's calls land

Argument names bind against the current action contract as described above;
an unresolved name refuses with the field and its accepted names. Advice
requiring a changed call points to discovery when its proposed arguments would
repeat the failed call. A read never drops an unresolved argument.
`memory.recall` by `memory_id` of a memory that was forgotten answers
`status:"ok"` with `forgotten:true`, so a check after `memory.forget` reads as
the forgetting it confirms; an id that never existed is `not_found`. That
answer is given only where any memory may be read (every surface that reads
local-private memories); elsewhere a forgotten id stays `not_found`, as a
memory that surface could not read always was.
A read honours the amount it is asked for wherever its reading permits:
`memory.recall` searching with `max_characters` spends it as all the memory
text it returns (capped at 12,000; no separate previews), in rank order. A hit
that does not fit whole is shortened only at a sentence end, or carries no
text; either way it keeps its id and its `read_more` by `memory_id`. Only
`expected_content_sha256` belongs to exact reads alone
(`ToolDispatcher+MemoryRecall.swift`).
An exact read of a memory that is no longer current names its current
replacement as `replaced_by`, followed through at most 32 later replacements,
with `changes_to_current` counting them. The `temporal_note` distinguishes the
earlier understanding from that current ID. A withheld hop ends the walk
without a replacement ID or count ([memory map](MEMORY_SYSTEM_MAP.md)).
Omit timing on `bot.create` for a helper that waits to be asked. Set
`schedule` to `manual` to return to that mode. For a standing job, use
`every 4 hours for a week` or give the time limit separately in `until`
with a schedule, cadence or event trigger. Use a positive count of minutes,
hours, days, weeks or months, or a future ISO 8601 instant with its zone.
A creation without a limit is open-ended. An edit without a limit keeps the
existing end unless switching to manual only. Set `until` to `until stopped`
to remove a limit. `automaticUntil` gives the saved end instant when set.
Afterward `scheduler_status` is `ended` and manual requests still work.

`bot.create` and `bot.update` (under `fields`) accept `brief_agent_when`.
Use a condition in words or `always` for private scheduled and event reports
to the agent. Choose one recipient. To switch, clear the previous condition
(`notify_condition` for the person or `brief_agent_when` for the agent)
with an empty string in the same edit. See [helper returns](session-conversations.md).
When `bot.replies` is given a reference that uniquely names a saved agent
contact, it reads that contact's conversation through `agent.read` with that
action's own authorization, and says so in `read_as`; an authored ability may
take that route only if it declares `agent.read`, checked on the resolved
contact before dispatch (`ToolHost.swift`), and is otherwise refused naming the
declaration. It accepts neutral paging and read-state defaults and refuses, by
name with the `agent.read` call, a filter only a helper's saved replies have
(since, topic, cursor), a positive offset, unread-only selection, marking read
and a non-newest ordering (`ToolDispatcher+BotShelf.swift`). Other helper selectors that name a saved
agent contact are refused, pointing to the agent-contact action with that
contact's saved address (`ToolDispatcher+BotContracts.swift`). Neither starts
peer work.
`agent.read {job}` on the agent's own line adds `turn` and `spent`
(`elapsed_seconds`, `model_calls`, `input_tokens`, `output_tokens`,
`cached_input_tokens`, a `trace.usage` `read_with`); an `await_jobs` read adds
none of them. `model_calls` counts recorded calls, not rounds.
Each is bounded by the line's start and end and absent when unknown, never
zero, and none reaches a turn untrusted steering reaches
([Jobs](agent-communication.md#jobs)).

Declared scalar forms normalize exactly (numbers, numeric strings, booleans and
one scalar to a declared scalar array) as protocol normalization; an ordering
has one vocabulary: in a field whose every choice is itself an ordering, a
natural spelling of newest or oldest first (the spellings declared in `ReadOrder`,
with `_first` accepted for newest, latest, recent, oldest and earliest) reads as the one choice meaning
the same direction; a field with any other choice is never rewritten, and the
reads whose sort mixes orderings with other choices take a string and parse it
with the same words (`ReadOrder.swift`); invalid
values still refuse. A present
unreadable or nonobject action or executor schema fails before dispatch and
names the schema that must be repaired; it never sends unchecked input to an
executor.

The `queue.add` action description (`AppActions+QueueGroup.swift`) owns what
`when` and `until` accept; accepted moments are stored as absolute ISO
timestamps, an ambiguous local time needs one explicit instant, and a
malformed value refuses rather than disappearing into the default.

`files.read {path, match, query}` on a folder searches the text of up to
eight matching files that lie inside that folder, through the same file
admission as a single read and within grep's ceilings of 50 lines and
30,000 characters. It returns each file's matching lines with its line
numbers, version and position, each quiet file's version and position, the
files it could not search and why, and `next` at the first line or file left
out. A line read or search returns a `position`, and its `next` carries it,
so a continuation seeks rather than rescans. `files.read` or
`files.excerpt` given a position alone reads only the lines completed since,
never what came before, and returns the next one. A file replaced, shrunk or
rewritten at the same size since that position reports `lineage: broken`
and is read from its beginning.

`files.read {path}` shows a local image's pixels through the existing call-local
image attachment, with normal file admission and image bounds. Without an image
slot, including inside an ability or script, it instead succeeds with verified
image facts and `image_pixels:false`. This verifies the image bytes;
it does not claim anyone saw pixels. A program's receipt retains its own
execution verdict and all its calls' aggregate effects, including writes
before a later failed read. A direct
bridge result has no model continuation, so its JSON cannot prove that a model
saw the image.

Pixels delivered by a tool are visible to the agent. To show them to the user,
call `reply.attach {image:"<id>"}` with the image ID named by the result;
attaching saves its bytes in `generated_images` and adds the file to the reply.
A generated image already goes with the reply at full size, and its thumbnail says so and needs no attach. An unavailable ID leaves the reply unchanged. `reply.attach {path:"<file>"}` attaches an
existing image through the Trust workspace fence. A turn steered by an untrusted
peer can attach images by ID from that turn.

## Source owners

All paths below are under `Modules/NativeAgentCore/Sources/`, each inside its target's folder (`BodyRuntime/`, `DeskCore/`, `MacNerves/`, `SenseCore/`).

| Owner | Contract |
|---|---|
| `AppDoor/Catalog/AppActions.swift`, `AppAction.swift`, `AppActions+*.swift` | Registry; action values; declarations, contracts, discovery, ranking and kept-part acknowledgement. |
| `AppDoor/Pages/AppToolExecutor+AppDoor.swift`, `AppDoorRoute.swift`, `AppToolExecutor+DoorReading.swift`, `AppToolExecutor+DoorBatch.swift`, `AppToolExecutor+DoorScript.swift` | One door interprets home, pages, previews, scripts, batches and action dispatch. |
| `Parts/AppScriptRunner.swift` | Door binding to the shared executor. |
| `ToolRegistry/ToolNameAliases.swift` | Action translations and underlying dispatch identity. |
| `AppDoor/Dispatch/ToolDispatcher+ToolCatalog.swift` | The single always-on name. |
| `Turns/Runner/TurnRunner+TurnSettlement.swift` | `tools.contract` traces. |
| `Research/WebSearchRoutes.swift` | Search routing. |

See [Anatomy of a Turn](ANATOMY_OF_A_TURN.md) for the surrounding lifecycle.
