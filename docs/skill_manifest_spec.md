# NativeAgent ability manifest

This answers how the agent declares, keeps and calls a part, what reach the
runtime grants it, and how notebooks, wakes and faces connect it to the body.

## The one form

`AbilityStore.File` is the stored form for `ability`, `sense` and `turn`.
A JavaScript body starts after a `/* NativeAgent ability` header with a JSON
object and a closing `*/` on its own line. Markdown uses
`<!-- NativeAgent ability` and `-->`. The UTF-8 body limit is 512 KiB.
The header identifies the `id`, `kind` and `version`; it must contain a
`reach` object. The store validates the header and derives a record from it.

| Declaration | Meaning |
|---|---|
| `reach` | `capabilities`, `readPaths`, `hosts` and `apps`, each an array of strings. `PartReachGrant` checks capability names, including targeted app and secret grants. The primitive's owner checks the relevant declaration and authority. |
| `wake` | Names of the part's [wake signals](#wake-signals). An empty array declares none. |
| `face` | Optional `page`, `action` and `projection`. A projection enables `face(input)`. An active ability with `projection:true` can claim an unreserved page ID of its own. An existing app page places the part there. |
| `answers` | Verb IDs with `description`, `class` and an object `args` schema. Optional fields include `irreversible`, `screen`, `summary` and `warn`. Classes are `read`, `write`, `send` and `destructive`. A handler receives `{verb, ...args}`. `AbilityStore` reserves `verb` and refuses nonempty `answers` together with `face.action`. `PartHost` refuses effectful calls and keyed notebook mutations for a `read` verb. The [legacy page packet setter](#part-notebook) can still persist `part`. |
| `resident` | An ability can retain its JavaScript and held resources across successful runs. Default is false. |
| `learned`, `choices` | Declared JSON metadata. Run and trial evidence comes from the store. |

`Parts` owns `ability.save`, `ability.validate`, `ability.enable` and
`ability.restore` over `OwnedProgramStore`. A new executable save needs an
ID, description and code. In a revision, omitted declarations inherit.
`params` accepts described types, declarations and object schemas; see
[the door's parameter binding](ONE_DOOR.md#one-door-every-action). An answering
part takes its input from its verb schemas. Literal app calls supply
dependencies through source analysis; declare indirect calls in `actions`.
Live calls still check the selected dependency.
`ToolDispatcher` enforces the shipped verb's effect-class and
irreversibility floor and keeps its Mac integration switch. `Parts` refuses
saves that lower the class or remove shipped irreversibility.

`OwnedProgramStore` stages a candidate and binds the seal to its digest,
fixtures, host revision and dependency shapes. An eligible save can keep
its candidate in the same act when the user saves it or when the agent
saves its own work under Full Mac. This includes revisions saved with
`trial:true`. The trial is judged from live runs when the version is kept
immediately. Below Full Mac, the agent's save stages the part. A candidate
whose origin requires the user's decision is also staged. If the save
returns a draft, its `next_call` points to `ability.validate` for rehearsal.
Keep and restore of executable code bind the exact reviewed digest. The
proof and dependency shapes are checked again when the part runs.
[Authority at the door](ONE_DOOR.md#authority-and-receipts) owns the
current Trust judgment.

### Live trials

`mind.night` reads open trials and candidates for revision. The reliability
judgment can keep a trial when its lower success bound beats the kept
version's observed rate. A rise in surprises or round cost that clears the
regression bound, or a heal away from the trial, takes precedence and
recommends setting it aside.

A part can come up for revision without a prior miss. For effort, every run
of each version must have completed the same recorded operation. Its digest
covers the input and the recorded calls, including their lines, statuses and
effects. Mixed or incomplete records cannot tell which operation took the
rounds. Only measured turns count toward the minimum of four per version.
One turn can include several runs. The night estimates the next 14 days of
measured turns from recent use of that version and its measured turns per
run. A candidate needs enough projected turns to clear the comparison even
if every trial turn takes just one round.

The trial's `effort` reading compares the share of measured turns that took
strictly fewer tool rounds than the kept mean. `fewer_rounds` requires both
a lower mean and a trial share whose lower confidence bound exceeds the
kept share's upper bound. A higher rate of recorded requests for judgment,
a trial surprise or an unread or ambiguous surprise window withholds this
evidence. The turn program has no comparable operation record. An uncertain
comparison stays open. Fewer rounds alone leave the trial open too. The
agent or user judges whether the change serves the work.

Corrections and repeated calls carry the execution version from the
dispatch receipt. Only an unversioned trace can use first-seen time, and
only when that identifies one eligible version. Conflicting versions and
exact versions without a unique accounting row stay unattributed.

### Save refusals

`Parts` can return a bounded `correct_arguments` remedy for a declaration or
literal call. Apply its proposed header fields to the original save, retaining
other submitted changes. A first save can contain a `<keep_your_code>` slot to
replace with the source. Literal app, URL, network and secret requirements are
checked during save; the live broker checks the actual targets again.

### Tape fixtures

Hand-written fixtures have `input` and `expected`, with optional calls and
answers. `Parts` accepts up to 16 cases in 256 KiB. Omission inherits the
fixtures; an empty array clears them. Only recorded practice supplies tape.

For a tape candidate, `OwnedProgramStore` and `OwnedProgramFixtures` match
the recorded operations, arguments and options in order. Validation intercepts
the calls and requires every tape entry to be consumed. A differing or
unrecorded call fails validation. Tape proves the recorded calls rather than
the returned value or another input. Even under Full Mac, a candidate with
tape stays staged until its exact version replays. Validation can also check
the part's declared face from a sample.

## Execution and ownership

`Parts` selects the admitted version and freezes its input. The app action
`authored.<id>` serves it through the [one door](ONE_DOOR.md) unless the part
supplies an eligible `face.action` or publishes its `answers` verbs. A native
action keeps an ID it already owns. In JavaScript,
literal app action members and `app({action,args})` enter the same gates.
`ToolHost` checks declared action dependencies and dispatches host primitives
through `ToolPrimitiveBroker`. The broker checks the actual app, path, network
destination or process. For senses and their Mac observations see [Senses](SENSES.md).

`OwnedProgramRunner` holds a run's journal. `ability.resume` claims the
exact retained checkpoint, rechecks admission, and uses the journal to
reconstruct earlier calls. A preview reads the checkpoint without claiming
it. Unreadable evidence is a checked failure. Resume settlement updates or closes the queue step
linked by its saved run ID. A historical step without that link stays open for review.
The [Stop law](STOP.md) owns cancellation and settlement.

A strict ability that returns `{again: <input>}` after a write with unknown
or partial effects hands back before the next invocation. This includes
notebook writes and primitives that omit a call row. The receipt reports
the uncertain effects, available call evidence, and a reconciliation remedy.

#### Preview read decisions

The door checks the bound action and the actual arguments. A preview can
perform an admitted read whose preview policy permits it. A call held in
preview reports preview execution; a refusal before dispatch keeps its
refusal. The action's preview policy owns which reads may run.

### Secret insertion and redaction

`ToolPrimitiveBroker` replaces `{{secret:<name>}}` only at authorized sinks,
after checking the declared `secret:<name>` grant and the `Keyring` entry's
destination grants. The broker resolves network reach and checks the
destination before using inserted values; Unix socket reach requires
`network` and an exact declared path outside the data root. Its
`SecretRedactor` and `SecretStream` scrub inserted values in their literal,
percent-encoded, JSON-escaped and base64 forms. Header-name matches ignore
case. A stream can expose up to three leading bytes before a cross-piece
match is recognized. The granted destination can transform a value beyond
those recognized forms. See [fetch and streams](#fetch-and-streams) for
the network wire and lifetime rules.

### Fetch and streams

`Parts` validates the HTTP wire for `host.fetch`. Pass `url`, optional `method`
and `headers`, and up to one of `body`, `body_base64` or `multipart`. `body`
accepts text or JSON. `read:true` is the ability's word that the call only asks,
whatever its method (a query sent as POST, an MCP read): it is recorded as a read
and a verb declared `read` may make it. `keep:{<name>:<dotted path>}` on a request
that carries a granted secret moves the value at that path of the JSON reply into
the keyring as `secret:<name>`, granted exactly where the carrying secrets go; the
reply, JSON or event-stream frames of JSON, shows `[secret:<name>]` in its place
and lists `kept`. Credential extraction and live SSE both read LF, CRLF and
bare CR line endings. Live SSE dispatches at a blank line. A completed fetch
body can also end its last frame. The path `set-cookie.<cookie name>` keeps a cookie the reply
set, which is otherwise never shown; of several sets of one name the last with a
value is kept. A `keep` request's receipt records no reply body. A path with no text lists `not_kept` and withholds the reply's
values, returning `body_shape` so the path can be corrected. It never replaces a secret the user granted, and it is removed
when the granted secret it descends from is forgotten or granted again, however many kept credentials stand between. Multipart takes 1–32 parts with `name`, optional
`filename` and `content_type`, and exactly one of `text` and `base64`. Only
multipart `text` accepts secret placeholders. The body limit is 4 MiB.
Complete arguments are limited to 4 MiB, or 6 MiB for binary and multipart
bodies. Text and bodyless requests also have a 4 MiB wire limit.
`response_encoding:"base64"` returns `body_base64`, decoded `bytes` and
`truncated:false`. Oversized responses fail, with a 4 MiB decoded body ceiling
and serialized limits of 4 MiB for text and 6 MiB for base64.

`ToolPrimitiveBroker` keeps an admitted non-streaming fetch in detached
transport. Cancellation ends the caller's wait while the transport runs to
its own end and settles. See [Stop](STOP.md) and the [fetch receipt](EXPERIENCE.md).

`ToolPrimitiveBroker` owns these run-local stream calls.

| Call | Wire contract |
|---|---|
| `host.fetch.sse.open({url,method?,headers?,body?,timeout_ms?})` | Uses the fetch address and text/JSON body rules. Returns `{id,status,headers}` for a live event stream or a bounded ordinary HTTP response. Live stream headers use the ordinary fetch scrubbing rules. |
| `host.fetch.sse.next({id,timeout_ms?})`, `host.fetch.sse.close({id})` | Read one `{done:false,event,id,retry_ms,data}` or `{done:true,reason}`, or close the handle. The event's `id` is the server event ID, and `retry_ms` is data only. Up to four open SSE streams, 256 KiB per event and 16 MiB of decoded stream data. The broker never reconnects SSE automatically. |
| `host.network.websocket.open({url,headers?,subprotocols?,timeout_ms?})` | Opens `ws` or `wss` and returns `{id}`. Uses a 15-second TCP connect timeout. WSS requires TLS 1.2 or later. |
| `host.network.websocket.send({id,text\|base64})`, `host.network.websocket.receive({id,timeout_ms?})`, `host.network.websocket.close({id,code?,reason?})` | Send or receive one message up to 1 MiB, or close the handle. Send and close use the enclosing call budget. |

An SSE open with a body or with a method other than GET or HEAD takes on a receipt
obligation at the send boundary and settles once when the open finishes. Trust
classifies every SSE open as an external send, including a bodyless GET or HEAD. The broker saves
a 401 durably before trying to renew a credential. The terminal receipt keeps
the first 401 as `credential_rejection` if that save fails, renewal fails, or
the request is retried.

The broker pins checked addresses and follows no redirects. Non-loopback
hosts must resolve only to public addresses, and admitted loopback names
must resolve only to loopback. WebSocket secret insertion keeps the origin
fixed and requires TLS or admitted loopback. The stream calls share the
broker's eight-connection limit. Opens and reads use the enclosing budget
and a `timeout_ms` clamped to 50–60,000 ms. The defaults are 15 seconds for
opens and SSE `next`, and 10 seconds for WebSocket `receive`. Expiry closes
the affected handle. Handles also close on run end or part replacement or
disablement, including resident runs. Fetch responses, SSE events and
WebSocket receive results carry `data_trust:"untrusted_network"`.

### Accessibility query

`MacAXQuery` implements
`host.ax.query({bundle_id,window?,roles?,attributes?,max_depth?,max_nodes?,max_text_chars?})`.
App reach selects the first AX window by default. `window.index` selects a
zero-based index from 0 to 199. `window.title_contains` matches the redacted
title. An active same-run watch can supply reach for its exact window and
region. App reach into the watched window keeps the watch's masks.
The query refuses credential apps from the same list used by Activity
Capture's default exclusions, including Enpass, with `sensitive_app_blocked`.
Saving a part also checks this restriction for literal queries.

`roles` and `attributes` are string arrays. Attributes are `role`, `subrole`,
`title`, `description`, `value`, `placeholder`, `help`, `enabled`, `focused`,
`selected`, `frame`, `identifier` and window-relative `path`. The defaults
are depth 6, 100 nodes and 256 characters per text field, clamped to 1–12,
1–200 and 32–512. After admission, `ToolPrimitiveBroker` gives the passive
read a two-second budget, including watch validation and AX reader wait.
The enclosing call can shorten that budget. The serialized
response is capped at 64 KiB.

`MacAXQuery` returns `status:"withheld"` with a reason and no node text
when secure input, protected content, an unverified watch window, a cut
walk or unverifiable redaction prevents a safe read. Verified secure nodes
can return redacted placeholders. A missing process or Accessibility grant
returns `unavailable`. A returned node legend carries `data_trust:"untrusted_app_ui"`.

### Calling a part and projecting its face

JavaScript `part.call(id, input)` returns `{ok:true,value}` or
`{ok:false,error:{code,message}}`. The caller declares `authored.<id>`;
`Parts.call` exposes the same boundary to Swift. It pins the version, checks
the frozen JSON object (at most 4 MiB), and decodes the returned value. A native caller can
narrow the selected version's reach. The native owner commits any resulting
decision in its own transaction.

`Parts.face` computes a typed `PartFace` from redacted, frozen input outside
view rendering. It has no host effects or notebook access. `PartFaces`
assembles packets from native readings and the part notebook, checks
sections and row bindings, then publishes through `LatestRead`. The Face
draws the checked value in
[the one renderer's vocabulary](designs/one-renderer.md#the-vocabulary): rows,
controls, document, form, chart, canvas (gliding and moving, drawn from `kit.draw` or by
hand) and leaf blocks, and `columns`. A row's
action is a typed door call. Authority remains with the action's owner.

### Part notebook

`AbilityStore` owns keyed values in `senses/<id>/state.json`. Abilities use
`host.state` and senses use `sense.state`. Preview and rehearsal use scratch.
The ordinary notebook bounds are 256 keys, 256 KiB per value and 2 MiB per
file. `host.state.get()` and `host.state.set(value)` address the `part`
packet. `AbilityStore` stores revision and expiry metadata under the empty
key. `_meta` remains an ordinary notebook key. The part's page can read the
packet and live keyed entries under `input.notebook`.
A conversation's pane the user keeps becomes such a part: `face.page` its id
with `projection:true`. A fixed face keeps its `part` as the pane's packet, its
controls without a setter bound to `authored.<id>`. A coded face keeps the same
code, and its `part` is `{controls, reads, keys, title}`: the values the user
moved, the reads declaration (`{<name>: {action, args?, on?, every?}}`) and the
setter keys. While the page is on screen, the one live-face feeder
(`LiveFaces`) reads those reads under the app's own read authority and hands
the face `input.reads` (`{<name>: {value, at, age, stale} | {error, at, age,
stale}}`, a failed re-read keeping its last good `value` and `at`, marked stale, a
stale answer carrying `confirmed`, the last time a read gave it)
and `input.now`
in place of the declaration ([the face pane](ONE_DOOR.md)).

| Operation | Result |
|---|---|
| `get(key)` | Saved JSON, or null for absent or expired |
| `set(key,value,options?)` / `delete(key)` | Writes under the notebook lock, returns null |
| `list(prefix?)` | Keys with size, revision and dates, plus `total_bytes` and `limit_bytes` |
| `cas(key,expected,value,options?)` | Compares and writes under one lock; returns `swapped` and the committed or current revision |

`ttl_seconds` accepts an integer from 1 through 31,536,000. Omission clears
expiry on set. Notebook writes refuse credential references and recognized
secrets.

`OwnedProgramRunner` rechecks journaled notebook reads during resume, accounting
for later acknowledged writes by the same run. It replays recorded
acknowledgments of notebook writes.

### Wake signals

`PartWakeCoordinator` reads the active catalog at start, reloads on
`AbilityStore.DidChange` and matches source events to declared wakes.
`NativeAgentEngine` declares each valid five-field `schedule:<cron>` wake as
`part:<id>:<cron>` through `OneClock`, and withdraws it when the wake is removed.
The clock hands each owed occurrence straight to `PartWakeCoordinator`. The part's
queued wake records its claim (an `ability.wake_claim` detail keyed once by
clock and instant) before its gates and run, and the occurrence stays
[owed](INTENTIONS.md#the-one-clock) until that claim exists. A repeated offer
finds the claim and runs nothing. Occurrences that coalesce into one queued
wake share one claim through the latest of them. A woken ability receives `input.wake` with `signal`, `at` and the source
payload; an enabled sense receives its event. Source delivery still
passes the applicable gates. A failed catalog read reports unavailable
wake evidence.

Presence, network and tab changes can also produce a `Happening` for
Attention. The wake runs the declared part; the happening enters the
[agent's attention](SUBCONSCIOUS.md#attention). Body-joint wakes come from
the [organism's readings](ORGANISM.md).

On a resident part's `held` wake, returning `{needs_me: question}` asks the
agent for judgment. Any value except `false` or `null` makes the request.
Attention receives one owed `body` happening per part and wake delivery,
with the run's peer provenance and up to 2,600 characters of redacted evidence.
The request grants no authority. Ordinary successful wakes stay quiet.

Accepted names are `schedule:<cron>`, `file.changed:<path>`, `app.installed`,
`turn.ended`, `message.arrived:slack`, `message.arrived:telegram`, `held`,
`resumed`, `person.away`, `person.here`, `network.down`, `network.up`,
`chrome.tab_taken`, `table.changed`, `make.changed`, `body.changed` and
`body.changed:<joint>`. The body joints are `front`, `browser`, `files`,
`threads` and `somatic`.

`message.arrived:telegram` and `message.arrived:slack` are posted once per message, when
an authorised message has been durably admitted and prepared and before its turn runs.
The payload names the conversation (`session_id`), the message (`message_id`, with
`chat_id`, or `channel_id` and any `thread_ts`), the sender (`user_id`), its words, the turn
answering it (`turn_id`, the same id its `turn.ended` carries) and that turn's run (`run_id`).

When the agent keeps a part active with `file.changed:<path>`, the save or enable receipt reports
the [watch reading](INTENTIONS.md#moments) or its refusal. The user's direct keep can proceed
while the wake source is unavailable.

#### Unasked wake evidence

`AbilityStore` records terminal run origin and wake identity in
experience details. `ability.read` and Capabilities show the retained
`unasked_wakes` outcomes across versions. Repeated attempts of one delivery
count once; unknown effect evidence stays unconfirmed. The evidence window
is the [experience detail horizon](runtime-storage-limits.md#experience-details).

## The turn program

`TurnProgram` serves the held `Turn` with `step(state,event)`, which returns
`{state,do:[effects]}`. The stem owns event delivery, streaming, call
execution and settlement. Events include `message`, `model`, `result`,
`observation`, `resumed` and `provider_failure`. Each queued effect is
bound to the event's Ask. Effects include `model.call`, `app`,
`reply.stream`, `reply.end`, `after` and `notebook`. A step uses effects
for app calls; replay reconstructs steps from held evidence. See
[Anatomy of a turn](ANATOMY_OF_A_TURN.md#1-a-surface-admits-the-turn) for the
opening `message` fields, dispatch and settlement.

The step can read `turn.persona()`, `turn.pins()`, `turn.recall()`,
`turn.context()`, `turn.body()` and `turn.notebook()`, the settings its own
`notebook` effect wrote. A fresh read from one of the first five
requests context preparation. Each step records the answers it reads for replay.

The night counts uses by the turn program version that opened each turn.
It reads the provider-round count from `turn.terminal`, including recorded
zero-round turns, and freezes the kept version's round histogram with its
baseline. A terminal trace or an older frozen baseline without round counts
gives no round samples. A malformed count makes the trace evidence unreadable
for that trial window.

`TurnProgram` calls optional `hear(h,felt)` on CPU during generation. `h` is
`{kind:"arrival",who,door,words,trust,steered_by}` with the origin principal,
`trust` of `trusted` or `untrusted`, and the steering sources. `felt` carries
`{runtime,notebook}`. `runtime` is null before context opens. The effect-free
host keeps the checked notebook separate from step state. `{cut:true}` keeps
streamed prose and discards the round's proposed calls. `{cut:false}`, an
object without `cut`, or no return leaves the stream open. Missing `hear`
keeps the boundary read. A failed judgment owes repair and leaves the stream
and step recovery alone.

For the `model.call` effect, `TurnProgram` accepts `effect` and optional `id`,
`purpose` and `note`. The first call requires `system:{stable,dynamic}` with
strings and may supply `tools:[names]`. Optional `system.body_anchor` names
the opening line. When it contains `(body:<joint>)` for the changed joint and
the body reading has that joint's digest, `TurnProgram` associates the line with
the joint and digest. `system` and `tools` are first-call fields.
`TurnStem` owns the messages and streaming, so `messages`, `stream`
and `chunks` fail effect validation on any call. A `note` adds words before
the call.

### Weigh

`TurnWeigh` runs optional `weigh(h,felt)` on the selected program without
effects. It reads a finite worth from a number or an object with `worth`.
Only an absent current slot selects the seed. A missing entry, failed
judgment or unavailable program leaves the happening awaiting weighing.
[Subconscious](SUBCONSCIOUS.md#attention) owns the gathered readings and
how that worth reaches Attention.

### Turn recovery

`TurnProgram` handles a fault against the exact failing source. A helper fault
can get one fresh lease per source per turn. A repeated helper fault or a
program fault marks that source failed for the turn. Recovery can select an
unfailed previous slot or the bundled source under the checked store lock.
An unfailed concurrent selection stays authoritative. Unreadable slots and
failed replacement writes end recovery with their cause. A replacement runs
only after a successful commit. If every source fails, the turn ends with
the failure. Recovery owes repair and retains the run's prior receipts.

## Storage and package metadata

`AbilityStore` owns current, previous and next slots for source and seals in
`abilities/` (`<id>.js`, `<id>.prev.js`, `<id>.next.js`, or the Markdown
equivalents), with run and lifecycle evidence in `abilities/state.json`.
`OwnedProgramStore` owns candidate identity and proof. Bundled seeds enter
the same candidate and admission form. The [restore law](canonical_data_paths.md#restore-law)
governs restoring saved parts and their data-root life.

[Repair](EXPERIENCE.md#repair-is-owed) uses the same run evidence as accounting. It compares
the input digest and ordered call sites through the failure, allowing the outcome to change.
An unrelated successful operation or a newly kept version alone cannot settle a repair.
The full operation digest used for effort trials still includes status and effects.

If `abilities/state.json` fails its checked read, `abilities.restore_state`
without arguments returns the readable accounting rows, damaged row names and
the checked digest. Restore takes `state` and `expected_digest`, keeps
readable rows unchanged, preserves the original in a sibling
`state.json.damaged-<unix seconds>` file and names the damaged rows it set aside.
Use established evidence for any recovered accounting. If the original row
boundaries cannot be checked, the action refuses the rewrite.

Home and the ability glance read the last run's stored outcome. The turn's
glance shows last-run problems for matching or explicitly named abilities
and reports an unavailable outcome separately. The workspace preview
continues to order abilities by failure and recency. Home and Today show
Set aside for a checked open trial and report damage to its display fields
alongside the control. A malformed open trial or set-aside marker is a gap
in the night's reading.

## Inventory

`Parts` projects the checked inventory for `ability.list` and the Tools
page. The first list page breaks `total` down by `kind_totals`, including
any senses and the turn program. `state_totals` covers abilities only.
A pending version or failed validation can coexist with an active or
disabled version. Follow `next_call` to continue in ID order.

`ability.read` opens one part, its retained versions and bounded
source; the turn program's current and previous versions are both named by
body digest. For an executable part its source and `declares` are the latest
version's (the waiting one when a version waits, the one revisions inherit),
read together from that retained version, and `source.next_call` continues
through `ability.read-version` at that digest. For an executable part, pass a
candidate digest from `versions` or the failure's run evidence to
`ability.read-version {id,version}`. The read checks
that candidate's source and declarations together and carries the digest in
`source.next_call`. The turn program's current or previous body digest reads
its exact source the same way, and its `ability.read` pages continue at that
digest. A missing retained digest returns `ability_version_unavailable`.
In both reads, `declares.answers` gives each declared verb's argument schema.
For the active version, `ability.read-version` adds `verb_links` to the matching live action contracts.

A ready-to-run call is offered in the ordinary read, in `ability.list` and after a keep
only when the part runs as `authored.<id>` (it publishes no `face.action` or
`answers` verbs of its own) and its input schema accepts an empty input.
When `ability.save` keeps a callable part active and its params require inputs,
`next_call` names its `face.action` or `authored.<id>`. The `args` object has a
`null` placeholder for each required input. Fill these before calling. Parts with
`answers` name their declared verbs instead.
The [practice note](HABITS.md#h3--keep-what-repeats-not-what-happened-once)
uses completed operations from the current version of an active, callable authored
part. A familiar read sequence or distinctive opening can bring its call to mind
without running it.
For the turn program, source, version metadata and trial state come
from one checked catalog snapshot. A retained trial for a different version
appears as `trial_error` alongside the selected source.
