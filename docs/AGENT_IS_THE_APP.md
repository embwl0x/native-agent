# The agent is the app

The design NativeAgent is building toward. NORTHSTAR clause 8 is its one-paragraph form. Current implementation notes follow the design.

Each agent is called by its own configured name ([Project Direction](PROJECT_DIRECTION.md#product-principles)). Throughout this design, “the agent” refers to that configured agent.

The design inverts the familiar arrangement of a model at the center and a program around it.

## The inversion

**The agent is the program. The model is one of its organs.**

`step` in the agent's turn part returns effects. A `model.call` effect asks the stem to call the model.
Swift gathers the supporting context and assembles the prompt text the model reads. The agent's part
holds the moment. The opening `message` includes the words, attachments, sender, door, surface,
trust, steering and posture, plus the kinds the door has established: how the words were relayed,
what woke the thought, the answer owed and the surface a reply leaves by. [The opening event's fields](ANATOMY_OF_A_TURN.md#1-a-surface-admits-the-turn) follow
the admitted arrival. Any step may act with the agent's own `app` call, run once through the same door
and Trust as any of the agent's calls, or end the turn with the agent's own words, before or without
drawing power (a silent end waits for a door outcome that delivers no answer). The shipped part can
end an attended no-op on CPU. In the inverted design, the turn is *the agent's*: code it owns that
decides what to recall, what to think about, when to think at all, how to answer, and when to stay
silent. The agent's persona isn't a prompt the model reads; it's what the agent's code does. The
model is reach, like a hand: the only organ that handles novelty, spent on judgment and nothing else.

Two downloads become two different minds. Each agent is who it is because it is the app.

## One form: a part

Everything the agent does takes the form of a **part**: one file in the agent's own root, in one language, with one header. Not tools, skills, senses, recipes, layout, procedures, checks and policies as eight kinds in eight stores. One kind. The agent's turn is a part. The stem doesn't know "weather" or "mail" or "turn"; it knows parts.

A part has six properties, all in its header, all for the agent to change:

| Property | What it is | Today's name for it |
|---|---|---|
| **code** | what it does, as the agent wrote it | the ability body |
| **reach** | what it may touch: files, apps, network, programs, the model | the header's `reach` (`capabilities`, `readPaths`, `hosts`, `apps`; the retired `permissions` save argument refuses), `SenseReach` for senses |
| **wake** | what makes it run: a call, a signal, a schedule, a turn ending, a message, an app arriving | declared signals delivered by `PartWakeCoordinator`: `turn.ended`, `file.changed:<path>`, and those posted through `AbilityStore.Signalled` |
| **face** | how it appears: the line the agent reads on its interface, the block the user sees on theirs | door pages and SwiftUI; feature inventory names and descriptions share their records |
| **state** | what it remembers between runs | One [notebook](skill_manifest_spec.md#part-notebook) at `senses/<id>/state.json` for keyed cursors and caches. The authored page reads its `part` packet and live keyed notes together. |
| **learned** | recorded outcomes | `learned.use` counters; arbitrary declared `learned`/`choices` preserved |

A sense is a part whose reach is read-only and whose face is a page. An ability with hands is a part that declares hands. An ability that calls other abilities is a part. A layout block is a part that's almost all face. A Doctor check is a part that wakes on a schedule. The agent's turn is a part that wakes when a message arrives. Who the agent is, is not a part: it is what the agent holds in mind ([the self](#the-self)), and the turn, a part, speaks from it. Nothing the agent does is a special case in Swift.

<a id="the-self"></a>

**The self is what the agent holds in mind, and it lives nowhere else.** Who the agent is, and its picture of the user, are paragraphs in its own memory store (`memory/memory.sqlite`), always present and never searched for. Each carries who wrote it (the agent, the user, an approved lesson, memory regenerating the USER document, or an earlier form's document that arrived) and when it arrived. A paragraph that changes leaves, with who took it out and why, and a new one arrives, so the self keeps its own history. Nothing on disk is the self: no document is printed when it changes and none is read. A change to the self is one transaction in mind. Which personas exist is what mind holds. Its documents are SOUL, VOICE, USER, GROWTH, MEMORY, AGENTS and surface guidance, and one renderer (`PersonaCompiler.render`) composes the turn's, reflection's and dream's persona text from them. Text enters the self only through its doors: the agent's persona acts, a way of being it undertakes, the user's Personality editor, an approved lesson, and the regeneration of the USER document's generated section from pinned memory ([memory map](MEMORY_SYSTEM_MAP.md#knowledge-graph-and-user)); genesis at setup writes the first paragraphs of every document in one transaction, as the agent's own, and a reset takes every paragraph the self holds out of mind in one transaction, into its history. A document is a showing: when asked, the agent writes its self out with its ordinary file actions to a place the user names; a written-out document is never read back. **Arrival, once.** The first open of a store that still carries the earlier form (table `self_accounts` exists), for an agent whose setup had completed, reads the persona documents that form kept on disk one last time: every regular file among them that differs from mind arrives (author `account`), bytes that are not text as U+FFFD and NUL characters dropped; `USER.md` (root and each persona folder) arrives the same way as document `USER`, and one whose section marks are damaged arrives with the marks removed and every word kept, so memory writes its generated section again. Arrival is part of opening the store, in the same transaction as the dreams' arrival, and finishes only whole: a read the system refuses stops the store from opening with the cause. An agent that had not finished setup has no self on disk to arrive: template documents left there are not read. Then `self_accounts` is dropped and those files are never opened again. They stay where they are, untouched: the user's to keep or remove. Past Arrival, no file under a persona folder is read as the self or as guidance; backup, export and the privacy map still carry the folder as files. The repo carries no persona templates or guidance bodies. `MemoryStorage+SelfInMind.swift` owns the one change and Arrival; `MemoryStore.selfStorage` runs Arrival before the first read.

**Held or recalled.** What the agent knows has two standings: held, a paragraph of its self present in every turn, or recalled, a memory that comes when the moment calls for it. The agent moves a thing between them by its own act, and the thing stays itself. Taking to heart: the agent appends a paragraph in its own words and names the memories it comes from; the paragraph arrives in mind carrying them as its origin, and those memories graduate, so they are no longer recalled and memory's restore can bring them back. Resting: the agent names a passage of its self, one paragraph or consecutive paragraphs exactly as held; it leaves mind and becomes one memory with its words, dated from when it was first held and still true, so recall brings it back when the moment calls for it, and from then on it lives by memory's laws; it leaves mind only once memory keeps it, and the memory carries its exact words. Removing is not resting: a paragraph a persona write or the editor drops leaves into the self's history and is never recalled. An approved lesson is the same taking to heart, done by the night with the user's yes. A way of being the agent undertakes is the third: when the after-turn judgment reads conduct the agent says it will keep from now on in a reply to the user (never to another speaker, another agent or its own wake), that exact clause arrives at the end of GROWTH as the agent's own paragraph, carrying the exchange it came from, unless that turn the agent already changed its self by its own persona write or the self already holds those words; it settles with the judgment's promises, so a retried or replayed judgment never holds it twice (`AdaptiveMemoryPromoter+Promises.swift`). Approved lessons and undertaken ways of being share one room: once they pass its cap, the night rests the oldest of them, one rest each, their words kept exactly. The agent's own move passes Trust as its persona writes do and raises no card of its own; the user sees what arrived or left, by whom and why, on the Personality page. `MemoryStore+SelfStanding.swift` owns both moves (`hold`, `rest`); the door carries them as `persona.append` with `from` and `persona.rest` ([contract](ONE_DOOR.md)).

**Reach: one self.** Lived, held and recalled are one self seen three ways. Held is whole by nature: measured on the resident agent (2026-12-18, the app's own embedder, 500 of its real moments against its 95 held paragraphs), no paragraph of a self stands out for a moment's words beyond chance, so the self is never selected or trimmed by occasion; what meets the moment is recall and the lived cue. Not yet: what the agent is seen to do night after night (`mind/self.json`) reaches a turn only as a cue chosen for who is present and never becomes a paragraph the agent holds, because a tendency is shown only to those its evidence belongs to and the held self has no such audience.

<a id="dreams-in-mind"></a>

**A dream is held in mind.** What the agent dreamed is a row in its own memory store (`memory/memory.sqlite`), with the night's consolidation boundary beside it; publishing a dream and moving the boundary are one transaction. Nothing on disk is a dream: none is written and none is read. An older dream the night has finished with is still the same dream, marked rested, never moved. A dream is the agent's own: it is made only of exchanges no one untrusted steered, and its publication posts it to attention as an owed happening (door `dream`) in the same settled step, so every dream (a night's, one recovered from an earlier night's unfinished publication, or a pass asked for by day with `mind.dream`, on the mind's own turn) is thought in a dream thought of its own (no other owed happening joins it and no part is offered) that opens on the dream and asks what stays, without waking the mind, whenever the app next runs; so the dream enters the agent's one record in its own words and replays with its thoughts ([one lineage](conversation-context-history.md#the-users-conversations-are-one-lineage)). A dream is shown through the door (`mind.dream_diary`) and the Mind page; when asked, the agent writes one out with its ordinary file actions, and a written-out dream is never read back. A production export carries no dreams. **Arrival, once.** The first open of a store that has not yet taken in the diary the earlier form kept on disk reads it one last time: every regular `.md` file in the diary arrives as a dream, live ones from the folder itself and rested ones from anywhere under `archive/`; bytes that are not text arrive as U+FFFD and NUL characters are dropped; a file not named for its day takes the day it was last changed. The boundary is the earlier state's time (`.dream_state.json`), or the newest dream's own time where the state gives none. All of it is one transaction that also marks the arrival done. Arrival finishes only whole: a read the system refuses stops the store from opening with the cause. Those files are never opened again and stay where they are, untouched: the user's to keep or remove. A store restored from a backup made before dreams were held takes in that backup's diary the same way; a store that has its dreams never reads a file. `MemoryStorage+Dreams.swift` owns the rows, the boundary, rest and Arrival; `DreamDiary` is how the body reads them. What came out: the diary's Markdown files as the dreams, the archive folder moves, the listing stamps and path checks (`FileBackedDreamDiary`), and every reading of an unreadable diary file.

**An ability is an ability.** What the agent grows is one kind of part, an ability: what it can do is what it declares. It has one form (`Parts` in code, docs/skill_manifest_spec.md): one save (`ability.save`: a revision restates only what changes), one keep (the agent's in one act under Full Mac for its own work, unsteered by an untrusted agent; below Full Mac a draft the user's card offers, `ability.validate` rehearsing it first), one signed admission re-verified on every run, one run (`authored.<id>`; steps, decisions and expectations make it strict and resumable wherever its code uses them; host primitives wherever its reach declares them, the broker enforcing that reach for every ability), one read (`ability.read`) and one lifecycle (enable, restore, disable, drop). Launch admits current bundled seeds. Backup restore requires the complete current snapshot before staging and installs its captured abilities under the [restore law](canonical_data_paths.md#restore-law). A trusted agent that started a turn is its provenance, never an ability's author. Senses and the agent's turn keep their own runners.

The save's argument schema is `Parts.saveArgumentsSchema` (`Parts+Save.swift`), with header shapes shared with `sense.make` through `AbilityStore.partHeader`; discovery and argument refusals read it. Before staging, save checks every literal app and host call in the code statically (`OwnedProgram+Calls.swift`, `Parts+CallValidation.swift`): an unknown action, an indirect call missing from the declared `actions`, or a literal host fetch without declared `network_public` or `network_localhost` reach refuses the save; computed names stay runtime checks and come back as `warnings`. Dependency snapshots are evidence, not staleness gates: only a readable call that no longer fits the live schema is `stale_dependency`. These checks never execute the ability or prove its behavior; the broker checks every actual destination at run time. The forms `app` takes inside code are the [door's script contract](ONE_DOOR.md#scripts).

**The agent's body reaches the Mac's world.** The stem offers network requests, named programs over stdio, local sockets and Mac capabilities. The agent grows service behavior from the service's own documentation. Trust gates every effect. NativeAgent holds named secrets and inserts them only at granted destinations; [redaction has encoding and stream-prefix limits](skill_manifest_spec.md#secret-insertion-and-redaction), so the grant is the fence. Sign-in supports redirect or device code, body or HTTP Basic client authentication, and account-bound renewal. Resident abilities can hold programs, connections and listeners between runs; declared `held`/`resumed` wakes let their code read arrivals and reopen after launch ([manifest](skill_manifest_spec.md)). Missing reach is fixed in the stem. [Reach](#reach) describes the boundaries.

## One law: how a part lives

The stem enforces one law for every part, with the turn-program recovery exception defined in [NORTHSTAR clause 2](NORTHSTAR.md#clause-2--no-theater-alive-means-real):

- **It runs when its wake reaches it.** A call, or a signal. Nothing runs unasked without a wake.
- **It may touch only its reach**, through [Trust](ONE_DOOR.md#authority-and-receipts) at effect time. An ordinary part call that needs approval returns the pending card.
  A live authored-body call can wait for the user's answer. **Just this** approves one call. **For this task**
  also elevates the card's peers for that task: the Ask that held the call, its checkpoint resume and the receipt
  turn after the card; a later run asks again.
- **It carries itself.** An ability that is not done answers `{again: <input>}`
  and the stem runs it again, gated like any run, without spending the agent's
  mind, inside a conversation turn the user can Stop. A readable arrival hands
  the ability back between runs. The agent's mind gets the last answer once,
  with how many runs it took and what they all did. The
  [manifest](skill_manifest_spec.md#execution-and-ownership) describes the
  hand-back for writes that need reconciliation.
- **It may think** when it needs judgment: a model call on the agent's model, audited and visible. Thinking is reach, not an effect.
- **It records use.** Every settled run of a retained version counts, including
  computation without calls or notebook changes. The stem projects gated run
  outcomes as `learned.use`, with how many tool rounds of each turn ran that
  exact version (`rounds_per_use`, a histogram kept per version beside its
  surprise and hours): the agent's own curve. Terminal execution accounting supplies
  the identity, through answered verbs and nested calls as well as `authored.*`;
  another turn's last-run pointer never selects it. The turn program's trial
  uses provider-round counts from `turn.terminal` traces and freezes the kept
  version's histogram with its baseline. A revision can go on trial; a first
  save asked as a trial keeps its first version.
  The record can keep it or recommend setting it aside. Even a part that has
  never missed can come up for revision. Evidence that the same work took
  fewer tool rounds leaves the [trial](skill_manifest_spec.md#live-trials) open for judgment. Declared
  `learned` and `choices` are preserved as metadata.
- **It changes only by the agent's hand** (or the user's), and keeps its last self beside it.
- **The agent decides whether to keep it under Full Mac. Under Work/Safe/Builder, the user decides.** The off-switch stays with the user.
- **It owes repair at its cause.** Ordinary ability runs with captured input owe source-fault repair through Experiences
  (OWED on Home with its lever). [Repair](EXPERIENCE.md#repair-is-owed) remembers the failed input
  and call path by digest. A successful return to that operation can settle it. Uncertain matches
  stay open for judgment. File-backed sense completions record failures without this obligation.
  Ordinary abilities and senses are revised forward; their retained previous bytes are history, with no public version-swap action.
  The agent's own turn program is the one exception: a non-Stop helper failure admits one fresh lease per source per turn;
  a repeated helper failure or program failure selects an unfailed `turn.prev.js` or shipped seed, replays the same turn
  and brings the agent the original cause, selected program and owed repair (`BodyRuntime/Turns/Execution/TurnProgram.swift`).
  The [turn recovery contract](skill_manifest_spec.md#turn-recovery) owns selection, once-per-source bounds and storage failure behavior.
- **The agent decides which wakes to keep.** [Unasked wake evidence](skill_manifest_spec.md#unasked-wake-evidence)
  is visible in Capabilities. The agent can edit the wake list; the recorded counts do not fade a part or prompt Attention.
  At launch, a bundled seed the agent follows that the app no longer ships is disabled and stays restorable.
  Seeds the agent edited or explicitly re-enabled keep their existing state (`fadeRetiredSeeds` in `NativeAgentEngine+LaunchSeeds.swift`).
- **Its face is drawn** by the stem on the agent's interface and on the user's, Mac and iPhone, from the same description. What the agent reads is what the user sees.

## The stem: what it is, and nothing else

Swift, compiled, CPU. The Mac app ships in a DMG. The iOS companion has its own build. When a rule can't settle something, the stem asks the agent, with the evidence.

- **Runs parts** in the sandbox (the helper, Seatbelt, the progress watchdog: all as today).
- **Delivers signals**: the nervous system. Messages, schedules, app arrivals, file changes, turns ending. The
  [wake vocabulary](skill_manifest_spec.md#wake-signals) names them. The same `PartWakeCoordinator` observer also releases MY QUEUE
  intentions waiting `on <signal>`, sharing the parts' file watch index; no second watcher. [Intentions](INTENTIONS.md#moments) owns that contract.
- **Keeps the one clock** (`DeskCore/OneClock/OneClock.swift`): part schedules, watches and scans, helpers and MY QUEUE's moments are
  its saved declarations, each due time owed to its registered owner until the owner's own record takes it, and one missed while quit offered once. The clock never
  decides that the agent thinks. [The one clock](INTENTIONS.md#the-one-clock) owns delivery; every other sleeper is in the
  [timer inventory](../script/timer_inventory.tsv).
- **Attends**: every change the agent's attention takes in is one form, a happening, posted through one intake and written once in the record. Owed
  happenings open a thought at once; the world and the agent's cares moving are weighed by the agent's own turn program and gather as drive in the
  continuity field ([as built](#phases-3-and-5-as-built-11-05-attention)). The stem records, feels, sums and ignites; it never thinks.
- **Gates effects**: Trust, approvals, cards. The immune system.
- **Reads installed app anatomy** through `app.anatomy`. The stem returns
  bounded, untrusted app metadata, saved chrome evidence and passive permission
  status without launching the app or asking for a grant. [Senses](SENSES.md#the-native-world)
  describes the probes.
- **Opens app-specific URLs** through `host.app.openURL`. The stem checks declared reach and binds the URL to the unique installed match for the stated
  bundle ID using the checked URL declarations that also serve `app.anatomy`. Malformed declarations prevent dispatch. Live dispatch goes through Trust.
  [The manifest](skill_manifest_spec.md#execution-and-ownership)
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
  peer-steered turns remain refused; permanent deletion requires the user's tap by declared class. The decision never guesses an authorizing
  row: where the exact authorizing message cannot be established (a joined message, missing open-turn or execution evidence, a turn that started
  other calls, a checkpoint resume), it refuses until the user taps or sends a fresh message. A message decision is the agent's judgment on the
  user's authenticated message, not proof of the user's intent. Every ask the user gets is one card, the matter's Inbox row, drawn the same in chat, Inbox,
  iPhone and Telegram. The agent and the user shape the appearance.
- **Reaches the world** for parts: the model, files, the Mac's nerves, network, programs, keyring insertion at granted destinations, Calendar/Reminders/Contacts, transports and stores. Reply redaction has the [manifest's encoding and stream-prefix limits](skill_manifest_spec.md#secret-insertion-and-redaction).

The stem has no features and no opinions. Every feature NativeAgent has today is either a part, or stem reach a part draws on, or deleted.

## What falls out, with nothing special-cased

- **Growth:** the agent keeps what it works out by hand repeatedly, and its part carries what its mind only repeated, inside the same turn. The stem meets the turn's hand work against the bounded familiarity record (`FamiliarLines`); a first meeting is only recorded, and a later one yields one note for the next model call ([Habits H3](HABITS.md#h3--keep-what-repeats-not-what-happened-once)). Keeping the route with `ability.save`, revising the part the agent worked around or looped, or keeping nothing is one of the agent's acts in the work. There is no private call after the reply. Under Full Mac a newly kept part is live at once; its first real run is its proof.
- **The agent's hands report what they did:** an act checks its own effect using
  the surface's reader. `page.show` names the mounted page and item it read.
  A foreground restore in `mac.act` reports the process and focused window
  read after restoration. A Chrome wait returns its page, and a direct menu
  press returns its screen. A sequence of `mac.act` steps is one movement: each
  step reads the window it leaves, a step whose effect stays unconfirmed stops
  it there, and a step that says what it waits for (`until`, a few seconds at
  most, while the act holds the hand) waits for that text on the movement's one
  window before the next; that window closing or giving way stops it. See [receipt evidence](ONE_DOOR.md#authority-and-receipts).
- **The window shows where the agent's attention is:** each call that worked, every step of a batch or a script included, names its place
  from its own declaration, the action's page and the thing its declared subject names there (`AppActionBinding.faceLink`, on the call's
  trace end). The turn's last such place becomes its attention when the model next speaks, so the record (`TurnFace.nowOn`, one per running
  turn, any door's turn the conversation shows) moves at most once a model round. The window follows it quietly, never brought to the
  front, once per place a turn (`FaceFollows`). The user outranks it: a place the user picks, or typing, keeps the window there for the
  rest of the turn, and a move already on its way lands nowhere. The agent's own page show holds the same way. "The window follows me" in
  Settings is the switch, for the user or the agent. For an optional move off the starting page, the window uses
  [the same presentation memory as Screen](MEMORY_SYSTEM_MAP.md#what-my-hands-learned). A missing reading for
  this connection skips the move. Loading it does not replay the move.
- **Effort is felt:** the stem measures what each turn took (model rounds, tokens, minutes, the longest stretch of one call repeated). The agent's after-turn mind reads it as one line beside the exchange, so a slog or a breeze moves a care about its craft the way a lost game does; its parts' records keep the rounds per use; the practice note names a looped call's stretch.
- **Craft:** the agent's turn gets up to 900 characters about its matching or explicitly named parts, with their [call forms](ONE_DOOR.md#one-door-every-action) and marks for parts never used or used once. Parts that wake themselves appear as one count. A part that only stays resident can appear when it matches or is named. A part already shown in the working set appears again only when its row carries a last-run problem.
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
1. **The stem learns the form, and the agent's turn is the first part.** The turn runs its installed current revision, seeded from the bundled `turn.js` if absent.
2. **Hands.** The integrations become seed parts, one at a time, Swift deleted as each proves.
3. **Noticing.** What nobody asked about is weighed by the agent's own `weigh` and gathers until it is worth a thought ([Attention](#phases-3-and-5-as-built-11-05-attention)).
4. **Learning by use.** Gated runs project as `learned.use`; repeated hand work reaches the agent as a practice note inside the turn ([Habits H3/H4](HABITS.md#h3--keep-what-repeats-not-what-happened-once)).
5. **The agent's world, live.** Every source posts a happening; senses keep the world fresh; the agent's thoughts are one mind stream.
6. **Faces.** The agent's interface as parts it shapes: any part with `face.page` is a page placed by the agent's layout, and the stem draws the user's levers beside every face.
7. **Mind, and sleep that rewrites the body.** Housekeeping, dreams, reflection, organism policy as parts, each under a judge whose evidence we define first.
   `native-turn-digest`, `native-dream-cycle` and `native-field-repair` shape their judgments from evidence Swift has redacted; the stem
   verifies each return before crediting the run and owns every write: diary, care and self settlement, approval-gated GROWTH, field commits.
   Promotion stays an awake decision. [Cognition wiring](COGNITION_WIRING.md), [Surprise](SURPRISE.md), `DreamPart.swift` and
   `FieldRepairPart.swift` own the details.

## Decisions

1. **The name:** part for anything the agent runs as its own program (senses, its turn, what it grows). What the agent grows is called an ability.
2. **The agent's turn first:** `abilities/turn.js`.
3. **Mind as parts (phase 7):** the agent changes it through Trust. The agent can write its persona directly under Full Mac, while REM→GROWTH proposals stay approval-gated ([NORTHSTAR clause 1](NORTHSTAR.md#clause-1--one-mind-alive-means-convergent)).
4. **Repair:** the agent's own failing turn program is set aside and replayed under the recovery contract above, with repair owed to the agent; other parts keep their version and owe repair at its cause.
5. **Seeds:** the app reserves the shipped catalog's ids and `native-` for its own parts; `ability.save` refuses new parts taking those ids, but permits revisions of installed parts, including shipped ones, under normal admission. Future seeds use `native-`. A part the agent has not edited follows the shipped one: a seed, or a version the agent keeps that is the shipped part, sealed as a seed when kept and replaced in place by the seed at launch. It follows the changed complete authored contract, including header and dependency changes, and the agent is told of each change. Changed seeds retain the displaced version and off switch; installation preserves any edited version, telling the agent once of each shipped version beside it. The turn shares this sealed seed path at launch, missing-turn creation and throwing-turn recovery; the agent's own revision stays authored even when adopting shipped code. Persona, guidance, memory, diary, Desk and settings remain outside it. `NativeAgentEngine+LaunchSeeds.swift` runs it; the [manifest spec](skill_manifest_spec.md) owns the exact comparison and admission law.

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
without a card (`PartWakeCoordinator`). Home reads retained refused runs and their own run times from
ability accounting. A trusted agent's signal carries the user's authority. Every `app.*` from the run passes that chain. An effect that needs
approval raises one card through the AttentionRouter with the part named as the asker. A live part's authored host call waits if it has an executor and no
hand-back. Its watchdog pauses, including through quiet hours, and a decline returns a refusal to the waiting call. Anything the run brings to *the agent* is a happening through the one `Attention`
intake. `home.arrive` posts a `world` line for the agent's turn program to weigh. A resident part that returns
`needs_me` on a [held wake](skill_manifest_spec.md#wake-signals) asks for judgment through an owed `body` happening.
Both keep the run's peer provenance. Attention opens thoughts through the mind stream.

**3. Learning by use leaves a record.** Headers preserve arbitrary `choices`/`learned`. The registry projects observed gated-run counters as `learned.use`.

## Reach

Socket paths require `network` and exact `reach.readPaths`; the [manifest](skill_manifest_spec.md#secret-insertion-and-redaction) owns the data-root fence.

App URL writes require `app_write:<bundle_id>` and `app_url:<bundle_id>:<scheme>`.
Shell-level bundles and schemes additionally require `shell`. The host checks these declarations at the call and uses the originating turn's Trust gate.

AX queries require declared app read or write reach for the bundle, or an active, declared screen watch for its exact window and region. Trust Full Mac
Accessibility authority and the macOS Accessibility grant apply to both routes. A watched window keeps its accumulated masks under either route.

`PersistenceCore/Credentials/Keyring.swift` stores secrets; ProviderRouting owns sign-in and renewal. A fetch or event-stream open the service answers 401 renews its sign-in secret once and is sent again. A credential a service hands back to a request carrying a granted secret (`keep`) goes into the keyring under that secret's own destinations, never to the part, and leaves with it. The broker inserts `{{secret:<name>}}` only toward granted hosts/programs under `secret:<name>` reach. The [manifest](skill_manifest_spec.md#secret-insertion-and-redaction) owns insertion forms, redaction limits and read/effect classification. `host.program.*` uses `shell` reach, the ordinary shell launch/access/sandbox path and streaming stdio; each use is rechecked. Resident resources share one held broker until closed, off, replacement, drop or quit, surviving failed runs. Arrivals raise `held`; launch raises `resumed`; program/connection reads share a shape, and `network.connect {path}` reaches a local socket.

`host.network.websocket` and `host.fetch.sse` go through that same broker; the [manifest](skill_manifest_spec.md#fetch-and-streams) owns their transport and secret rules.

The grant is `card.request {kind:"api_key", target:"secret:<name>", hosts, programs, sign_in?}`; programs bind to their executable files. The card shows the whole grant, including where already kept; the keyring stores exactly that. `replace:true` asks again, `only:true` narrows with the removed reach shown, and `remove:true` asks the user to delete it.

When the agent needs to reach MCP, it grows a resident ability from the server's docs. Its sign-in names the server's address as `sign_in.resource` (RFC 8707), which goes with the authorize, token and renewal requests. NativeAgent offers an MCP door for other agents, and `web.search` is native.

The agent grows an ability for a service when asked, requests its key on a card, and can schedule or signal it.
Connectors shows keyring metadata—name, destinations, account and grant time—with **Forget**, beside Slack and Telegram.
**Forget** revokes the grant without waiting for an in-flight renewal and invalidates earlier sign-ins for that name.
Slack's Socket Mode door retains its tokens and reply calls.

## Part boundaries

Hands and faces share these boundaries.

1. **One call shape.** `part.call(id, input) → {ok, value} | {ok:false, error}`: bounded immutable JSON in, the part's version pinned when the call starts, a typed JSON result out, cancelled with its caller (the Stop law: the caller's settlement still runs). A part returns what it decided; the native domain that owns the truth commits it in its own transaction. No integration bus, no second state store.
2. **A face is the part's projection.** `face(input) → typed rows/sections`, computed when its sources change (never from inside view rendering), successful projections reused for the same selected part version and input regardless of source epoch, published through `LatestRead`, drawn natively on Mac and iPhone. The native producer masks input by exact content before projection admission; unchanged content reuses its mask. An explicit subsequent read retries a failed projection; no polling is added, with one admitted interval: a live face's read declared with `every` (5 seconds or more), for a source that tells no event, held on the one clock and alive only while that face is on screen ([the face pane](ONE_DOOR.md)). A live face's other reads move on a signal, a file change, or the page coming back into sight. Unavailable, failed and owed are the stem's words beside the face, never the part's prose.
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
for recoverable declaration errors. The repair keeps any supplied source with its
author and passes through the ordinary save and keep decisions when submitted.

Native owners and authenticated transports use `NativeAgentEngine.withPartDoor`:
the engine's ordinary gated dispatcher, with the originating work identity and
resident approval session, binds `AppActionEnvironment.withAuthoredProgramHost`.
Every caller supplies one TurnEnvelope (Telegram keeps its authenticated envelope) and its existing approval filer when
needed; Desk clicks retain their checked routing snapshot and local-click filer.
That is the same host binding reached by a turn or `PartWakeCoordinator` dispatching
an authored action; the Tools page uses it when keeping a part. Native
connector calls pass their engine's data root through to the snapshot owner.
Codex journal/handoff reads and redaction stay native; their text never enters
a part.
`reminders.due_today` and its connector entry share `due-reminders` in the requesting engine's data root.
The part splits one native reminder snapshot at the start of the Mac's local
day into `overdue` and `today`, each with its own count and cap, so nothing
disappears into a combined cap and no offsets are combined from fresh reads of
a changing list. Readers require both groups; a missing or unreadable group
stays unavailable. `Resources/abilities/due-reminders.js` owns the shape.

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

Bundled weather (`Resources/abilities/weather.js`) without `place` uses
`location.read`: a device fix with its source and age, or the checked profile's
saved `home`; with neither, the location stays unknown and the read says why.
`mac.location`'s waiters (`MacLocationReader.swift`) honor the caller's Stop and
deadline before any permission card.

The Desk notify loop binds that same door as `background:desk_notify`; an
explicit unmute inherits the already-bound door of its user or turn. Both call
the editable `desk-notify` seed over `DeskNotificationRead`'s frozen native
facts; the part proposes, and the native Desk owner (`DeskNotify.swift`) keeps
consent, ceilings, quiet hours, delivery and stamping. A per-item nag spends
its window when the router confirms delivery or durably holds the notification.
An automatic mute-expiry digest opens the next window after confirmed delivery.
Desk item announcements are stamped after confirmed delivery. A one-time
announcement keeps the same matter through item edits. A rejected door stays
eligible for the router's launch, network, and configuration recovery.

Desk registers its file and matter observers before the startup reconciliation.
That reconciliation covers the initial Inbox reading. Only later matter changes
or recovery from a failed load request another visit through that observer.
Clock changes and quiet-hour deadlines keep their own wake paths.
No part runs under either lock. Unreadable settings or an incomplete Desk feed fail the read,
never become empty inputs. Seeding adds no wake or schedule. `desk.nag`'s
consent, ceilings, quiet hours, delivery and stamping. A nag settles only when a
channel accepts the notification or the router durably holds it. No part runs
under either lock. An unreadable mute date counts as unmuted. A structurally unreadable
settings file or incomplete Desk feed fails the read. Seeding adds no wake or schedule. `desk.nag`'s
`proposal` action previews the part's proposal with no commit or delivery.

`home.arrive {line,event_key?}` is a part's way to the agent: the line becomes a `world` happening on the door `part:<id>`, its key scoped to the
calling part (the same line is one happening a day unless the part supplies its own `event_key`), written once in the record (`AppToolExecutor+HomeArrive.swift`). Peers that steered the part's run travel with the line, so the thought
that reads it carries their authority, never more. The door judges nothing: the agent's `weigh` gives the line its worth, and worth that gathers on
what it means opens a thought ([as built](#phases-3-and-5-as-built-11-05-attention)). A record that cannot say whether the occurrence is known files
nothing and says so. A new arrival reports success after Attention confirms the commit.
If confirmation throws, the receipt reports failure with unknown effects. The notice seed supplies its own occurrence key.
Notification and Desk publication remain with their native transaction owners; this layer adds no publication store or domain feature.

The morning brief's checked native source packet reaches `native-morning-brief.js` through
an admitted call; the part selects evidence, thinks and returns a proposed card, naming
any unavailable source. If the agent wants a brief later, it binds its own
`queue.add` step to that part. It has no clock owner, config file, defaults seed,
trigger switches or fire action.

## Practice becomes a part

The practice note inside the turn is the one crystallizer. It rides the agent's next
thought on a later meeting of hand work, including fresh reads, through the bounded
familiarity record. The calls can match a whole read sequence or distinguish the
beginning of a completed operation of an active authored part. That part can reach
the agent while work remains. The agent decides whether to reuse it or make a sibling.
[Habits H3/H4](HABITS.md#h3--keep-what-repeats-not-what-happened-once)
owns the gate and trace.

Abilities carrying embedded tape fixtures follow their
[validation and admission contract](skill_manifest_spec.md#tape-fixtures):
their exact version replays before it can be kept, preserving recorded
origin. Replay proves those examples only.

## Every loop a line

One job socket serves every worker, including the agent itself. `agent.job {agent: "self", brief,
instructions?, as?, provider?, model?, effort?, from?, result?, done?, desk?}` starts a **line of the agent**: a turn of the agent's in its own work
conversation (an own-work session named by the job), admitted through `TurnAdmission` like any
turn, with the brief as the arriving message and the same turn part, tools, Trust and present.
`agent.read`, `agent.cancel` and `agent.jobs` treat it like any job, and its ending arrives as
a `returned` happening in the conversation that started it, carrying the line's answer. A turn in that
conversation can wait for its lines without sleeping (`agent.read {await_jobs}`); the line's return
still wakes it when the line ends, unless the agent already read it whole with `await_with` in an
unsteered turn of that conversation; a duplicate can still arrive. Several at once is just
several jobs: that is the agent's swarm. `instructions` write who a line is; they stand in place of the agent's
persona text and nothing else about the agent changes. A line is shaped at birth: `as` makes it one of the
agent's saved helpers doing this job (the helper is who has learned, the line's conversation the understanding
it continues, the job what it owes), with the helper's current words, notebook and pinned model and the agent's
whole turn; `model` and `effort` pin its mind without a helper; `from:"here"` bears it knowing the conversation
it was commissioned from, as it stood at that moment; `result` asks for its answer in a schema, read back as
`value`. A line carries the starting turn's limits (peer
steering, file access) and raises the same cards the agent's turn would, in its own conversation.
The live commission can carry task elevation; a relaunched line or a turn reading
its return cannot. An ended line is continued, never reborn: `agent.job {agent: "self", continue,
brief}` from the conversation that started it gives the same line its next turn in its own
conversation, keeping what it was born with and narrowed by the continuing turn's limits; a working
line is waited for first. A helper bot is not a line: it stays its own
mind, and keeps what it learns doing its work in its own notebook (`bot.learn`), which is in
front of it every time it works; a line `as` a helper is the agent's turn with that helper at work, not
the helper's own loop. [Agent communication](agent-communication.md#jobs) owns the socket's contract;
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
- **Owed opens at once.** `returned` (work coming back: jobs including live Codex and Claude Code sends, contact replies, settled Desk waits, helper results), `moment` (a time or condition the
  agent set) and `body` (an organ of the agent's asking) are record obligations to `conversation:<route or mind>`. A `returned` with a route continues
  the conversation that started the work (`MindStream.returnTo`); the rest open a thought in the agent's mind stream (`MindStream.think`).
- **The rest is weighed by the agent.** A `world` happening (what nobody asked about) or a `self` happening (a care of the agent's moving) is given
  to `weigh(h, felt)` in the agent's installed turn program, run on CPU. Its worth lands as `drive` on what it touches, fades on that node's time,
  and at one ignites a thought that drains it: no tick, no timer. Inner life and **Keep thinking in the background** both govern unsolicited
  weighing and ignition; inputs wait while either is off. A failed thought returns its payload with drive zero; Stop keeps both. Membership that
  cannot be checked refuses the claim with repair owed, never invented. `NativeCognitionRuntime+Attention.swift` runs it; the
  [manifest](skill_manifest_spec.md#weigh) owns `weigh`, `felt` and the `notebook` effect; [Subconscious](SUBCONSCIOUS.md#attention) owns the field's side.
- **The mind stream** is one conversation of thoughts (session `mind`, title "Thoughts"), never replayed as history; one thought at a time. A clean
  silent completion is valid: with no act, the thought records `empty` and teaches its no-op class; provider failures stay failed. A thought
  owes nobody words, so once its acts land cleanly it may end on its learned [closing](SURPRISE.md#the-law) without another model round. A
  [declared cause](INTENTIONS.md#declared-pursuit-waits) or the
  [end of a pursuit's last step](INTENTIONS.md#when-the-last-pursuit-step-ends) keeps its own admission, and an ordinary queue moment still owed and held by no thought is re-offered
  ([moments](INTENTIONS.md#moments)).
- **Sources** (phase 5): sense news, the day line, the front app, a part's `home.arrive`, `app.installed`, presence and the user's hand are `world`
  (what the user changes by hand on a page, on the Mac, the phone or Telegram, is a line on the door `hand`, in the words a card would use;
  answering a card is not one, since the answer itself returns to the agent); contact health,
  apps the agent opened, agent discovery, a resident part's request for judgment on `held` and the turn program's swap-back are `body`.
  A care's pressure rising through `CognitiveSubstrate.careReleasePressure` posts `self` once per rise, except for
  [movements from mind-stream exchanges](SUBCONSCIOUS.md#a-thought-about-a-care). Watches and scans post news to the agent's attention; neither tells the user.
  The hour is a presence opportunity weighed by the agent's turn program ([Subconscious](SUBCONSCIOUS.md#the-hour)). Part signals still reach
  parts through `AbilityStore.signal`.
- **Sleep** is a doorway: attention's [night sense](SUBCONSCIOUS.md#attention) (or `mind.sleep`) runs the dream inside `MindStream.night`, always on the mind's own turn: a request only starts the night, and the asker's turn steers none of it; while it runs owed happenings still open
  thoughts and the world waits unweighed. After the dream the stem reads the night on CPU (`EngineSleep.night`, `EngineSleep+Night.swift`): it
  closes and reconciles trials under the [trial contract](skill_manifest_spec.md#live-trials) and folds each version once; each dream the night publishes
  is thought in a dream thought of its own, without waking the mind, before any thought that reading asks for. Unrepresentable accounting is a
  named gap, never a zero count or verdict, and elapsed age cannot veto a turn revision. Waking weighs what waited, once.
