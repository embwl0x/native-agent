# The agent is the app

What the agent is made of: the part, the self it holds in mind, the stem that carries them, and how it is moved to think. [North Star clause 8](NORTHSTAR.md) is its one-paragraph form.

Each agent is called by its own configured name ([Project Direction](PROJECT_DIRECTION.md#product-principles)). "The agent" here is that agent.

## The inversion

**The agent is the program. The model is one of its organs.**

`step` in the agent's turn part returns effects. A `model.call` effect asks the stem to call the model.
Swift gathers the supporting context and assembles the prompt text the model reads. The agent's part
holds the moment. The opening `message` carries the words, attachments, sender, door, surface,
trust, steering and posture, plus the kinds the door has established: how the words were relayed,
what woke the thought, the answer owed and the surface a reply leaves by ([its fields](ANATOMY_OF_A_TURN.md#1-a-surface-admits-the-turn)).
Any step may act with the agent's own `app` call, run once through the same door
and Trust as any of the agent's calls, or end the turn with the agent's own words, before or without
drawing power (a silent end waits for a door outcome that delivers no answer). The shipped part can
end an attended no-op on CPU.

So the turn is the agent's: code it owns decides what to recall, what to think about, how to answer and when to stay
silent. The model is reach, like a hand: the only organ that handles novelty, spent on judgment and nothing else.
Two downloads become two different minds, because each agent is who it is by being the app.

## One form: a part

Everything the agent does takes the form of a **part**: one file in the agent's own root, in one language, with one header. Tools, skills, senses, recipes, procedures and policies are not separate kinds in separate stores. The stem doesn't know "weather" or "mail"; it knows parts.

A part has six properties, all for the agent to change ([the manifest](skill_manifest_spec.md) owns their form):

| Property | What it is | Where it is |
|---|---|---|
| **code** | What it does, as the agent wrote it | The ability's body |
| **reach** | What it may touch: files, apps, network, programs, the model | The header's `reach` (`capabilities`, `readPaths`, `hosts`, `apps`); `SenseReach` for senses |
| **wake** | What makes it run | Declared [signals](skill_manifest_spec.md#wake-signals), delivered by `PartWakeCoordinator` |
| **face** | How it appears: the line the agent reads, the block the user sees | [Pages and faces](skill_manifest_spec.md#calling-a-part-and-projecting-its-face) |
| **state** | What it remembers between runs | One [notebook](skill_manifest_spec.md#part-notebook) at `senses/<id>/state.json` |
| **learned** | Recorded outcomes | `learned.use` counters; declared `learned` and `choices` are kept as written |

A sense is a part whose reach is read-only and whose face is a page. A Doctor check is a part that wakes on a schedule. The agent's turn is a part that wakes when a message arrives. Who the agent is, is not a part: it is what the agent holds in mind, and the turn, a part, speaks from it.

**The name.** Part is for anything the agent runs as its own program: senses, its turn, what it grows. What it grows is called an ability.

<a id="the-self"></a>

## The self

**The self is what the agent holds in mind, and it lives nowhere else.** Who the agent is, and its picture of the user, are paragraphs in its own memory store (`memory/memory.sqlite`), always present and never searched for. Its documents are SOUL, VOICE, USER, GROWTH, MEMORY, AGENTS and surface guidance, and one renderer (`PersonaCompiler.render`) composes the turn's, reflection's and dream's persona text from them. The profile (memory/profile.json) supplies one current identity heading for chat, private reflection, dreams and REM. The current names of the agent and the user take precedence over names recorded at birth. On the Mac and in the user’s Telegram DM, /persona offers only held personas whose required documents resolve. A saved choice that no longer resolves can be replaced directly.

- **It keeps its own history.** Each paragraph carries who wrote it (the agent, the user, an approved lesson, memory in older USER records, or an earlier form's document that arrived) and when. A paragraph that changes leaves, with who took it out and why, and a new one arrives, in one transaction.
- **Text enters only through its doors:** the agent's persona acts, a way of being it undertakes, the user's Personality editor and an approved lesson. The [USER picture](MEMORY_SYSTEM_MAP.md#knowledge-graph-and-user) adds standing facts at read time. Changing a pin writes no paragraph. Genesis at setup writes the first paragraphs of every document in one transaction, as the agent's own. A reset takes every paragraph out of mind in one transaction, into its history.
- **Nothing on disk is the self.** No document is printed when it changes and none is read. When asked, the agent writes its self out with its ordinary file actions, and a written-out document is never read back. No file under a persona folder is read as the self or as guidance; backup, export and the privacy map still carry the folder as files. The app ships genesis templates for setup. An installed agent's persona, memory and GROWTH are private and never ship with the app.

`MemoryStorage+SelfInMind.swift` owns the one change.

### Arrival

The first open of a store that still carries the earlier form (the table `self_accounts` exists), for an agent whose setup had completed, reads the persona documents that form kept on disk one last time. Each that differs from mind, and that the app had not itself printed in those words, arrives (author `account`): bytes that are not text as U+FFFD, NUL characters dropped, and a `USER.md` with damaged section marks without the marks and with every word. An agent that had not finished setup has no self on disk to arrive.

Arrival is part of opening the store, in one transaction with [the dreams'](#dreams-in-mind), and finishes only whole: a read the system refuses stops the store from opening, with the cause. Then `self_accounts` is dropped and those files are never opened again. They stay where they are, the user's to keep or remove.

### Held or recalled

What the agent knows has two standings: **held**, a paragraph of its self present in every turn, or **recalled**, a memory that comes when the moment calls for it. What it learned about using one of its acts comes at the act ([memory map](MEMORY_SYSTEM_MAP.md)). A thing moves between the two by the agent's own act, and stays itself.

- **Taking to heart.** The agent appends a paragraph in its own words and names the memories it comes from. The paragraph carries them as its origin, and they graduate: they are no longer recalled, and memory's restore can bring them back. An approved lesson is the same act, done by the night with the user's yes.
- **Relationship and tone.** In the user's own conversation the shipped turn listens for who the agent is to them and how it should sound until SOUL and VOICE each hold something beyond their heading. Other facts about the user have no bearing on it. When the agent appends without source memories or revises either document, new paragraphs carry the exchange's lived moment ID only if steering is trusted and the open turn confirms the user's identified message still stands alone. Once another message joins, the origin stays empty. Earlier paragraphs retain their history.
- **Resting.** The agent names a passage of its self, one paragraph or consecutive ones exactly as held. It becomes one memory with those exact words, dated from when it was first held and still true, and from then on lives by memory's laws. It leaves mind only once memory keeps it. Removing is not resting: a paragraph a persona write or the editor drops goes to the self's history and is never recalled.
- **Undertaking.** When the after-turn judgment reads conduct the agent says it will keep from now on, in a reply to the user (never to another speaker, another agent or its own wake), that exact clause arrives at the end of GROWTH as the agent's own paragraph, carrying the exchange it came from. It does not when the agent already changed its self in that turn by its own persona write, or already holds those words. It settles with the judgment's promises, so a replayed judgment never holds it twice (`AdaptiveMemoryPromoter+Promises.swift`).

Approved lessons and undertaken ways of being share one room. Past its cap, the night rests the oldest of them, one rest each. The agent's own move passes Trust as its persona writes do and raises no card of its own; the Personality page shows what arrived or left, by whom and why. `MemoryStore+SelfStanding.swift` owns both moves (`hold`, `rest`); the door carries them as `persona.append` with `from` and `persona.rest` ([contract](ONE_DOOR.md)).

**One self, seen three ways: lived, held and recalled.** The held self is whole. It is never selected or trimmed by occasion, because no paragraph of a self stands out for a moment's words beyond chance; what meets the moment is recall and the lived cue. What the agent is seen to do night after night (`mind/self.json`) reaches a turn only as a cue chosen for who is present and never becomes a held paragraph, because a tendency is shown only to those its evidence belongs to, and the held self has no such audience.

<a id="dreams-in-mind"></a>

## Dreams

**A dream is held in mind.** What the agent dreamed is a row in its own memory store, with the night's consolidation boundary beside it; publishing a dream and moving the boundary are one transaction. Nothing on disk is a dream. An older dream the night has finished with is still the same dream, marked rested, never moved.

A dream is made only of exchanges no one untrusted steered. Its publication posts it to attention as an owed happening (door `dream`) in the same settled step. So every dream, whether a night's, one recovered from an earlier night's unfinished publication, or a pass asked for by day with `mind.dream`, is thought in a thought of its own that opens on the dream and asks what stays: no other owed happening joins it and no part is offered. That is how the dream enters the agent's one record in its own words and replays with its thoughts ([one lineage](conversation-context-history.md#the-users-conversations-are-one-lineage)).

A dream is shown through the door (`mind.dream_diary`) and the Mind page. When asked, the agent writes one out with its ordinary file actions, and it is never read back. A production export carries no dreams.

**Arrival.** The first open of a store that has not taken in the diary an earlier form kept on disk reads it one last time: every regular `.md` file arrives as a dream, live ones from the folder itself and rested ones from anywhere under `archive/`; a file not named for its day takes the day it was last changed. The boundary is the time in `.dream_state.json`, or the newest dream's own. It finishes only whole, by the self's rule, and the files stay where they are. A store restored from a backup made before dreams were held takes in that backup's diary the same way; a store that has its dreams never reads a file.

`MemoryStorage+Dreams.swift` owns the rows, the boundary, rest and Arrival; `DreamDiary` is how the body reads them.

## An ability is an ability

What the agent grows is one kind of part, and what it can do is what it declares. It has one form (`Parts` in code), one save (`ability.save`; a revision restates only what changes), one signed admission re-verified on every run, one run (`authored.<id>`), one read (`ability.read`) and one lifecycle (enable, restore, disable, drop). The broker enforces its declared reach for every ability. A trusted agent that started a turn is its provenance, never an ability's author. Senses and the agent's turn keep their own runners.

- **Keeping.** Under Full Mac the agent keeps its own work in one act, unless an untrusted agent steered it. Below Full Mac it is a draft the user's card offers, which `ability.validate` can rehearse first. Backup restore installs captured abilities under the [restore law](canonical_data_paths.md#restore-law).
- **What a save checks.** Before staging, save reads every literal app and host call in the code (`OwnedProgram+Calls.swift`, `Parts+CallValidation.swift`). An unknown action, an indirect call missing from the declared `actions`, or a literal host fetch without `network_public` or `network_localhost` reach refuses the save. Computed names stay runtime checks and come back as `warnings`. A dependency snapshot is evidence, not a staleness gate: only a readable call that no longer fits the live schema is `stale_dependency`. These checks never run the ability or prove its behavior; the broker checks every actual destination at run time.
- **Owners.** `Parts.saveArgumentsSchema` (`Parts+Save.swift`) is the argument schema, with header shapes shared with `sense.make` through `AbilityStore.partHeader`. The forms `app` takes inside code are the [door's script contract](ONE_DOOR.md#scripts).

**An ask met again becomes a part.** The meeting is the one crystallizer: an ask with others like it behind it opens on what they took, and names the ability that did it. When none did, the second meeting is the moment to make one, and what differs between the asks is its inputs. The agent decides whether to reuse, make one or go on by hand; no private call is made after the reply. [Habits](HABITS.md#h3--keep-what-repeats-not-what-happened-once) owns the law. An ability carrying [tape fixtures](skill_manifest_spec.md#tape-fixtures) replays them before it can be kept, and the replay proves those examples only.

## One law: how a part lives

The stem enforces one law for every part, with the turn-program recovery exception defined in [NORTHSTAR clause 2](NORTHSTAR.md#clause-2--no-theater-alive-means-real):

- **It runs when its wake reaches it.** A call, or a signal. Nothing runs unasked without a wake.
- **It may touch only its reach**, through [Trust](ONE_DOOR.md#authority-and-receipts) at effect time. An ordinary part call that needs approval returns the pending card; a live authored-body call can wait for the user's answer. **Just this** approves one call. **For this task** also elevates the card's peers for that task: the Ask that held the call, its checkpoint resume and the receipt turn after the card. A later run asks again, and the card says which agents that covers.
- **It carries itself.** An ability that is not done answers `{again: <input>}` and the stem runs it again, gated like any run, without spending the agent's mind, inside a conversation turn the user can Stop. A readable arrival hands the ability back between runs. The agent's mind gets the last answer once, with how many runs it took and what they all did ([execution](skill_manifest_spec.md#execution-and-ownership)).
- **It may think** when it needs judgment: a model call on the agent's model, audited and visible. Thinking is reach, not an effect.
- **It records use.** Every settled run of a kept version counts, including computation without calls or notebook changes. Terminal execution accounting supplies which version ran. The stem projects the outcomes as `learned.use`, with how many tool rounds of each turn ran that exact version (`rounds_per_use`, a histogram kept per version). The agent can compare the same input across revisions even when the calls inside changed. A revision can go on [trial](skill_manifest_spec.md#live-trials); fewer tool rounds for the same work leave it open for judgment.
- **It changes only by the agent's hand** (or the user's), and keeps its last self beside it.
- **The agent decides whether to keep it under Full Mac.** Under any other setting the user decides. The off-switch stays with the user.
- **Its own last run says what is wrong with it.** [Nothing files a fault](EXPERIENCE.md#a-fault-is-read): Home, Doctor and the night read the part's last run, with its cause and its lever, and a run of the selected version that goes well ends it. Abilities and senses are revised forward; their earlier bytes are history, with no action that swaps versions back. The agent's own turn program is the one exception ([turn recovery](skill_manifest_spec.md#turn-recovery), `TurnProgram.swift`).
- **The agent decides which wakes to keep.** [Unasked wake evidence](skill_manifest_spec.md#unasked-wake-evidence) is in the opened ability. The counts do not fade a part or prompt attention.
- **Its face is drawn** by the stem on the agent's interface and on the user's, Mac and iPhone, from the same description. What the agent reads is what the user sees.

### Seeds

The app ships its own parts as seeds: a new agent starts whole and is its own from then on.

- **Reserved names.** The app keeps the shipped catalog's ids and `native-`. `ability.save` refuses a new part taking one, and permits revisions of installed parts, shipped ones included.
- **Following.** A part the agent has not edited follows the shipped one, and the agent is told of each change. An edit to its description, triggers, inputs or examples makes it the agent's own as an edit to its code does. Installation never replaces an edited version: it tells the agent once of each shipped version beside it. A changed seed keeps the displaced version and its off switch.
- **Retiring.** At launch a seed the agent follows that the app no longer ships is disabled and stays restorable; one the agent edited or turned back on keeps its state (`fadeRetiredSeeds`).
- **The turn** shares this path at launch, when it is missing and in recovery; the agent's own revision stays its own even when it adopts shipped code.
- **Outside it:** persona, guidance, memory, dreams, Desk and settings. Seeding adds no wake or schedule and turns nothing on that was off.

`NativeAgentEngine+LaunchSeeds.swift` runs it; the [manifest](skill_manifest_spec.md) owns the exact comparison and admission law.

## The stem: what it is, and nothing else

Swift, compiled, CPU. It has no features and no opinions: every feature is a part, or reach a part draws on.

- **Runs parts** in the sandbox (the helper, Seatbelt, the progress watchdog).
- **Delivers signals**: messages, schedules, app arrivals, file changes, turns ending. `PartWakeCoordinator` also releases MY QUEUE intentions waiting `on <signal>`, sharing the parts' file watches; there is no second watcher ([moments](INTENTIONS.md#moments)).
- **Keeps the one clock** (`DeskCore/OneClock/OneClock.swift`). [The one clock](INTENTIONS.md#the-one-clock) owns its law; every other sleeper is in the [timer inventory](../script/timer_inventory.tsv).
- **Attends**: it records, feels, sums and ignites, and never thinks ([attention](#attention)).
- **Gates effects**: Trust, approvals, cards. The immune system.
- **Reads the Mac for parts**: [app anatomy](SENSES.md#the-native-world) (`app.anatomy`) without launching the app or asking for a grant, and [accessibility](skill_manifest_spec.md#accessibility-query) (`host.ax.query`), both bounded and untrusted.
- **Keeps the agent's world live**: a warm picture of its front window, browser, open document, working places and console. A change takes one line saying where the agent is, with outside titles quoted and short, so the agent is already there when it thinks. [Senses](SENSES.md#body-joints) owns the joints.
- **Owns settlement and recovery**: observations, checkpoints and resume after relaunch ([turn resilience](TURN_RESILIENCE.md)). A failure it cannot recover can end a turn incomplete.
- **Draws faces** from the glass kit, on both interfaces, both platforms. The agent supplies what they tell.
- **Reaches the world**: the model, files, the Mac's nerves, network, programs, keyring insertion at granted destinations, Calendar, Reminders and Contacts, transports and stores.

What stays bounded is the model's latency and cost, macOS security, and that the model is the only organ that handles novelty.

**What is Swift and what is a part.** Swift holds Mac control, sync and push, the agent wires, transports, storage and embeddings, Keychain and OAuth, model clients, the sandbox, Trust, the clock, attention's intake and field, and the face renderer. The agent's turn, including `weigh` and `chooseHour`, the Desk's nag proposals, its Mail, Notes, Messages, Music and Chrome-history hands, and the shape of its dream, REM, after-turn and field-repair judgments are parts ([where actions come from](ONE_DOOR.md#where-actions-come-from)).

### Levers

The user's authority over the agent takes the form of levers, and levers are the stem's: Trust and consent, macOS grants, models and providers, keys, a part's off-switch, approvals, a trial's Set aside, forgetting and reset. They belong to the page (drawn first) or to a key (drawn on every row of the agent's with that key), never to a face the agent writes ([manifest](skill_manifest_spec.md#calling-a-part-and-projecting-its-face)).

- A row's action is a door call the agent and the user share. The user's tap runs it as their decision; the agent's call is judged by the same Trust law.
- Under Full Mac a lever a card can carry belongs to the agent, unless an untrusted voice steers the turn; what cannot be undone is no exception. Below Full Mac it stays the user's card, and Safe refuses. Levers no card can carry stay with the user.
- The user's own words asking for a change in the conversation count as their decision on that call.
- An approval also accepts an answer to one exact waiting card in the user's own authenticated message, through the [shared decision authority](ONE_DOOR.md#authority-and-receipts), recording that message and door rather than a tap. It is the agent's judgment on that message, not proof of the user's intent. Helpers, wakes and peer-steered turns are refused, and permanent deletion needs the user's tap. The decision never guesses the authorizing row: where the exact message cannot be established (a joined message, missing open-turn or execution evidence, a turn that started other calls, a checkpoint resume), it refuses until the user taps or sends a fresh message.
- Every ask the user gets is one card, the matter's Inbox row, drawn the same in chat, Inbox, iPhone and Telegram.

### The window follows the agent's attention

Each call that worked, every step of a batch or a script included, names its place from its own declaration: the action's page and the thing its declared subject names there (`AppActionBinding.faceLink`). The turn's last such place becomes its attention when the model next speaks, so the record (`TurnFace.nowOn`, one per running turn) moves at most once a model round.

Following is showing beside, never going (`WorkPaneState+Beside.swift`): that page or item stands in the Work pane beside the conversation of that turn, and what stood there comes back when the turn ends or its attention leaves. The user's page, focus and place in the talk never move. The user's hand wins for the turn: a pane they closed stays closed, and one they opened, pressed or have the keyboard in is theirs. Where the pane does not fit beside a whole column of talk, in Simple and in the HUD, the turn's line in the chat says it and nothing opens. The agent's own `page.show` goes to the page. **The window follows me** in Settings is the switch, for the user or the agent.

## Three contracts

**1. The agent's turn is a step function; the stem owns the loop.** `turn.js` exports `step(state, event) → {state, do: [effects]}`. The stem owns conversation, streaming, gates and checkpoints, and logs input events and started-effect identities. Resume rebuilds state by replay. `reply.end` ends the turn; only its `after` may follow, and nothing from the agent runs after it. The agent's own `app` calls carry identities from their moment, place and input, so a resume never runs a started one again. The held Ask supplies authority: the stem describes it on each new event and checks its binding before running an effect, and replay gives each past event the description recorded then, so the step reproduces its decisions. [The turn program](skill_manifest_spec.md#the-turn-program) owns events and effect fields.

**2. A wake run gets its own gate chain.** A part run with no turn behind it is given a chain the stem makes: the agent as principal, the current Trust level, the signal as origin, and no taint unless the signal carries the words of a sender the user has not trusted (an untrusted agent, or a Telegram or Slack sender not allowlisted). Such a signal reaches only a part that can do no harm with it; one that can write refuses it through the ordinary receipt, with its reason, checker and remedy and no card (`PartWakeCoordinator`). A trusted agent's signal carries the user's authority. Every `app.*` from the run passes that chain. An effect that needs approval raises one card that names the agent on the other side when there is one; the agent's own part or script is not an asker. A live part's host call can wait for the answer: its watchdog pauses, through quiet hours too, and a decline returns a refusal to the waiting call.

**3. Learning by use leaves a record.** The registry projects observed gated-run counters as `learned.use`, and keeps what a header declares under `choices` and `learned`.

## Reach

**The agent's body reaches the Mac's world.** The stem offers network requests, named programs over stdio, local sockets and Mac capabilities; the agent grows a service's behavior from the service's own documentation, asks for its key on a card, and can schedule or signal it. Trust gates every effect. Missing reach is fixed in the stem.

- **Secrets.** `PersistenceCore/Credentials/Keyring.swift` stores them; ProviderRouting owns sign-in and renewal. The broker inserts `{{secret:<name>}}` only toward hosts and programs granted under `secret:<name>` reach. [Redaction has encoding and stream-prefix limits](skill_manifest_spec.md#secret-insertion-and-redaction), so the grant is the fence.
- **The grant** is `card.request {kind:"api_key", target:"secret:<name>", hosts, programs, sign_in?}`; programs bind to their executable files. The card shows the whole grant, and the keyring stores exactly that, with the sign-in it came by. `replace:true` asks again, `only:true` narrows with the removed reach shown, and `remove:true` asks the user to delete it. Connectors shows each key's name, destinations, account and grant time with **Forget**, which revokes the grant without waiting for a renewal in flight and invalidates earlier sign-ins for that name.
- **Sign-in** is redirect or device code, with body or HTTP Basic client authentication and account-bound renewal. A fetch or event stream answered 401 renews its secret once and is sent again. A credential a service hands back to a request carrying a granted secret (`keep`) goes into the keyring under that secret's own destinations, never to the part, and leaves with it.
- **Programs and connections.** `host.program.*` uses `shell` reach and the ordinary shell path, and each use is rechecked. `network.connect {path}` reaches a local socket and needs `network` and the exact path in `reach.readPaths`. `host.network.websocket` and `host.fetch.sse` go through the same broker ([streams](skill_manifest_spec.md#fetch-and-streams)).
- **Resident abilities** hold programs, connections and listeners between runs. They share one held broker until closed, off, replaced, dropped or quit, and survive a failed run. Arrivals raise `held`; launch raises `resumed`.
- **App URLs.** `host.app.openURL` needs `app_write:<bundle_id>` and `app_url:<bundle_id>:<scheme>`, and `shell` as well for shell-level bundles and schemes. The stem binds the URL to the one installed app with that bundle ID, by the URL declarations `app.anatomy` also reads; malformed declarations prevent dispatch.
- **Accessibility reads** need declared app read or write reach for the bundle, or an active, declared screen watch for that exact window and region. Trust's Full Mac Accessibility authority and the macOS grant apply to both, and a watched window keeps its accumulated masks under either.
- **MCP.** To reach a server the agent grows a resident ability from the server's docs. Its sign-in names the server's address as `sign_in.resource` (RFC 8707), which goes with the authorize, token and renewal requests.

## Part boundaries

1. **One call shape.** `part.call(id, input) → {ok, value} | {ok:false, error}`: bounded immutable JSON in, the version pinned when the call starts, a typed result out, cancelled with its caller. A part returns what it decided; the native domain that owns the truth commits it in its own transaction. There is no integration bus and no second state store.
2. **A face is the part's projection.** `face(input) → typed rows/sections`, computed when its sources change and never from inside view rendering, reused for the same part version and input, published through `LatestRead`. The native producer masks input before the projection sees it. An explicit read retries a failed projection. No polling, with one admitted interval: a live face's read declared with `every` (5 seconds or more), for a source that tells no event, alive only while that face is on screen ([the face pane](ONE_DOOR.md)). Unavailable, failed and owed are the stem's words beside the face, never the part's prose.
3. **Thinking may use tools.** A part's `model.call` may pass `tools` and a routing surface; it runs through the ordinary tool-turn owner under the run's own gate chain and limits.
4. **Publishing stays transactional.** A part proposes a notification or a Desk change; the native owner commits it. No part writes those stores directly, and no part runs while a store's lock is held.
5. **Unavailable is not empty.** Native inputs to a part say which, and never collapse one into the other.
6. **Every run has an originating door.** A turn supplies its own. A native owner acting on its schedule or on the user's click enters by `NativeAgentEngine.withPartDoor`, with that origin's authority and one TurnEnvelope. So `reminders.due_today` uses the same part (`due-reminders.js`) from the agent's turn, a scheduled `connector_action` and the app's UI.
7. **Text that can carry credentials stays native.** Handoff files and Git output are read and redacted in Swift and never cross into a part.

### Readers that share an owner

- **Due reminders.** The part splits one native snapshot at the start of the Mac's local day into `overdue` and `today`, each with its own count and cap, so nothing disappears into a combined cap. A missing or unreadable group stays unavailable.
- **Item numbers** in the workspace follow the owner's tool and locator, with the title as display only, so a renamed item keeps its number. A Contacts card opens by its canonical identifier, and a Notes row by its recorded Notes ID.
- **Calendar and Today** share one checked events projection, so only a decoded empty collection means an empty calendar.
- **Conversation activity** on Today, the Home glance and contacts is read from the transcript index. A helper's conversation runs need a recorded ask or an exact entry identity; nearby timestamps establish no relationship.
- **Find** routes explicit owner IDs directly and searches ordinary topics across independent sources, each with its own availability. Arrivals keeps a failed source's state until an owner event or an explicit refresh rereads that owner; silence never clears it.
- **Delegations.** The agent opens a job number by its saved commission ID, even beyond the newest page. Earlier numbers bound to reply deliveries still open those receipts. A delivery time never stands in for a missing completion time. A builder receipt with no exit evidence stays unavailable, with the original receipt and any failure its owner stated.
- **Location.** Weather without a `place` uses `location.read`: a device fix with its source and age, or the profile's saved `home`. With neither, the location is unknown and the read says why. Waiters in `MacLocationReader.swift` honor the caller's Stop and deadline before any permission card.
- **Today after a night.** The first time the user comes back, the window opens on Today unless the user has work in hand or a reply running. The HUD offers the news on its card. Today shows what waits on their decision, what the agent finished, what changed, and their own day from calendar, due reminders and what they said they'd do (`TodayDay.swift`, `MemoryStorage+Plans.swift`). Nothing is sent.
- **Desk notices.** The notify loop and an explicit unmute use the editable `desk-notify` policy on [the facts in scope](DESK.md) from `DeskNotificationRead`. The part proposes. The native owner (`DeskNotify.swift`) keeps consent, ceilings, quiet hours, delivery and stamping. A nag can settle on a durable hold. Announcements and unmute digests wait for acceptance, a read or a quiet filing, including an alert retired by a changed choice. An announcement stays the same matter through edits. An unreadable mute date counts as unmuted. An unreadable settings file or an incomplete Desk feed fails the read. The `proposal` action of `desk.nag` previews without delivering.

## Every loop a line

One job socket serves every worker, including the agent itself. `agent.job {agent: "self", …}` starts a **line of the agent**: a turn of the agent's in its own work conversation, admitted through `TurnAdmission` like any turn, with the brief as the arriving message and the same turn part, tools, Trust and present. Several at once is several jobs: that is the agent's swarm.

- **Its ending** arrives as a `returned` happening in the conversation that started it, carrying the line's answer.
- **Shaped at birth.** `as` makes it one of the agent's saved helpers doing this job: the helper is who has learned, the line's conversation the understanding it continues, the job what it owes. `instructions` say who a line is in place of the agent's persona text and change nothing else. `from:"here"` bears it knowing the conversation it was commissioned from, as it stood then.
- **It never exceeds its parent.** A line carries the starting turn's limits (peer steering, file access) and raises the same cards, in its own conversation. The live commission can carry task elevation; a relaunched line, or a turn reading its return, cannot.
- **An ended line is continued, never reborn**, in its own conversation, keeping what it was born with and narrowed by the continuing turn's limits.
- **A helper bot is not a line.** It stays its own mind and keeps what it learns in its own notebook (`bot.learn`).

[Jobs](agent-communication.md#jobs) owns the socket's arguments, waiting and receipts; `OwnLineDoor` runs the line and `AgentJobs` keeps, reads, stops and settles it.

## Attention

**The law.** The agent thinks when something in its mind is worth a thought. A source posts the happening. Attention decides when to think.

- **One form, one intake.** Every change attention takes in is a `Happening` (`NativeAgentShared`) posted through `SenseCore/Experiences/Attention.swift`, written once in the record under its key `once`, then taken by the cognition runtime (`NativeCognitionRuntime+Attention.swift`). Messages stay door admissions; any arrival outside the mind stream wakes sleep.
- **Owed opens at once.** `returned` (work coming back: jobs, contact replies, settled Desk waits, helper results), `moment` (a time or condition the agent set) and `body` (an organ of the agent's asking) are obligations in the record. A `returned` with a route continues the conversation that started the work (`MindStream.returnTo`); the rest open a thought (`MindStream.think`).
- **The rest is weighed by the agent.** A `world` happening (what nobody asked about) or a `self` happening (a care moving) is given to [`weigh(h, felt)`](skill_manifest_spec.md#weigh) in the agent's turn program, on CPU. Its worth lands as drive on what it touches, fades on that thing's own time, and at one ignites a thought that drains it: no tick, no timer. Inner life and **Think about news in the background** both govern this; inputs wait while either is off, and nothing ignites before there is [something to think with](SUBCONSCIOUS.md#attention). A failed thought returns its payload with drive zero; Stop keeps both.
- **The mind stream** is one conversation of thoughts (session `mind`), never replayed as history, one thought at a time. A clean silent completion is valid: with no act the thought records `empty` and teaches its no-op class; provider failures stay failed. A thought owes nobody words, so once its acts land cleanly it may end on its learned [closing](SURPRISE.md#the-law) without another model round. Work is not thought here: every piece runs in [its own conversation](INTENTIONS.md#a-piece-of-work-has-its-own-conversation), beside the others and beside the user's chat.
- **What posts `world`:** [what the user granted](SENSES.md#what-the-user-granted), sense news, the day line, the front app while recording or Full Mac is on, a part's `home.arrive`, `app.installed`, agent discovery, a provider's new models, presence, the phone and Mac edges below, and the user's hand (what they change by hand on a page, on the Mac, the phone or Telegram, a line on the door `hand` in the words a card would use; answering a card is not one, since the answer itself returns to the agent).
- **What posts `body`:** contact health, apps the agent opened, a resident part asking for judgment on [`held`](skill_manifest_spec.md#wake-signals), the turn program's swap-back, a dream, and the parts an update touched.
- **What posts `self`:** a care's pressure rising through `CognitiveSubstrate.careReleasePressure`, once per rise, except for [movements from mind-stream exchanges](SUBCONSCIOUS.md#a-thought-about-a-care); and [the hour](SUBCONSCIOUS.md#the-hour).
- **Phone and Mac edges.** Authenticated phone readings post on door `phone`: first observations and newer changed place membership, charging, focus, headphones, network kind and motion activity. Setup, battery percentages and unchanged re-reports post nothing, and the motion-proved `person.away` owns that departure instead of a second post. A reading older than 15 minutes (`PhoneSenseHistory.freshFor`) carries its time and an unknown current state. The Mac's network down and up, and its sleep and wake, post on door `mac`. Network changes carry `network.down` or `network.up` after the first path establishes a baseline.

`home.arrive {line, event_key?}` is a part's way to the agent: one `world` line on the door `part:<id>`, one happening a day for the same line unless the part supplies its own `event_key` (`AppToolExecutor+HomeArrive.swift`). Peers that steered the part's run travel with it, so the thought that reads it carries their authority, never more. A record that cannot say whether the occurrence is known files nothing and says so; if the commit cannot be confirmed, the receipt reports failure with unknown effects.

Watches and scans post news to the agent's attention; neither tells the user.
