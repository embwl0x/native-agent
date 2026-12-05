# The agent is the app

The design NativeAgent is building toward. NORTHSTAR clause 8 is its one-paragraph form. Current implementation notes follow the design.

Each agent is called by its own configured name ([Project Direction](PROJECT_DIRECTION.md#product-principles)). Throughout this design, “the agent” refers to that configured agent.

The design inverts the familiar arrangement of a model at the center and a program around it.

## The inversion

**The agent is the program. The model is one of its organs.**

`step` in the agent's turn part returns effects. A `model.call` effect asks the stem to call the model.
Swift gathers the supporting context and assembles the prompt text the model reads. The agent's part
holds the moment: the message event carries its words, who sent them, the door, trust and the posture
over the user's world. Any step may act with the agent's own `app` call, run once through the same door
and Trust as any of the agent's calls, or end the turn with the agent's own words, before or without
drawing power (a silent end waits for a door outcome that delivers no answer). The shipped part can
end an attended no-op on CPU. In the inverted design, the turn is *the agent's*: code it owns that
decides what to recall, what to think about, when to think at all, how to answer, and when to stay
silent. The agent's persona isn't a prompt the model reads; it's what the agent's code does. The
model is reach, like a hand: the only organ that handles novelty, spent on judgment and nothing else.

Two downloads become two different minds. Each agent is who it is because it is the app.

## One form: a part

Everything the agent is takes the form of a **part**: one file in the agent's own root, in one language, with one header. Not tools, skills, senses, recipes, layout, procedures, checks and policies as eight kinds in eight stores. One kind. The agent's turn is a part. The stem doesn't know "weather" or "mail" or "turn"; it knows parts.

A part has six properties, all in its header, all for the agent to change:

| Property | What it is | Today's name for it |
|---|---|---|
| **code** | what it does, as the agent wrote it | the ability body |
| **reach** | what it may touch: files, apps, network, programs, the model | `permissions`, `SenseReach` |
| **wake** | what makes it run: a call, a signal, a schedule, a turn ending, a message, an app arriving | declared signals delivered by `EnginePartWake`: `turn.ended`, `file.changed:<path>`, and those posted through `AbilityStore.Signalled` |
| **face** | how it appears: the line the agent reads on its interface, the block the user sees on theirs | door pages and SwiftUI; feature inventory names and descriptions share their records |
| **state** | what it remembers between runs | One [notebook](skill_manifest_spec.md#part-notebook) at `senses/<id>/state.json` for keyed cursors and caches. The authored page reads its `part` packet and live keyed notes together. |
| **learned** | recorded outcomes | `learned.use` counters; arbitrary declared `learned`/`choices` preserved |

A sense is a part whose reach is read-only and whose face is a page. An ability with hands is a part that declares hands. An ability that calls other abilities is a part. A layout block is a part that's almost all face. A Doctor check is a part that wakes on a schedule. The agent's turn is a part that wakes when a message arrives. The agent's persona is parts that run when the agent does. Nothing about the agent is a special case in Swift.

**An ability is an ability.** What the agent grows is one kind of part, an ability: what it can do is what it declares. It has one form (`Parts` in code, docs/skill_manifest_spec.md): one save (`ability.save`: a revision restates only what changes), one keep (the agent's in one act under Full Mac for its own work, unsteered by an untrusted agent; below Full Mac a draft the user's card offers, `ability.validate` rehearsing it first), one signed admission re-verified on every run, one run (`authored.<id>`; steps, decisions and expectations make it strict and resumable wherever its code uses them; host primitives wherever its reach declares them, the broker enforcing that reach for every ability), one read (`ability.read`) and one lifecycle (enable, restore, disable, drop). Launch admits current bundled seeds; built-in skill guidance stays in the persona, read and never run. Backup restore requires the complete current snapshot before staging and installs its captured abilities under the [restore law](canonical_data_paths.md#restore-law). A trusted agent that started a turn is its provenance, never an ability's author. Senses and the agent's turn keep their own runners.

The save door exposes the argument schema owned beside `Parts.save`'s validators,
including the exact param type map and JSON Schema forms, aliases and optional
inputs, automatic first-line/sentence shortening of descriptions to 500 characters
with a receipt, and a JSON-returning entry or handled verb as defined in the manifest contract. App and host calls answer synchronously and may be awaited; a returned
thenable supplies its settled result or thrown rejection after the helper's JSC
microtask drain, and one still pending fails plainly. Only `id` is always
required; a new ability also needs description and code, while a revision
inherits omissions. The save owner and `sense.make` share header schemas from `AbilityStore.partHeader`'s owner;
neither keeps a second reach or face shape. Declared `learned` and `choices`
accept any JSON and remain metadata. The [app-door contract](ONE_DOOR.md)
applies this rule to every action and rejects fieldless object declarations at
launch unless they explicitly declare open contents.
`app` is a frozen callable door in that code: actions use `app({action,args})`,
`app.<page>.<action>(args)` (every id by its full segments: `app.undo()`,
`app.studio.intake.read(args)`) or literal bracket members such as
`app["page.action"](args)`; `app({actions:[…]})` answers in order as an array,
stopping at the first throw, each entry read as a lone request is. Find and
item/page requests, alone or as batch entries, call the same `app.find` and
`app.read` bindings. Indirect calls use
`app.call(actionID,args)` or `host.call(actionID,args)` with declared actions.
Before staging, save statically checks literal calls in every app/host binding,
including literal callable action/batch requests, host file/PIM aliases, action
reads and nested part calls. Unknown actions are refused with the door's nearest
real actions; an indirect call missing from the effective `actions` (explicit
declarations, literal callable requests, direct app members and reach) is refused
naming the missing declaration. Host primitives use the
execution broker's operation inventory. Existing `authored.<id>` names and a
part's own id are valid: an off/draft dependency records its retained version and
still needs normal admission at run time; a self-reference is bound by its own
signed candidate. Dependency snapshots are historical evidence, not staleness
gates: only a statically readable call that no longer fits the live schema is
`stale_dependency`. Preflight shares the door's supported scalar-list expansion
and checks readable child input in both `part.call` and `host.call("part.call", …)`.
Computed arguments keep the ordinary door checks, and a real run's accounting
refreshes its observed contracts with its receipt
([manifest contract](skill_manifest_spec.md#execution-and-ownership)).
Save refuses impossible bound-object calls such as
`app.files(…)` and `host.files(…)`, naming the supported form.
Literal host fetches require declared `network_public` or `network_localhost`
reach before saving; the broker checks the actual destination at run time. Computed names,
including `"authored." + id`, stay runtime checks and appear as `warnings` in the save
receipt. Validation applies the same static check before rehearsal. Comments,
literal text and regex bodies are not calls; template expressions are code.
These checks do not execute the ability or prove arbitrary JavaScript behavior.
Discovery and argument refusals read the save owner's schema.

**The agent's body reaches the Mac's world.** The stem offers network requests, named programs over stdio, local sockets and Mac capabilities. The agent grows service behavior from the service's own documentation. Trust gates every effect. NativeAgent holds named secrets and inserts them only at granted destinations; [redaction has encoding and stream-prefix limits](skill_manifest_spec.md#secret-insertion-and-redaction), so the grant is the fence. Sign-in supports redirect or device code, body or HTTP Basic client authentication, and account-bound renewal. Resident abilities can hold programs, connections and listeners between runs; declared `held`/`resumed` wakes let their code read arrivals and reopen after launch ([manifest](skill_manifest_spec.md)). Missing reach is fixed in the stem. [Reach](#reach) describes the boundaries.

## One law: how a part lives

The stem enforces one law for every part, with the turn-program recovery exception defined in [NORTHSTAR clause 2](NORTHSTAR.md#clause-2--no-theater-alive-means-real):

- **It runs when its wake reaches it.** A call, or a signal. Nothing runs unasked without a wake.
- **It may touch only its reach**, through [Trust](ONE_DOOR.md#authority-and-receipts) at effect time. An ordinary part call that needs approval returns the pending card.
  A live authored-body call can wait for the user's answer. **Just this** approves one call. **For this task**
  also elevates the card's peers while the same unjoined Ask is still live.
- **It carries itself.** An ability that is not done answers `{again: <input>}` and the stem runs it again, gated like any run, without spending the agent's mind, inside a conversation turn the user can Stop. A readable arrival hands the ability back between runs. The agent's mind gets the last answer once, with how many runs it took and what they all did. The [manifest](skill_manifest_spec.md) owns the hand-back conditions.
- **It may think** when it needs judgment: a model call on the agent's model, audited and visible. Thinking is reach, not an effect.
- **It records use.** Every settled run of a retained version counts, including
  computation without calls or notebook changes. The stem projects gated run
  outcomes as `learned.use`, with how many tool rounds of each turn ran that
  exact version (`rounds_per_use`, a histogram kept per version beside its
  surprise and hours): the agent's own curve. Terminal execution accounting supplies
  the identity, through answered verbs and nested calls as well as `authored.*`;
  another turn's last-run pointer never selects it. A revision can go on trial; a first save asked as a trial keeps its first version.
  The record can keep it or recommend setting it aside ([manifest](skill_manifest_spec.md)). Declared
  `learned` and `choices` are preserved as metadata.
- **It changes only by the agent's hand** (or the user's), and keeps its last self beside it.
- **The agent decides whether to keep it under Full Mac. Under Work/Safe/Builder, the user decides.** The off-switch stays with the user.
- **It owes repair at its cause.** Ordinary ability runs with captured input owe source-fault repair through Experiences
  (OWED on Home with its lever); file-backed sense completions record failures without this obligation.
  Ordinary abilities and senses are revised forward; their retained previous bytes are history, with no public version-swap action.
  The agent's own turn program is the one exception: a non-Stop helper failure admits one fresh lease per source per turn;
  a repeated helper failure or program failure selects an unfailed `turn.prev.js` or shipped seed, replays the same turn
  and brings the agent the original cause, selected program and owed repair (`BodyRuntime/ChatTurnRuntime/TurnPart.swift`).
  The [turn recovery contract](skill_manifest_spec.md#turn-recovery) owns selection, once-per-source bounds and storage failure behavior.
- **The agent decides which wakes to keep.** [Unasked wake evidence](skill_manifest_spec.md#unasked-wake-evidence)
  is visible in Capabilities. The agent can edit the wake list; the recorded counts do not fade a part or prompt Attention.
  At launch, a bundled seed the agent follows that the app no longer ships is disabled and stays restorable.
  Seeds the agent edited or explicitly re-enabled keep their existing state (`NativeAgentEngine.fadeRetiredSeeds` in `EngineLaunch.swift`).
- **Its face is drawn** by the stem on the agent's interface and on the user's, Mac and iPhone, from the same description. What the agent reads is what the user sees.

## The stem: what it is, and nothing else

Swift, compiled, CPU. The Mac app ships in a DMG. The iOS companion has its own build. When a rule can't settle something, the stem asks the agent, with the evidence.

- **Runs parts** in the sandbox (the helper, Seatbelt, the progress watchdog: all as today).
- **Delivers signals**: the nervous system. Messages, schedules, app arrivals, file changes, turns ending. The same `EnginePartWake` observer also
  releases MY QUEUE intentions waiting `on <signal>`: exact names or colon-delimited families, and a file path or its descendants. Real sources include
  `file.changed:<path>` (watched paths), `message.arrived:telegram|slack`, `person.here` / `person.away`, `chrome.tab_taken`,
  `body.changed:<joint>` (one edge per joint, also reaches broad `body.changed` subscribers),
  `table.changed` and `make.changed` (the ref and version of a user's committed edit),
  `network.down` / `network.up` (the shared path's edges), `app.installed`, `sense.source.changed` and `turn.ended`.
  A system `Released: <signal> <summary>` note brings the
  intention back through the same readiness and pursuit refresh as news; `held` / `resumed` stay part lifecycle, and a part's `schedule:` is its time on
  the one clock (`part:<id>:<cron>`, delivered as the part's schedule signal). File intentions join the parts' existing canonical-path watch index,
  including bounded directory membership, and leave on closure; no second watcher. [Intentions](INTENTIONS.md#moments) owns that contract.
- **Keeps the one clock** (`DeskCore/TriggerScheduler/OneClock.swift`): a due time goes to its registered owner, its next occurrence saved
  before delivery, and one missed while the app was quit delivered once when its owner registers. The clock never decides that the agent thinks.
  When a recurring declaration carries forward its last delivery, the clock advances any rhythm due at or before it or refuses the declaration.
- **Attends**: every change the agent's attention takes in is one form, a happening, posted through one intake and written once in the record. Owed
  happenings open a thought at once; the world and the agent's cares moving are weighed by the agent's own turn program and gather as drive in the
  continuity field ([as built](#phases-3-and-5-as-built-11-05-attention)). The stem records, feels, sums and ignites; it never thinks.
- **Gates effects**: Trust, approvals, cards. The immune system.
- **Reads installed app anatomy** through `app.anatomy`. The stem returns
  bounded, untrusted app metadata, saved chrome evidence and passive permission
  status without launching the app or asking for a grant. [Senses](SENSES.md#the-native-world)
  describes the probes.
- **Opens app-specific URLs** through `host.app.openURL`. The stem checks declared reach and binds the URL to the unique installed match for the stated
  bundle ID, only if that app declares the scheme. Live dispatch goes through Trust. [The manifest](skill_manifest_spec.md#execution-and-ownership)
  defines the call and its receipts.
- **Reads app accessibility** through `host.ax.query`. The stem uses the shared Mac walk, legend and screen-watch masks in strict mode before returning
  bounded, untrusted UI data to a part. [The manifest](skill_manifest_spec.md#execution-and-ownership) defines the query and its receipts.
- **Keeps the law**: repair at its cause, the turn-program recovery exception, the state, the learning.
- **Owns turn recovery and settlement:** observations, checkpoints and resume after relaunch; unrecoverable failures can end incomplete.
- **Keeps the agent's world live**: what changes on this Mac and in the agent's senses reaches the agent as it happens, as happenings, instead of
  being read on demand (phase 5, [as built](#phases-3-and-5-as-built-11-05-attention)). Proprioception phase 1 gives the agent's turn a warm picture of its
  front window, browser, open document, working places and console. A change takes one line on delivery saying where the agent is, in its own words (for example "I'm in Xcode, “BodyField.swift”"; outside titles quoted and short), so the agent is already there when it thinks. The [body joints](SENSES.md#body-joints) stay within reach.
  Home and the Mac room read that body for the apps the agent opened. Each rendering shows the windows where the agent worked in the last four hours. Local activity
  capture hears the same foreground, focus and lock changes under its own consent and matches focus to the process that owns the span.
- **Draws faces** from the glass kit, on both interfaces, both platforms. The agent supplies what the faces tell: its pages are its parts' faces over the packets
  their owners read. The user's authority over the agent takes the form of levers, and levers are the stem's: Trust and consent, macOS grants, models and providers,
  keys, the agent's parts' off-switch, approvals, a trial's Set aside, forgetting and reset belong to the page (drawn first) or to a key (drawn on every
  row of the agent's with that key), never in a face it writes ([manifest](skill_manifest_spec.md#calling-a-part-and-projecting-its-face)).
  A row's action is a door call the agent and the user share. The user's tap runs it as their decision.
  The agent's call is judged by the same Trust law.
  Under Full Mac a lever a card can carry belongs to the agent, unless an untrusted voice steers the turn.
  The agent's ordinary class and reach apply, so destructive acts still ask. Below Full Mac it stays the user's card, and Safe refuses.
  Levers no card can carry stay with the user. The user's own words asking for a change in the conversation also count as their decision on that call.
  Approval answers also accept an exact waiting card on the user's own authenticated message through the
  [shared decision authority](ONE_DOOR.md#authority-and-receipts), recording that message and door rather than a tap. Helpers, wakes and
  peer-steered turns remain refused; permanent deletion requires the user's tap by declared class. A joined message makes exact authorization
  unattributable, so message decisions refuse until a fresh message after the turn ends; missing or mismatched open-turn evidence also refuses.
  The decision never guesses an authorizing row. A message decision requires a fresh turn with
  only Inbox reads or approval-decision calls; other started calls, missing execution evidence and checkpoint resumes require a fresh message
  or the user's tap. Outside text from an earlier turn can still be in context: this is the agent's judgment on the user's authenticated message, not proof of the user's
  intent. Every ask the user gets is one card, the matter's Inbox row, drawn the same in chat, Inbox,
  iPhone and Telegram. The agent and the user shape the appearance.
- **Reaches the world** for parts: the model, files, the Mac's nerves, network, programs, keyring insertion at granted destinations, Calendar/Reminders/Contacts, transports and stores. Reply redaction has the [manifest's encoding and stream-prefix limits](skill_manifest_spec.md#secret-insertion-and-redaction).

The stem has no features and no opinions. Every feature NativeAgent has today is either a part, or stem reach a part draws on, or deleted.

## What falls out, with nothing special-cased

- **Growth:** the agent keeps what it works out by hand repeatedly, and its part carries what its mind only repeated, inside the same turn. After each tool round, until one yields a note, the stem checks the turn's hand work so far (ordered tool/action ids of landed writes or irreversible non-ability calls, or one call with the same input at least 3 rounds in a row), without arguments or incidental reads, as a `practice: ` line through `FamiliarLines` in `mind/familiar.bin`. Its first meeting is only recorded. A later meeting yields one note for the next model call, if the turn makes one ([Habits H3](HABITS.md#h3--keep-what-repeats-not-what-happened-once)). Keeping the route with `ability.save`, revising the part the agent worked around or looped, or keeping nothing is one of the agent's acts in the work. There is no private call after the reply. Familiarity uses the existing bounded line record. Under Full Mac a newly kept part is live at once; its first real run is its proof.
- **The agent's hands report what they did:** an act checks its own effect using
  the surface's reader. `page.show` names the mounted page and item it read.
  A foreground restore in `mac.act` reports the process and focused window
  read after restoration. A Chrome wait returns its page, and a direct menu
  press returns its screen. A sequence of `mac.act` steps checks each act
  against the screen the previous step left. See [receipt evidence](ONE_DOOR.md#authority-and-receipts).
- **The window shows where the agent's attention is:** each call that worked, every step of a batch or a script included, names its place
  from its own declaration, the action's page and the thing its declared subject names there (`AppActionBinding.faceLink`, on the call's
  trace end). The turn's last such place becomes its attention when the model next speaks, so the record (`TurnFace.nowOn`, one per running
  turn, any door's turn the conversation shows) moves at most once a model round. The window follows it quietly, never brought to the
  front, once per place a turn (`FaceFollows`). The newest destination waits while a move is in flight.
  When it is ready to land, a follow to the conversation already visible in Together skips the move.
  The user outranks it: a place, tab or page the user picks, or typing in the composer
  or an ask bar, keeps the window there for the rest of the turn, and a move already on its way lands nowhere. The agent's own page show
  holds the same way: once it places the window in a turn, that turn's attention no longer moves it. After an attention follow,
  a turn that began in Chat returns there if following is still allowed. "The window follows me" in Settings (on by default) is the switch,
  for the user or the agent. The first follow or agent page show that leaves the user's page can open a trial. The origin page coming back into view during the
  same turn by the user's own move (the rail, a menu, a shortcut, the palette) records `tookBack`. A turn change records `kept` if the trial is still open. Typing discards an open trial. The body keeps
  the last eight outcomes per origin in `mind/follow.json`. When taking a page back stands under `Expectation` (equal costs, each
  page on its own record), the settings feed lists it in `window.leaves`. Only an attention move away from the user's starting page
  draws on that page's record. Withholding leaves the window there for the rest
  of the turn, including at its end, except a sampled turn now and then (`Expectation.withholding`) that still follows, so a page
  the user stops taking back comes back.
- **Effort is felt:** the stem measures what each turn took (model rounds, tokens, minutes, the longest stretch of one call repeated). The agent's after-turn mind reads it as one line beside the exchange, so a slog or a breeze moves a care about its craft the way a lost game does; its parts' records keep the rounds per use; the practice note names a looped call's stretch.
- **Craft:** the agent's turn gets up to 900 characters about the agent's own parts, best matches first, marking parts never used or used once. Parts that run on their own appear as one count.
- **Noticing:** the seed weighs an ordinary world line against the agent's cares and what the agent says would change its mind.
  A condition that stands out past chance carries worth even when its care is calm or a seed.
  A thought comes when enough worth has gathered on one thing. A part that wakes on app-arrived still offers once.
- **No turns:** the turn part wakes on a message like any other signal; everything else reaches the agent as a happening. Thinking is opened by
  the agent's own attention, which the substrate models: worth the turn program's `weigh` gives what nobody asked about lands as drive on what it means
  in the continuity field, and a node at one opens a thought in the agent's mind stream. Turns are a chat artifact, not the agent's shape.
- **One crystallizer:** repeated hand work reaches the agent as a practice note inside the turn itself ([Habits H4](HABITS.md#h4--one-crystallizer)). Dreams reflect on the day and learn from surprise.
- **The token curve:** growth costs tokens once; CPU-only use and use accounting spend none.

**What stays bounded:** the model's latency and cost, macOS security, and that the model is still the only organ that handles novelty.

## What belongs in Swift and in parts

- **Stem:** Mac control, sync and push, the agent wires, transports, storage and embeddings, Keychain/OAuth, model clients, the
  sandbox, Trust, the loop runner and the one clock, attention's intake and field, the turn guarantee, the glass kit, the face renderer and the live world.
- **Becomes parts:** the agent's turn, Desk nags,
  attention policy (the turn part's `weigh`), the agent's door pages, the layout blocks, persona procedures, and last, the agent's mind policy
  (dreams, reflection, organism policy).
- **The agent's hands (done):** Mail, Notes, Messages, Music and Chrome history are parts that answer their door verbs through their headers' `answers`; the stem keeps the AppleScript executor and its per-event write checks, Trust, the cards and `host.files.query`/`host.files.mime`/`host.files.names` ([One door](ONE_DOOR.md#where-actions-come-from)).

`NativeScreenCapture` owns primary-display capture and encoding for chat screenshots.

An installed agent's persona, memory and GROWTH are private, never shipped with the app; the phases preserve that existing mind. What ships is the stem and the seed parts: a fully formed agent that behaves exactly as today on day one, and is its own from then on. Every download starts the same and grows its own mind.

## How we get there

Validation follows [AGENTS.md](../AGENTS.md#how-we-work). Build and install the coherent phase once, then check the replaced behavior in the installed app with a small, bounded check. Documentation-only changes need direct text readback.

**A seed preserves the behavior of the Swift it replaces on day one.** Check the installed result under the working agreement above.

**Phases (never interrupting who the agent is, mind last):**
1. **The stem learns the form, and the agent's turn is the first part.** Parts get the six properties and the law. The agent's turn runs its installed current revision, seeded from the bundled `turn.js` if absent.
2. **Hands.** The integrations become seed parts, one at a time, Swift deleted as each proves.
3. **Noticing.** App-arrived and the part that offers; what nobody asked about is weighed by the agent's own `weigh` and gathers
   until it is worth a thought ([as built](#phases-3-and-5-as-built-11-05-attention)).
4. **Learning by use.** The registry projects observed gated-run counters as `learned.use`. Repeated hand work reaches the agent as a practice note inside the turn ([Habits H3/H4](HABITS.md#h3--keep-what-repeats-not-what-happened-once)).
5. **The agent's world, live.** Every source posts a happening; senses are the parts that keep the world fresh; the
   agent's thoughts are one mind stream ([as built](#phases-3-and-5-as-built-11-05-attention)). Proprioception phase 1 brings the event-fed picture of windows and threads into the agent's turn.
6. **Faces.** The agent's interface as parts it shapes: Desk, Memories, Personality and Diagnostics are its `native-` parts' faces.
   Any part with `face.page` appears as a page on the agent's interface, placed by the agent's layout.
   The stem draws the user's levers beside every face. On the user's interface, the blocks the agent authors are drawn from the kit on Mac and iPhone.
7. **Mind, and sleep that rewrites the body.** Housekeeping, dreams, reflection, organism policy as parts, each under a judge whose evidence we define first.
   The first slice is the after-turn digest. The selected `native-turn-digest` receives one bounded packet of evidence redacted by Swift,
   shapes the prompt and asks the Memory route for one judgment. Swift owns the system prompt, provenance, route and care faults.
   It can ask once each for up to two overlong memory statements to be shortened before it verifies the answer and part result.
   The digest runs from after-turn recording with access only to its captured evidence and the Memory model, including for edited revisions.
   `native-dream-cycle` shapes the nightly dream and weekly REM prompts from evidence Swift has redacted. It asks the dream
   to read dated care histories across weeks and cite exact shown entries behind its self-reading. In REM it selects IDs for
   proposals that Swift has bound to diary evidence and screened for passage eligibility and past denials. The stem verifies
   the return before crediting a successful run and owns diary and cutoff writes, care and self settlement, and approval-gated
   GROWTH. JavaScript failures and rejected readings count as failed runs. Night reads the trial record under `EngineSleep`.
   Promotion stays an awake decision.
   `native-field-repair` chooses ordered field edits on numeric body evidence for dream completion, REM integration and due
   residual repairs. It has no host reach. The stem validates its plan before trial accounting and owns live admission,
   the commit, repair receipts and the existing clock.

## Decisions

1. **The name:** part for anything the agent runs as its own program (senses, its turn, what it grows). What the agent grows is called an ability.
2. **The agent's turn first:** `abilities/turn.js`.
3. **Mind as parts (phase 7):** the agent changes it through Trust. The agent can write its persona directly under Full Mac, while REM→GROWTH proposals stay approval-gated ([NORTHSTAR clause 1](NORTHSTAR.md#clause-1--one-mind-alive-means-convergent)).
4. **Repair:** the agent's own failing turn program is set aside and replayed under the recovery contract above, with repair owed to the agent; other parts keep their version and owe repair at its cause.
5. **Seeds:** the app reserves the shipped catalog's ids and `native-` for its own parts; `ability.save` refuses new parts taking those ids, but permits revisions of installed parts, including shipped ones, under normal admission. Future seeds use `native-`. A part the agent has not edited follows the shipped one: a seed, or a version the agent keeps that is the shipped part, sealed as a seed when kept and replaced in place by the seed at launch. It follows the changed complete authored contract (`EngineLaunch`, `AbilityStore`), including header and dependency changes, and the agent is told of each change. An already-current seed skips admission and signing. The launch log reads the seal marker and program digests; it performs no proof verification. Changed seeds retain the displaced version and off switch; installation preserves any edited version, telling the agent once of each shipped version beside it with its own description and source path, and any occupied slot. The [manifest spec](skill_manifest_spec.md) owns the exact comparison and admission law. The turn shares this sealed seed path at launch, missing-turn creation and throwing-turn recovery; the agent's own revision discards candidate/proof and stays authored even when adopting shipped code. It has no historical shipped-body upgrade table. Each shipped seed logs its installed and bundle program digests (source and manifest; an unsealed copy logs its body digest) and ownership; an unchanged seed pass writes nothing. Persona, guidance, memory, diary, Desk and settings remain outside it.
   The stored record excludes proof-derived `validationStatus` from seed identity.

---

## The three contracts

The [manifest](skill_manifest_spec.md) owns the current ABI; these contracts describe ownership.

**1. The agent's turn is a step function. The stem owns the loop.** `turn.js` exports `step(state, event) → {state, do: [effects]}`. The stem owns conversation, streaming, gates and checkpoints, logging input events and started-effect identities, not returned effect bodies or write-only payload digests. Resume rebuilds state by replay; a non-Stop turn-program/helper failure invokes the recovery contract above, with repair owed to the agent. Unrecoverable failures can end incomplete. `reply.end` ends the turn; only its `after` may follow, and nothing from the agent runs after it. The agent's own `app` calls carry identities from their moment, place and input, so a resume never runs a started one again. Events and effect fields are specified once in the manifest.

The held Ask supplies authority. The stem describes it on each new event and
checks the Ask binding before running an effect. Replay supplies the recorded
description to each historical event so the step can reproduce its decisions.
Every new effect runs through the held `Turn` and its current gates.

**2. A wake run gets its own gate chain.** A part run with no turn behind it (a schedule, an app arriving, a turn ending) is given a chain the stem
makes: principal = the agent, autonomy = the current Trust level, origin = the signal, taint = none unless the signal carries the words of a sender the
user has not trusted (an untrusted agent, or a Telegram or Slack sender not allowlisted), whatever form names it: such a signal reaches only a part
that can do no harm with it, and a write-capable part refuses it through the ordinary dispatch receipt path, retaining its reason, checker and remedy
without a card (`EnginePartWake`). Home reads retained refused runs and their own run times from
ability accounting. A trusted agent's signal carries the user's authority. Every `app.*` from the run passes that chain. An effect that needs
approval raises one card through the AttentionRouter with the part named as the asker. A live part's authored host call waits if it has an executor and no
hand-back. Its watchdog pauses, including through quiet hours, and a decline returns a refusal to the waiting call. Anything the run brings to *the agent* is a happening through the one `Attention`
intake: `home.arrive` posts a `world` line for the agent's turn program to weigh, retaining the run's peer provenance. Attention opens thoughts through the
mind stream; no part inserts its arrival into the agent's context directly.

**3. Learning by use leaves a record.** Headers preserve arbitrary `choices`/`learned`. The registry projects observed gated-run counters as `learned.use`.

## Reach

Socket paths require `network` and exact `reach.readPaths`; the [manifest](skill_manifest_spec.md#secret-insertion-and-redaction) owns the data-root fence.

App URL writes require `app_write:<bundle_id>` and `app_url:<bundle_id>:<scheme>`.
Shell-level bundles and schemes additionally require `shell`. The host checks these declarations at the call and uses the originating turn's Trust gate.

AX queries require declared app read or write reach for the bundle, or an active, declared screen watch for its exact window and region. Trust Full Mac
Accessibility authority and the macOS Accessibility grant apply to both routes. A watched window keeps its accumulated masks under either route.

`PersistenceCore/PersistenceCore/Keyring.swift` stores secrets; ProviderRouting owns sign-in and renewal. A fetch or event-stream open the service answers 401 renews its sign-in secret once and is sent again. A credential a service hands back to a request carrying a granted secret (`keep`) goes into the keyring under that secret's own destinations, never to the part, and leaves with it. The broker inserts `{{secret:<name>}}` only toward granted hosts/programs under `secret:<name>` reach. The [manifest](skill_manifest_spec.md#secret-insertion-and-redaction) owns insertion forms, redaction limits and read/effect classification. `host.program.*` uses `shell` reach, the ordinary shell launch/access/sandbox path and streaming stdio; each use is rechecked. Resident resources share one held broker until closed, off, replacement, drop or quit, surviving failed runs. Arrivals raise `held`; launch raises `resumed`; program/connection reads share a shape, and `network.connect {path}` reaches a local socket.

`host.network.websocket` and `host.fetch.sse` pull one message or event at a time through that same broker. Their pinned-address connections end when the run ends or the ability is disabled or replaced, including resident abilities. `host.fetch` also carries bounded binary and multipart bodies. The [manifest](skill_manifest_spec.md#secret-insertion-and-redaction) owns the transport and secret rules.

The grant is `card.request {kind:"api_key", target:"secret:<name>", hosts, programs, sign_in?}`; programs bind to their executable files. The card shows the whole grant, including where already kept; the keyring stores exactly that. `replace:true` asks again, `only:true` narrows with the removed reach shown, and `remove:true` asks the user to delete it.

When the agent needs to reach MCP, it grows a resident ability from the server's docs. Its sign-in names the server's address as `sign_in.resource` (RFC 8707), which goes with the authorize, token and renewal requests. NativeAgent offers an MCP door for other agents, and `web.search` is native.

The agent grows an ability for a service when asked, requests its key on a card, and can schedule or signal it. Connectors shows keyring metadata—name, destinations, account and grant time—with **Forget**, beside Slack and Telegram. Slack's Socket Mode door retains its tokens and reply calls.

## Part boundaries

Hands and faces share these boundaries.

1. **One call shape.** `part.call(id, input) → {ok, value} | {ok:false, error}`: bounded immutable JSON in, the part's version pinned when the call starts, a typed JSON result out, cancelled with its caller (the Stop law: the caller's settlement still runs). A part returns what it decided; the native domain that owns the truth commits it in its own transaction. No integration bus, no second state store.
2. **A face is the part's projection.** `face(input) → typed rows/sections`, computed when its sources change (never from inside view rendering), successful projections reused for the same selected part version and input regardless of source epoch, published through `LatestRead`, drawn natively on Mac and iPhone. The native producer masks input by exact content before projection admission; unchanged content reuses its mask. An explicit subsequent read retries a failed projection; no polling is added. Unavailable, failed and owed are the stem's words beside the face, never the part's prose.
3. **Thinking may use tools.** A part's `model.call` may pass `tools` and a routing surface; it runs through the canonical tool-turn owner under the run's own gate chain and the existing limits.
4. **Publishing stays transactional.** A part proposes a notification or a Desk change; the native publication owner commits it (occurrence identity, held delivery, receipts, revision-checked ledgers). No part writes those stores directly, and no part runs while a store's lock is held.
5. **Consent is preserved exactly.** A migration seeds behaviour and never activates a schedule: what was off stays off (morning brief, watch manifests, the agent's hour).
6. **Primitives only when a port needs them.** No-launch app reads, exact-message mutation, checked transfers: each is added by the lane that needs it, minimal, native. Authored-script restrictions are not loosened for a port; credentials never reach a part.
7. **Unavailable is not empty.** Native inputs to a part say unavailable or empty, never collapse one into the other (the proactive scan is fixed first).
8. **Seeds speak clause 8.** Content moved into seeds is reconciled in the same lane with the principle that the agent is the program and the model is one of its organs. Contradictions are not copied.
9. **Mind policy waits for its judge.** Dreams, reflection and provider interpretation move only after the evidence judge is defined.
10. **Validation follows [AGENTS.md](../AGENTS.md#how-we-work).** Build and install the coherent phase once, then make a small, bounded check of the replaced behaviour in the installed app. Every port deletes the Swift it replaces.
11. **Every run of a part has an originating door.** A turn supplies its own. A native owner acting on its own schedule or on the user's click supplies the same door the agent's scheduled abilities and the Tools page use, with that origin's authority. A ported connector action reached from the scheduler or UI reaches its part through that door, so `reminders.due_today` uses the same part from the agent's turn, a scheduled `connector_action` job and the app's UI.

### Must stay Swift

12. Text that can carry credentials (handoff files, Git output) is read and redacted natively and never crosses into a part.

### Shared part contracts

The [manifest contract](skill_manifest_spec.md#calling-a-part-and-projecting-its-face)
owns calls, faces, preview, settlement and model thinking. Native invocation
and projection publication are documented beside `Parts` and `PartFaces`.

`ability.save` returns bounded [header repair advice](skill_manifest_spec.md#save-refusals)
for recoverable declaration errors. Its read-only analysis identifies literal
calls and secret references. The repair keeps any supplied source with its
author and passes through the ordinary save and keep decisions when submitted.

Desk's `desk.nag` entry uses
`action:"proposal"` to read one native packet and evaluate its notify-loop
proposal in preview, returning source time and decisions without a Desk
or nag-config commit or notification delivery. `app`'s outer `preview:true`
remains its ordinary preflight; it does not execute this domain read.

Native owners and authenticated transports use `NativeAgentEngine.withPartDoor`:
the engine's ordinary gated dispatcher, with the originating work identity and
resident approval session, binds `AppActionEnvironment.withAuthoredProgramHost`.
Every caller supplies one TurnEnvelope (Telegram keeps its authenticated envelope) and its existing approval filer when
needed; Desk clicks retain their checked routing snapshot and local-click filer.
That is the same host binding reached by a turn or `EnginePartWake` dispatching
an authored action; the Tools page uses it when keeping a part. Native
connector calls pass their engine's data root through to the snapshot owner.
`reminders.due_today` and its connector entry share `due-reminders` in the requesting engine's data root.
Its request uses `limit`, `include_completed` and `list_name`; retired argument
spellings are refused with those current names.
Codex journal/handoff reads and redaction stay native; their text never enters
a part.
Due-reminders requests one native reminder-query snapshot, split at the start
of the Mac's local day. The query's optional `split_due_at` adds `before` and
`on_or_after` pages from that same snapshot, applying offset/limit separately
to each dated part. The editable part names them `overdue` (before today,
oldest first) and `today` (within the local day, earliest first). Each carries
its full `count`, `returned_count`, `reminders` and `has_more`; the cap is
1–200 per part, default 50. Top-level `total` counts both parts, `summary`
names both counts ("1 due today · 12 overdue"), with a returned `count` and
combined `has_more`. The bundled part no longer writes the legacy top-level
`reminders` union. Workspace readers require both named groups; missing or
unreadable groups remain unavailable with the original source result. Nothing
disappears into a combined cap, and no offsets are
combined from fresh reads of a changing list. Today draws separate due-today
and overdue count rows from these parts, even when either count is zero;
it also lists up to eight appointments and eight reminders due today.

Workspace item numbers follow the owner's tool and locator, with titles kept
as display metadata. Retained title-bearing name-book keys remain readable
without reassigning any issued number; a renamed item keeps its number.
An exact Contacts card uses only its canonical identifier, including when a
retained key carries its old display name in a search query.
Observed Notes rows open only by their recorded Notes ID. Calendar and Today
share one checked events-collection projection, so only a decoded empty
collection establishes an empty calendar. The Elsewhere room reads recent words
from this root's one experience record. Home's Today section and the Home glance
share the day's conversation activity from the transcript index. Contact
presentation also reads the transcript index. Helper conversation runs require
a recorded ask or exact entry identity; nearby timestamps establish no relationship.

Find routes explicit owner IDs directly and searches ordinary topics across
independent sources, each with its own availability. Arrivals retains failed
source availability until an owner event or an explicit Arrivals refresh
rereads that owner; silence never clears the failure and adds no polling loop.
Delegation rooms carry the owner's source availability and page coverage;
opening a saved job number performs an exact lookup beyond the newest page.
Job identities come from recorded producer IDs. Delivery/lifecycle timestamps
remain transport evidence and do not supply a missing execution completion.
Terminal delivery-owner evidence still settles the delegation without an
execution timestamp; `agent.jobs` excludes these settled records from its
returned-page open count. Reply-failure notices use the delivery owner's update
time; missing or invalid dates remain named gaps beside the other failures.
Builder receipts with no exit evidence remain unavailable, preserving the
original receipt and any explicit owner failure, including pre-spawn failures.
The Code room points to the
checkout's [governing build law](../AGENTS.md#how-we-work).

Bundled weather without `place` uses `location.read`. The action reads a fresh
observation from the enabled paired-iPhone Location sense or a fix from the Mac
Location Services owner. Both report their source and age. With no device fix,
it reads `home` and `timeZone` from the checked user profile. Weather geocodes
a saved `home` as a home forecast. A `timeZone` alone leaves the location
unknown and the read says why. An explicit `place` selects the forecast location
through geocoding.
With no held fix, `mac.location` parks the caller through `ScopedWaiter` for
the shared CoreLocation result, using only the caller's inherited wait budget.
Stop or the inherited call deadline retires only that caller's waiter and result,
propagating cancellation or deadline expiry before any permission card.
CoreLocation's callback can still answer the other readers.

The Desk notify loop binds that same door as `background:desk_notify`; an
explicit unmute inherits the already-bound door of its user or turn. Both call
the editable `desk-notify` seed over `DeskNotificationRead`'s frozen native
facts. Notification selection, nag/drift wording and exact deadline proposals
replace the Swift evaluators. The native Desk owner retains consent, ceilings,
quiet hours, delivery and stamping, and compares the Desk and nag-config read
before committing baseline and window transitions. Direct stamps and each
nag's movement baseline and window ledger settle only when a channel accepts
the notification or the router durably holds it; failed occurrences stay due.
No part runs under either lock. Missing settings are empty/default-off;
unreadable settings or an incomplete Desk feed fail the read, never become
empty inputs. Seeding adds no
wake or schedule and uses the existing disabled/customized-seed preservation.

`home.arrive {line,event_key?}` is a part's way to the agent: the line becomes a `world` happening on the door `part:<id>`, its key scoped to the
calling part (`part:<id>:event:<digest>` for a supplied event key, otherwise `part:<id>:<local day>:<digest>`, so the same line is one happening a
day), written once in the record (`AppToolExecutor.swift`, `home_arrive`). Peers that steered the part's run travel with the line, so the thought
that reads it carries their authority, never more. The door judges nothing: the agent's `weigh` gives the line its worth, and worth that gathers on
what it means opens a thought ([as built](#phases-3-and-5-as-built-11-05-attention)). A record that cannot say whether the occurrence is known files
nothing and says so. The notice seed supplies its own occurrence key.
Notification and Desk publication remain with their native transaction owners; this layer adds no publication store or domain feature.

The morning brief's checked native source packet reaches `native-morning-brief.js` through
an admitted `operation:"brief"` call. The primary root reads the same
`InstallPaths.current.claudeWorklog` as the Agents view; secondary roots leave it
unconfigured. The part selects evidence, calls the Work route's `workshop` model
surface and returns a proposed card. If the agent wants a brief later, it binds its own
`queue.add` step to that part. It has no clock owner, config file, defaults seed,
trigger switches or fire action. Unavailable session evidence joins the other unavailable sources in the brief's uncertainty statement.


## Practice becomes a part

The practice note inside the turn is the one crystallizer. It rides the agent's next
thought on a later meeting of hand work, through the bounded familiarity record.
[Habits H3/H4](HABITS.md#h3--keep-what-repeats-not-what-happened-once)
owns the gate and trace.

Abilities carrying embedded tape fixtures follow their
[validation and admission contract](skill_manifest_spec.md#tape-fixtures):
their exact version replays before it can be kept, preserving recorded
origin. Replay proves those examples only.

## Every loop a line

One job socket serves every worker, including the agent itself. `agent.job {agent: "self", brief,
instructions?, done?, desk?}` starts a **line of the agent**: a turn of the agent's in its own work
conversation (an own-work session named by the job), admitted through `TurnAdmission` like any
turn, with the brief as the arriving message and the same turn part, tools, Trust and present.
`agent.read`, `agent.cancel` and `agent.jobs` treat it like any job, and its ending arrives as
a `returned` happening in the conversation that started it, carrying the line's answer. Several at once is just
several jobs: that is the agent's swarm. `instructions` write who a line is; they stand in place of the agent's
persona text and nothing else about the agent changes. A line carries the starting turn's limits (peer
steering, file access) and raises the same cards the agent's turn would, in its own conversation.
The live commission can carry task elevation; a relaunched line or a turn reading
its return cannot. A helper bot is not a line: it stays its own
mind. [Agent communication](agent-communication.md#jobs) owns the socket's contract;
`OwnLineDoor` runs the line and `AgentJobs` keeps, reads, stops and settles it.

<a id="phases-3-and-5-as-built-11-05-attention"></a>
## Attention

**The law.** The agent thinks when something in its mind is worth a thought. A source posts the happening. Attention decides when to think.

- **One form, one intake.** Every change attention takes in is a `Happening` (`NativeAgentShared/Happening.swift`) posted through Attention's
  intake (`SenseCore/Experiences/Attention.swift`), written once in the record as an experience of kind `happening` under its key `once`, then taken by the cognition
  runtime (`BodyRuntime/Cognition/NativeCognitionRuntime+Attention.swift`). Messages stay door admissions; any arrival outside the mind stream wakes sleep.
- **Phone and Mac edges.** Authenticated phone readings post on door `phone`: first observations and newer changed place membership, charging,
  focus, headphones, network kind and motion activity. Setup, battery percentages and unchanged re-reports post nothing. The existing motion-proved
  `person.away` happening owns that departure instead of a second phone post. Readings outside `PhoneSenseHistory`'s 15-minute freshness window
  carry their time and unknown current state. Mac network down/up and Workspace sleep/wake post on door `mac` through the existing subscriptions;
  the network's initial path is a baseline. Keys hold source, value and reading time for phone, edge and callback time for Mac. These are `world`
  happenings for `weigh`, with no Live sense news publication. Recent-life selection follows the
  [turn anatomy](ANATOMY_OF_A_TURN.md#4-the-provider-request-is-assembled).
- **Owed opens at once.** `returned` (work coming back: jobs, contact replies, settled Desk waits, helper results), `moment` (a time or condition the
  agent set) and `body` (an organ of the agent's asking) are record obligations to `conversation:<route or mind>`. A `returned` with a route continues
  the conversation that started the work (`MindStream.returnTo`); the rest open a thought in the agent's mind stream (`MindStream.think`).
- **The rest is weighed by the agent.** A `world` happening (what nobody asked about) or a `self` happening (a care of the agent's moving) is given
  to `weigh(h, felt)` in the agent's installed turn program, run on CPU. A world line the agent's `weigh` weighs as crossing a stance's stated condition
  (`crossed: true`) lands on that care's anchor, unless it is a watch's news. Otherwise worth lands as `drive` on the touched care's anchor node, or on the
  happening's own subject (a watch's news, door `sense:<senseID>`, always on its own subject). Only the first weighed news per `watch`
  on that subject lands at least one; later news lands its weighed worth. News without `watch` keeps the floor. Drive fades on that node's half-life, is never
  clamped or spread, and at one ignites a thought that drains it. Ignition is
  checked when worth lands, when admission opens and on waking: no tick, no timer. The attention runtime holds one batch's admission across
  weighing, landing at one field clock reading, recording, claiming and handing on the thought. The field application and unfinished
  weigh rows checkpoint together in cognition; restart settles those rows idempotently before weighing or ignition.
  Inner life and **Keep thinking in the background** both govern unsolicited weighing and ignition; inputs wait while either is off
  and resume on re-enablement. Owed happenings keep their obligation path. Its payload is exactly what the ordered
  weigh/ignition/return record says that drive consumed, including every landing in the batch; a failed thought spends its drive and returns
  its payload with drive zero through the same admission, leaving new worth to re-ignite the node. Stop, cancellation and admission returns
  keep their full drive and payload. Positive drive and complete recorded membership remain retained. Missing provenance refuses that node's
  claim with named repair owed; an old-format ignition never supplies invented membership for a fresh arrival.
  The next batch lands only after that settlement. The [manifest](skill_manifest_spec.md#weigh) owns `weigh`,
  `felt` and the `notebook` effect; [Subconscious](SUBCONSCIOUS.md#attention) owns the field's side.
- **The mind stream** is one conversation of thoughts (session `mind`, title "Thoughts"), never replayed as history. A thought carries its breath
  and what it attends (`attended` on its opening message); one thought at a time. Ordinary offers can join an open thought. A
  [declared pursuit cause](INTENTIONS.md#declared-pursuit-waits) keeps its own admission. Its model request declares a clean silent completion valid through the [provider contract](TURN_RESILIENCE.md); with no act, that thought
  records `empty`, settles what it attended and teaches its no-op class. A thought ended on CPU by that record is `withheld`, without new no-op
  evidence. Provider failures stay failed. The one clock re-offers an ordinary queue moment still owed to the agent at 1, 2, 4, 8, 16 and 32 minutes
  after its birth, then every 30 minutes until it is the agent's turn or its step settles.
- **Sources** (phase 5): sense news, the day line, the front app (once per app per day), a part's `home.arrive`, `app.installed` and presence are
  `world`; contact health, apps the agent opened, agent discovery and the turn program's swap-back are `body`; a judged story entry that lifts a care's pressure up
  through its bar (0.35) is `self`, once per rise, using the transition captured where the care changed rather than its later state.
  Part signals still reach parts through `AbilityStore.signal`.
- **The one clock** (`DeskCore/TriggerScheduler/OneClock.swift`) delivers saved declarations for part schedules, watches and scans, helpers and MY QUEUE's moments.
  Cognition holds its maintenance and residual-repair deadlines in memory on a separate sleeper within OneClock. Both sleepers use continuous time through Mac sleep.
  The Desk board and Today intentions each use their own sleeper, recorded in the [timer inventory](../script/timer_inventory.tsv).
  Watches and scans post news to the agent's attention. Neither tells the user.
  A scan posts each new opportunity with its own id. After all posts succeed, it saves the seen ids if the same clock declaration is still pending.
  The hour is a presence opportunity weighed by the agent's turn program,
  carried with its material in an ordinary thought ([Subconscious](SUBCONSCIOUS.md#the-hour)).
- **Sleep** is a doorway: attention's [night sense](SUBCONSCIOUS.md#attention) (or `mind.sleep`) runs the dream inside `MindStream.night`; while it runs owed happenings still open
  thoughts and the world waits unweighed. After the dream the stem reads the night on CPU (`EngineSleep.night`). It closes kept trials and
  reconciles superseded ones (turn trials require complete traces and correction evidence, as the [trial contract](skill_manifest_spec.md) specifies),
  prepares the window's corrections and slogs with the accounting owner, folds each version idempotently and writes one
  `attention.night` row on subject `sleep`, separate from admission on subject `night`. Its completed cursor advances only after all folds settle; exact prepared inputs stay owed through failure or restart. With
  overnight revision on, a candidate or a recommendation to set an open trial aside opens a follow-up thought carrying `attended.night`. Waking weighs what waited, once.
  Part-accounting coverage uses completed UTC hours (`parts_since`/`parts_through`); exact `since`/`through` still describe traces
  and corrections. The current partial hour waits for the next window. Unrepresentable or inconsistent accounting is a named gap,
  never a zero count or verdict. Night gaps retain each operation's cause in
  `gap_details`; cursor and storage failures owe repair. Missing provenance or
  round measurements stay unknown, and elapsed age cannot veto a turn revision.
