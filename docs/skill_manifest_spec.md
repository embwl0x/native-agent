# NativeAgent ability manifest

How the agent declares, keeps and calls a part, what reach a part has, and how notebooks, wakes and faces join it to the body.

## The one form

`AbilityStore.File` is the stored form of an `ability`, a `sense` and the `turn`. A JavaScript body (at most 512 KiB) stands
after a `/* NativeAgent ability` header holding a JSON object, closed by `*/` on its own line; Markdown uses
`<!-- NativeAgent ability` and `-->`. The header names `id`, `kind` and `version` and must have a `reach` object.

| Declaration | Meaning |
|---|---|
| `reach` | `capabilities`, `readPaths`, `hosts` and `apps`, each an array of strings. `PartReachGrant` checks the names; the owner of each primitive checks the actual target. |
| `wake` | Names of the part's [wake signals](#wake-signals). |
| `face` | Optional `page`, `action` and `projection`. A projection enables `face(input)`; an active ability with one can claim an unreserved page ID of its own, and an existing page places the part there. |
| `answers` | Verbs of the part's own, each with `description`, `class` (`read`, `write`, `send` or `destructive`) and an object `args` schema; optional `returns`, `irreversible`, `screen`, `summary`, `warn`. `returns` is the verb's answer: `{field: "str", "int", "num", "bool", "any" or a kind such as "reminder"}`, `?` after a field that may be missing, a one-row list for a list; the part's fixtures are checked against it when it is saved. An argument that is a thing declares `thing: "<kind>"` and takes the thing or its id. The handler gets `{verb, ...args}`. A `read` verb may make no effectful call and write no keyed notebook entry. Not together with `face.action`. An empty entry for one of the body's own verbs makes the ability [a hand](HABITS.md#a-hand). |
| `resident` | Keeps the ability's JavaScript and held resources alive between successful runs. |
| `learned`, `choices` | Declared JSON. In a hand, `learned.lessons` are the memory ids it carries and `learned.failure` the failure it is about. Run and trial evidence comes from the store, never from here. |

`Parts` owns `ability.save`, `ability.validate`, `ability.enable` and `ability.restore`, over `OwnedProgramStore`. A new part
needs an ID, a description and code; in a revision, what is left out is inherited. Literal `app` calls are found in the source;
indirect ones are declared in `actions`, and every live call is checked again. A save may not lower the effect class of a shipped
verb or drop its irreversibility.

**What becomes the working version.** Under Full Mac, or when the user saves it, a save keeps its version at once; below that, the
agent's save waits as a draft. Whoever makes a version the working one passes the same admission: a version that carries fixtures
must have a rehearsal of that exact version. If one does not hold, nothing changes hands and the receipt gives the first difference.
Proof, digest and the shapes of what it depends on are checked again at each run. Trust itself is
[the door's](ONE_DOOR.md#authority-and-receipts).

### Repairing callers

`app {page:"tools",item:"repairs:"}` lists broken static calls and answer reads in current JavaScript abilities.
Append an action name, optionally followed by `:field`, to read all matching uses with their statement, line and
version. The update notice and Tools census use the same findings. The census also checks retained slots and admission.
The census gives each part's fields directly, with `pending_version` on proposed rows, `call_fit` when checked
and `unavailable` for problems with a previous version. Computed arguments and unavailable contracts are checked at call time.

`ability.save {why,repairs:[{id,version,edits}]}` checks each chosen version against the source an ordinary save
would revise, including a waiting draft. Each edit list goes through that save with its own outcome and Trust checks.
A stale selection reopens independently. A revision keeps `why` in the sealed manifest, including a single ordinary save.
`saved` can mean a draft. `read_back` identifies the retained digest that supplied the changed lines. `remaining` shows
problems in the selection and any different active code. The link to `ability.read-version` returns that reason and
`ran` only with evidence for that version, from confirmed runs or a successful live face return for a reasoned revision.
A face return proves computation alone. If recording it fails, the page still receives the result and the failure is logged separately.
Reading the result never repeats a call.

### Live trials

With trusted steering and origin, `ability.save` tries up to 24 recent runs per changed entry, including
`weigh` and `chooseHour`. Ability history starts at first save. Only recorded wakes skip schema checks.
The helper gets original inputs and recorded answers in order. A new request ends that case. Up to three
differences in exact returns, writes or sends appear, the rest through `result.page`. Short runs report progress.
Without usable runs the receipt stays silent. Comparison never acts, calls a model, changes admission or counts as live use.

On real use, even without a trial, versions can also be compared.
`ability.read` groups retained calls by ability, public verb and input digest under compatible contracts.
The digest uses the bytes checked against the program limit and sent to the helper, including any wake.
The latest path for each match carries `same_input` with previous and current counts. The call path, including line,
status and effects, can change. The operation keys here are short path digests. The night gives one such comparison
after a previous stop, with all matches from that window in `mind.night` under `same_input`. The cause is unknown.
An explicit return status of `completed` counts like `ok` when the run, effects and calls confirm success.

A version saved with `trial:true` is judged from its live runs against the kept version's.

- Overall, only confirmed completions and faults (`error` or `cut`) enter the rate. Refusals stand apart.
  A trial needs a completion rate whose lower bound beats the previous rate. For abilities it must also clear
  the share of previous runs without a fault on matching inputs, weighted by the trial's mix of inputs.
  Only confirmed completions count in the trial's favor. Removing a refusal alone can never decide it.
  A rise in surprises or round cost, or a heal away from the trial, takes precedence and recommends setting it aside. `mind.night` gives a verdict once; it is given again only when its
  grounds change. `missing` says what evidence would decide it.
- Effort compares completed runs on the same input, with at least four measured turns for each version
  (`PartTrial`). `fewer_rounds` needs a lower mean and a share of cheaper turns whose lower bound beats the kept version's upper one.
  Each tool round counts once per input per turn. Old version totals belong to an input only when the entire
  version ran that input. Fewer rounds alone never close a trial.
- Corrections and repeated calls belong to the version on the dispatch receipt. What cannot be told apart stays unattributed.
- A trial set aside goes back to the version `ability.read` names, while it is still held; one that is still a draft is discarded.

### Save refusals

A refusal can carry `correct_arguments`: apply its header fields to the original save and keep the rest of it. A first save may hold a
`<keep_your_code>` slot for the source.

### Tape fixtures

Fixtures have `input` and `expected`, with optional calls and answers: up to 16 cases in 256 KiB. Left out they are inherited; an empty
array clears them. Only recorded practice supplies tape. A tape rehearsal intercepts the calls and must use every recorded one in
order; it proves the calls, not the returned value or another input. A version with tape waits until it has replayed, Full Mac or not.

## Execution and ownership

The app action `authored.<id>` serves a part through the [one door](ONE_DOOR.md), unless it has a `face.action` or `answers` verbs of its
own. Its version and input are frozen for the run. In JavaScript `app.<verb>(args)` and `app({action,args})` enter the same gates.
`ToolHost` checks declared dependencies and `ToolPrimitiveBroker` the actual app, path, network destination or process.

`OwnedProgramRunner` keeps a run's journal. `ability.resume` claims the exact checkpoint, checks admission again and rebuilds earlier
calls from the journal, notebook reads included; a preview reads it without claiming it. The [Stop law](STOP.md) owns cancellation.

An ability that returns `{again: <input>}` after a write with unknown or partial effects hands back before it runs again, with the
effects that are uncertain and how to settle them.

#### Preview read decisions

A preview may perform a read its action's preview policy allows. A call held in preview says so, and a refusal before dispatch stays a
refusal.

### Secret insertion and redaction

`{{secret:<name>}}` is replaced only at authorized sinks, after the declared `secret:<name>` grant, the `Keyring` entry's own destinations
and the resolved address have been checked. A Unix socket needs `network` and an exact declared path outside the data root. Inserted
values are scrubbed from what comes back in literal, percent-encoded, JSON-escaped and base64 forms. Two limits remain: a stream can
show up to three leading bytes of a value before the match, and the granted destination can change a value beyond recognition.

### Fetch and streams

`host.fetch` takes `url`, optional `method` and `headers`, and at most one of `body` (text or JSON), `body_base64` and `multipart` (1 to 32
parts; only `text` parts take secrets).

- `read:true` is the ability's word that the call only asks, whatever its method, so a verb declared `read` may make it.
- `keep:{<name>:<path>}` moves a value of the reply into the keyring as `secret:<name>`, granted exactly where the secrets the request
  carried may go. The reply shows `[secret:<name>]` and lists `kept`; a path with no text lists `not_kept` and gives `body_shape`.
  `set-cookie.<name>` keeps a cookie. It never replaces a secret the user granted and leaves with the one it came from. Its receipt
  records no reply body.
- A body is at most 4 MiB. `response_encoding:"base64"` returns `body_base64`; a larger reply fails.
- After Stop, a fetch already sent runs to its own end and settles, while the caller is free.

| Call | Contract |
|---|---|
| `host.fetch.sse.open({url,method?,headers?,body?,timeout_ms?})` | `{id,status,headers}` of a live event stream, or a bounded ordinary reply. Always counts as an external send. |
| `host.fetch.sse.next({id,timeout_ms?})`, `host.fetch.sse.close({id})` | One `{done:false,event,id,retry_ms,data}` or `{done:true,reason}`. Up to four streams, 256 KiB an event, 16 MiB in all. Never reconnects by itself. |
| `host.network.websocket.open({url,headers?,subprotocols?,timeout_ms?})` | `{id}` of a `ws` or `wss` connection; `wss` needs TLS 1.2. |
| `host.network.websocket.send({id,text\|base64})`, `.receive({id,timeout_ms?})`, `.close({id,code?,reason?})` | One message of up to 1 MiB, or the end. |

No redirects are followed. Other hosts must resolve to public addresses only, and loopback names to loopback only. A run has at most eight
connections. `timeout_ms` is 50 to 60,000: 15 seconds by default for opens and SSE `next`, 10 for WebSocket `receive`; expiry closes the
handle, and so does the end of the run. What was read names its source in the run's
[`whose`](ONE_DOOR.md#whose-words-an-answer-holds), and an ability that knows better puts its own `whose` in its answer.

### Thinking

`host.model.call` needs the `model` capability and thinks on the turn's chosen model, without persona, conversation or memory. It takes
`purpose` and `prompt` or `messages`; `schema` makes the answer checked JSON. Content is text or `{text}` and `{image}` parts, an image being
the id of a picture this turn was shown; it then goes there instead of to the agent. `effort` can only ask for less thinking than the
turn's own, and not with `tools` or `surface`.

`host.model.call({purpose, sets_off: {steps: [{step, does}], window, image?}})` asks what each step sets off: `nothing`, `sends`, `buys`,
`deletes`, `signs_in` or `cannot_tell`. It is the question a [press on a page](ONE_DOOR.md#a-press-on-a-page) is judged by
(`SetsOffJudge.swift`).

### Accessibility query

`host.ax.query({bundle_id,window?,roles?,attributes?,max_depth?,max_nodes?,max_text_chars?})` (`MacAXQuery`) reads one window of a granted
app: the first, or the one `window.index` or `window.title_contains` names. Attributes are `role`, `subrole`, `title`, `description`, `value`,
`placeholder`, `help`, `enabled`, `focused`, `selected`, `frame`, `identifier` and window-relative `path`. Defaults are depth 6, 100 nodes and
256 characters a field (at most 12, 200 and 512), within two seconds and 64 KiB. A watch on the exact window and region gives reach for the
same run, with its masks.

Password managers are refused (`sensitive_app_blocked`, the list Activity Capture leaves out). Where secure input, protected content or a
cut walk prevents a safe read it is `withheld` with no text; no process or no Accessibility grant is `unavailable`.

### Calling a part and projecting its face

`part.call(id, input)` returns `{ok:true,value}` or `{ok:false,error:{code,message}}`; the caller declares `authored.<id>`. `Parts.call` is the
same boundary for Swift, which may narrow the part's reach and commits any decision in its own transaction.

`Parts.face` computes a `PartFace` from frozen, redacted input, without host effects or direct notebook access. `PartFaces` gathers the readings and the
part's notebook, checks the packet and publishes it; the Face draws it in
the one renderer's vocabulary. A row's action is a typed door call, whose own owner keeps the
authority.

### Part notebook

Keyed values live in `senses/<id>/state.json`, reached as `host.state` in an ability and `sense.state` in a sense: at most 256 keys, 256 KiB a
value, 2 MiB in all. A preview or rehearsal writes to scratch.

Only abilities can omit the key in `get()` and `set(value)`. These address `part`,
the page input object. A null or absent packet starts empty. A different shape fails
with `bad_notebook`. Reserve `notebook` in that object. When other keys exist they
replace that field. For example, `host.state.set({title:"Trips"})` supplies `input.title`
and `host.state.set("city","Paris")` supplies `input.notebook.city`. Senses require keys.

| Operation | Result |
|---|---|
| `get(key)` | Saved JSON, or null when absent or expired |
| `set(key,value,options?)`, `delete(key)` | Null. `ttl_seconds` is 1 to 31,536,000; left out, the entry does not expire |
| `list(prefix?)` | Keys with size, revision and dates, `total_bytes` and `limit_bytes` |
| `cas(key,expected,value,options?)` | Compares and writes under one lock; `swapped` and the revision |

Credential references and recognized secrets are refused.

A pane the user keeps becomes a part whose `face.page` is its own id. Its `part` holds the pane's packet, or for a coded face
`{controls, reads, keys, title}`. While its page is on screen `LiveFaces` reads those reads under the app's own read authority and hands the
face `input.reads` and `input.now`; a failed read keeps its last good value, marked `stale`.

### Wake signals

The names are `schedule:<cron>`, `file.changed:<path>`, `app.installed`, `turn.ended`, `message.arrived:slack`, `message.arrived:telegram`,
`held`, `resumed`, `person.away`, `person.here`, `network.down`, `network.up`, `chrome.tab_taken`, `table.changed`, `make.changed`,
`body.changed` and `body.changed:<joint>` (see [Mac body joints](SENSES.md#body-joints) for names and somatic wake conditions). `PartWakeCoordinator` matches source events to
them; the run receives `input.wake` with `signal`, `at` and the payload.

- **Another app's installation** reaches `app.installed` subscribers once per bundle and version. The narrower subscription
  `app.installed:scriptable` used by `notice` matches only a true `scriptable` field. Both receive the same `app.installed`
  signal, once even when a part subscribes both ways.
- **A schedule** is read by the clock before the part is kept, and refused if the clock cannot keep it. `next_wakes` names the next time;
  `not_on_clock` one that did not attach. Each occurrence is claimed once before it runs and stays [owed](INTENTIONS.md#the-one-clock) until
  then. A schedule or file watch that does not attach [reads as wrong](EXPERIENCE.md#a-fault-is-read) on its part.
- **A message** wakes once, when it has been admitted and before its turn runs. The payload has `session_id`, `message_id`, the channel, the
  sender (`user_id`), the words (`agent` names whose, when they are forwarded), and the `turn_id` that answers it.
- **`{needs_me: question}`** from any wake of a part, a schedule included, asks the agent for judgment: one owed `body` happening a delivery,
  with the run's provenance. It grants no authority. A successful wake that asks nothing is quiet.
- The same change of presence, network or tab can also reach [the agent's attention](SUBCONSCIOUS.md#attention) as a happening; the wake only
  runs the part. Body joints come from the [organism's readings](ORGANISM.md).

#### Unasked wake evidence

A claimed wake settles once as what it was: ran, partial, refused, interrupted or failed. One the app closed on is interrupted at the next
start and never run again for proof. `ability.read` and Capabilities show `unasked_wakes` within the
[experience detail horizon](runtime-storage-limits.md#experience-details).

## The turn program

`TurnProgram` serves the held `Turn` with `step(state,event)`, which returns `{state,do:[effects]}`. The stem owns event delivery, streaming,
call execution and settlement. Events include `message`, `model`, `result`, `observation`, `resumed` and `provider_failure`; effects include
`model.call`, `app`, `reply.stream`, `reply.end`, `after` and `notebook`, each bound to the event's Ask.
`reply.stream` requires a text string. `reply.end` can be silent. Select a proposed call before requesting another model round. A step can read `turn.persona()`,
`turn.pins()`, `turn.recall()`, `turn.context()`, `turn.body()` and `turn.notebook()`, and records what it read for replay. The turn itself is
in [Anatomy of a turn](ANATOMY_OF_A_TURN.md#1-a-surface-admits-the-turn).

The helper binds one exact program on the first step. Later steps, replay and `hear` send the binding and the measured input bytes.
The helper keeps the program and kit source, call locations and successful syntax check. Each turn step starts in a fresh JavaScript
realm and releases the realm and virtual machine before answering. State travels in the input. The opening `turn.part.helper` receipt
can therefore show both `programReused` and `freshContext` as true. A helper failure or a change of program requires another binding.

- **[`result`](ANATOMY_OF_A_TURN.md#the-result-event)** gives step and nerves the call's own operations in `did`.
  The first result also carries the whole dispatch in `round`, including the body's automatic reads.
- **`model.call`** takes `effect`, optional `id`, `purpose` and `note`. The first one needs `system:{stable,dynamic}` and may name `tools`;
  `system.body_anchor` ties an opening line with `(body:<joint>)` to that joint's reading. `messages`, `stream` and `chunks` are the stem's
  and fail validation.
- **`hear(h,felt)`** is optional and runs on CPU while the model speaks, when something arrives. `h` is
  `{kind:"arrival",who,door,words,trust,steered_by}` and `felt` is `{runtime,notebook}`. `{cut:true}` keeps the streamed prose and drops the
  round's calls. A failed judgment is told to the agent and leaves the stream alone.

### The agent's own part

`abilities/turn.js` holds the app's turn, then one line, then what the agent wrote. A top-level function of the agent's replaces the app's of
that name, which it can still call as `app_<name>`. `ability.save {id:"turn"}` takes `edits` to the program as read, or `code` with all that is
the agent's; `code: ""` leaves the app's turn alone. The agent's statements always go below the line, with `let`, `const` and `class` written
as `var`, so a new version of the app's turn never clashes with them. The app's part is never edited in place.

A turn revision can name one notebook key in `measure`. Selection and notebook writes read only the turn's accounting row.
The trial records the starting and closing values. Each change names
the writing turn, program digest and trial held at selection, even after supersession. A write during another trial identifies
that interval separately. Null deletes a key. No change leaves the list empty. At launch `Parts.carryTurn` lays the agent's
part over the bundled turn, links a carried trial to its predecessor and tells the agent once.

`ability.read {id,function}` selects a function. `body:"shipped"` or `body:"own"` selects one side.
Absent definitions read as null. Turn functions include observations for revisions that changed them.
Omit `function` for paged source and trials. Ordinary abilities also accept `body:"own"` alone.

### Weigh

For a free [hour](SUBCONSCIOUS.md#the-hour), the turn's top-level `chooseHour(cares, notebook)`
returns an offered ID or `null` to leave it free, on CPU. Each care gives `id`, `about`, question IDs in
`questions`, `elapsed` seconds since last taken up, movement `magnitude` and `folded`, `hits`, `tries`, `touch` (null if absent,
zero if faded), `freshAt` (latest unseen evidence in Unix seconds or null) and `changed` (unseen question or stance).
Optional `again` names the preferred question ID. The seed prefers it when free and supplies a missing function.
Invalid choices fail. Maturation keeps the choice.
Work keeps its live care or uses the seed with `inHand` true.

`TurnWeigh` runs optional `weigh(h,felt)` without effects and reads a finite worth from it. A failed judgment leaves the happening waiting to
be weighed. When there is a [preceding judgment](SUBCONSCIOUS.md#attention), `felt.previous`
gives the happening's `id`, `at` and landed `worth`, plus `signal` and `mark` when present.
Return a number or an object with `worth`. The object can leave a small JSON `mark` for the next
weighing and name an earlier happening ID in `cites`. The record keeps the object in `said`.
On opening, `step` gets each weighed member's landed `worth` and any `mark` and checked `cites`
in `attended.happenings`. A work hour gives those fields with the original IDs and times.
The experience record resolves each weighing’s notebook by revision. It keeps the preceding judgment, summary count
and input digest so a later summary cannot enter that [comparison](#live-trials). A free choice keeps its offer and answer.
Older inline weighings read directly. Live weighing and hearing see the whole current notebook. The agent can inspect the [current values](EXPERIENCE.md#reading-the-agents-own-record) with `record.read {of:"notebook"}`. [Subconscious](SUBCONSCIOUS.md#attention) owns the readings and what worth does.

### Turn recovery

See [Turn-program failure](TURN_RESILIENCE.md#turn-program-failure) for source selection,
helper faults and replay after a concurrent edit.

## Storage and package metadata

`abilities/` holds the current, previous and next version of each source (`<id>.js`, `<id>.prev.js`, `<id>.next.js`, or Markdown), and
`abilities/state.sqlite` the run evidence, one row an ability. An installed shipped part follows an update only while it is still entirely the
shipped one; any change makes it the agent's own, which updates leave alone. The [restore law](canonical_data_paths.md#restore-law) governs
restored parts.

**A run has one outcome:** `ok`, `unconfirmed`, `cut`, `network`, `error` or `refused`. One with unknown effects, a failed call inside, or an
answer that says it did not succeed is `unconfirmed`, neither clean nor missed. What is wrong with an ability is
[its last run](EXPERIENCE.md#a-fault-is-read), from the same evidence: it stands while the version that failed is selected, and a good run
ends it.

When `state.sqlite` cannot be read whole, `abilities.restore_state` without arguments returns the readable rows, the damaged names and a
digest; with `state` and `expected_digest` it keeps the readable rows and sets the original aside as `state.sqlite.damaged-<unix seconds>`.

## Inventory

`ability.list` gives parts in ID order. A program gets all that fit from `offset` up to any requested `limit`. A model gets a page.
The first page includes `kind_totals`, `state_totals` and [what to put away](HABITS.md#a-hand). A waiting draft or a failed validation
can stand beside an active version. Rows give usage counts and a `next_call` only for a ready run. Open any ID with `ability.read`
for `learned.use.rounds_per_use`, retained versions and source. A revision inherits the waiting version when one exists, so that is
the source the agent reads. `ability.read-version {id,version}` reads any retained version by digest. One no longer held is
`ability_version_unavailable`. Both reads give a program the source from `offset` within [its room](ONE_DOOR.md#scripts).
The model reads 18,000 characters at a time. Follow `source.next_call` when the code continues.
