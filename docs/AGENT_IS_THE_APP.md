# The agent is the app

Start with [the part](#one-form-a-part), [the self](#the-self) or
[what Swift owns](#the-stem-what-it-is-and-nothing-else). Follow
[part lifetime](#one-law-how-a-part-lives), [authority](#levers) and
[attention sources](#attention) to see where a change belongs.
[North Star clause 8](NORTHSTAR.md) sets the direction.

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

The agent's own programs share one form, the **part**. Each has one file and one header.
[Swift and parts](#the-stem-what-it-is-and-nothing-else) divide the work.

A part has six properties, all for the agent to change ([the manifest](skill_manifest_spec.md) owns their form):

| Property | What it is | Where it is |
|---|---|---|
| **code** | What it does, as the agent wrote it | The ability's body |
| **reach** | What it may touch: files, apps, network, programs, the model | The header's `reach` (`capabilities`, `readPaths`, `hosts`, `apps`); `SenseReach` for senses |
| **wake** | What makes it run | Declared [signals](skill_manifest_spec.md#wake-signals), delivered by `PartWakeCoordinator` |
| **face** | How it appears: the line the agent reads, the block the user sees | [Pages and faces](skill_manifest_spec.md#calling-a-part-and-projecting-its-face) |
| **state** | What it remembers between runs | One [notebook](skill_manifest_spec.md#part-notebook) at `senses/<id>/state.json` |
| **learned** | Recorded outcomes | `learned.use` counters; declared `learned` and `choices` are kept as written |

A sense is a read-only part with a page. The turn is a part that speaks from
[the self](#the-self). What the agent grows is called an ability.

<a id="the-self"></a>

## The self

**The self is what the agent holds in mind, and it lives nowhere else.** `MemoryStore` holds SOUL,
VOICE, USER, GROWTH, MEMORY, AGENTS and surface guidance as paragraphs in
`memory/memory.sqlite`. They require no search. [Compilation and Voice](personality-ablation.md#held-documents)
determine what a request receives. The profile supplies current names ahead
of birth names for chat, private reflection, dreams and REM. Mac and user
Telegram DM `/persona` offer only personas whose required documents resolve.
A broken selection can be replaced directly.

- **It keeps its own history.** Each paragraph carries who wrote it (the agent, the user, an approved lesson, memory in older USER records, or an earlier form's document that arrived) and when. A paragraph that changes leaves, with who took it out and why, and a new one arrives, in one transaction.
- **Text enters only through its doors:** the agent's persona acts, a way of being it undertakes, the user's Personality editor and an approved lesson. The [USER picture](MEMORY_SYSTEM_MAP.md#knowledge-graph-and-user) adds standing facts at read time. Changing a pin writes no paragraph. Genesis at setup writes the first paragraphs of every document in one transaction, as the agent's own. A reset takes every paragraph out of mind in one transaction, into its history.
- Exported persona files are copies. Backup, export and privacy handling
  still cover them. Only genesis templates ship. An installed agent's
  persona, memory and GROWTH stay private.

`MemoryStorage+SelfInMind.swift` owns paragraph changes.

### Arrival

An earlier store with `self_accounts` and completed setup reads the old persona
files once. Import only differences from held text that the app did not print
itself. Attribute to `account`, replace undecodable bytes with U+FFFD, strip
NULs and keep words despite broken USER section markers. Before completed
setup there is nothing to import.

Commit with [diary arrival](MEMORY_SYSTEM_MAP.md#dreams) at store opening.
A denied read stops opening with its cause. Drop `self_accounts` on success.
Leave the files in place. They no longer supply persona or guidance.

### Held or recalled

Held paragraphs belong to the self. [Recalled memories](MEMORY_SYSTEM_MAP.md#recall-into-a-turn)
come when relevant, including [lessons at an act](MEMORY_SYSTEM_MAP.md#lessons-about-an-act).
The agent can move knowledge between these standings.

- **Taking to heart.** The agent appends a paragraph in its own words and names the memories it comes from. The paragraph carries them as its origin, and they graduate: they are no longer recalled, and memory's restore can bring them back. An approved lesson is the same act, done by the night with the user's yes.
- **Relationship and tone.** In the user's own conversation the shipped turn listens for who the agent is to them and how it should sound until SOUL and VOICE each hold something beyond their heading. Other facts about the user have no bearing on it. When the agent appends without source memories or revises either document, new paragraphs carry the exchange's lived moment ID only if steering is trusted and the open turn confirms the user's identified message still stands alone. Once another message joins, the origin stays empty. Earlier paragraphs retain their history.
- **Resting.** The agent names a passage of its self, one paragraph or consecutive ones exactly as held. It becomes one memory with those exact words, dated from when it was first held and still true, and from then on lives by memory's laws. It leaves mind only once memory keeps it. Removing is not resting: a paragraph a persona write or the editor drops goes to the self's history and is never recalled.
- **Undertaking.** Lasting conduct undertaken to the user enters GROWTH as one plain sentence that stands alone. Banter stays in the exchange. Each paragraph carries the moment, original clause and a redacted excerpt of the occasion. A trusted user turn with cross-session recall can read the origins by paragraph through `persona.read`. Skip conduct already held, persona writes in the same turn and replays. Earlier paragraphs stay as written (`AdaptiveMemoryPromoter+Promises.swift`).

`MemoryStore+SelfStanding.swift` owns `hold` and `rest`, reached as `persona.append`
with `from` and `persona.rest` under [Trust](ONE_DOOR.md#authority-and-receipts).
Personality shows changes and their reasons. See [overnight rest](COGNITION_WIRING.md#rem-proposal-replacement-evidence)
for approved lessons and undertakings. [Observed tendencies](BECOMING.md#self-and-relationships)
remain audience-specific cues outside the held documents.

<a id="dreams-in-mind"></a>

## Dreams

A dream belongs to the agent's memory. Its voice comes from exchanges
without untrusted steering. The agent can read it through `mind.dream_diary`
or Mind and write out a copy on request. A production export carries no dreams.

Follow [diary storage and arrival](MEMORY_SYSTEM_MAP.md#dreams),
[publication and recovery](COGNITION_WIRING.md#dream-publication) and
[delivery to thought](SUBCONSCIOUS.md#attention) separately.

## An ability is an ability

`Parts` owns `ability.save`, `ability.read` and the ability lifecycle.
Revisions restate only changes. Recheck signed admission on every `authored.<id>`
run. A trusted initiating agent contributes provenance without becoming the
author. Senses and the turn have their own runners.

- **Keeping.** Under Full Mac the agent keeps its work unless an untrusted agent steered it. Below Full Mac the user reviews a draft, which `ability.validate` can rehearse. The agent can also use `ability.disable`. `Parts` records who switched a part off. Re-enabling one the user disabled requires user authority. Backup follows the [restore law](canonical_data_paths.md#restore-law).
- **What a save checks.** Before staging, save reads every literal app and host call in the code (`OwnedProgram+Calls.swift`, `Parts+CallValidation.swift`). An unknown action, an indirect call missing from the declared `actions`, or a literal host fetch without `network_public` or `network_localhost` reach refuses the save. Computed names stay runtime checks and come back as `warnings`. A dependency snapshot is evidence, not a staleness gate: only a readable call that no longer fits the live schema is `stale_dependency`. The [comparison on save](skill_manifest_spec.md#live-trials) runs against recorded answers alone. The broker checks every live destination.
- **Owners.** `Parts.saveArgumentsSchema` (`Parts+Save.swift`) is the argument schema, with header shapes shared with `sense.make` through `AbilityStore.partHeader`. The forms `app` takes inside code are the [door's script contract](ONE_DOOR.md#scripts).

[Repeated asks](HABITS.md#h3--keep-what-repeats-not-what-happened-once) can
offer a method to keep. The agent decides. [Tape fixtures](skill_manifest_spec.md#tape-fixtures)
prove only their examples.

## One law: how a part lives

The stem enforces one law for every part, with the turn-program recovery exception defined in [NORTHSTAR clause 2](NORTHSTAR.md#clause-2--no-theater-alive-means-real):

- A call or signal wakes a part. The agent decides which [unasked wakes](skill_manifest_spec.md#unasked-wake-evidence)
  to keep. Counts alone never disable a part or summon a thought.
- Recheck reach and [Trust](ONE_DOOR.md#authority-and-receipts) at effect time.
  Ordinary calls return pending cards. A live host call can await the
  decision with its watchdog paused. Decline returns a refusal. Task elevation
  follows the held Ask, checkpoint resume and receipt turn only.
- [Continuation](skill_manifest_spec.md#execution-and-ownership) via `{again: <input>}`
  stays stoppable and gated on each run. Arrivals can intervene between runs.
  Return one final account. Judgment through the model stays visible and audited.
- Every settled run counts against the exact kept version, even pure computation.
  `learned.use` records `rounds_per_use` for comparison. [Trials](skill_manifest_spec.md#live-trials)
  leave judgment to the agent.
- Only the agent or user changes the part. Older ability and sense versions
  are history. Read [faults](EXPERIENCE.md#a-fault-is-read) from the selected version.
- The stem draws both interfaces from the same face description.

### Seeds

The app ships its own parts as seeds: a new agent starts whole and is its own from then on.

- **Reserved names.** The app keeps the shipped catalog's ids and `native-`. `ability.save` refuses a new part taking one, and permits revisions of installed parts, shipped ones included.
- **Following.** A part the agent has not edited follows the shipped one, and the agent is told of each change. An edit to its description, triggers, inputs or examples makes it the agent's own as an edit to its code does. Installation never replaces an edited version: it tells the agent once of each shipped version beside it. A changed seed keeps the displaced version and its off switch.
- **Retiring.** At launch a seed the agent follows that the app no longer ships is disabled and stays restorable; one the agent edited or turned back on keeps its state (`fadeRetiredSeeds`).
- **The turn** shares this path at launch, when it is missing and in recovery; the agent's own revision stays its own even when it adopts shipped code.
- **Outside it:** persona, guidance, memory, dreams, Desk and settings. Seeding adds no wake or schedule and turns nothing on that was off.

`NativeAgentEngine+LaunchSeeds.swift` runs it; the [manifest](skill_manifest_spec.md) owns the exact comparison and admission law.

## The stem: what it is, and nothing else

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

**Where to change behavior.** `DoctorAutoRunLoop` schedules the pass and
`DoctorChecks` runs Swift checks. `native-diagnostics.js` renders their results.
Mail has a part, but `ParallelToolDispatch` knows that `mail.search` maps
to `native-mail`. The turn's `weigh` and `chooseHour`, Desk nag proposals
and the shape of dream, REM, after-turn and field-repair judgments live in
parts. See [where actions come from](ONE_DOOR.md#where-actions-come-from).

### Levers

The user's authority over the agent takes the form of levers, and levers are the stem's: Trust and consent, macOS grants, models and providers, keys, a part's off-switch, approvals, a trial's Set aside, forgetting and reset. They belong to the page (drawn first) or to a key (drawn on every row of the agent's with that key), never to a face the agent writes ([manifest](skill_manifest_spec.md#calling-a-part-and-projecting-its-face)).

- A row's action is a door call the agent and the user share. The user's tap runs it as their decision; the agent's call is judged by the same Trust law.
- Under Full Mac a lever a card can carry belongs to the agent, unless an untrusted voice steers the turn; what cannot be undone is no exception. Below Full Mac it stays the user's card, and Safe refuses. Levers no card can carry stay with the user.
- The user's own words asking for a change in the conversation count as their decision on that call.
- An approval also accepts an answer to one exact waiting card in the user's own authenticated message, through the [shared decision authority](ONE_DOOR.md#authority-and-receipts), recording that message and door rather than a tap. It is the agent's judgment on that message, not proof of the user's intent. Helpers, wakes and peer-steered turns are refused, and permanent deletion needs the user's tap. The decision never guesses the authorizing row: where the exact message cannot be established (a joined message, missing open-turn or execution evidence, other calls the agent chose outside the Inbox, a checkpoint resume), it refuses until the user taps or sends a fresh message.
- Every ask the user gets is one card, the matter's Inbox row, drawn the same in chat, Inbox, iPhone and Telegram.

### The window follows the agent's attention

Each call that worked, every step of a batch or a script included, names its place from its own declaration: the action's page and the thing its declared subject names there (`AppActionBinding.faceLink`). The turn's last such place becomes its attention when the model next speaks, so the record (`TurnFace.nowOn`, one per running turn) moves at most once a model round.

Following is showing beside, never going (`WorkPaneState+Beside.swift`): that page or item stands in the Work pane beside the conversation of that turn, and what stood there comes back when the turn ends or its attention leaves. The user's page, focus and place in the talk never move. The user's hand wins for the turn: a pane they closed stays closed, and one they opened, pressed or have the keyboard in is theirs. Where the pane does not fit beside a whole column of talk, in Simple and in the HUD, the turn's line in the chat says it and nothing opens. The agent's own `page.show` goes to the page. **The window follows me** in Settings is the switch, for the user or the agent.

## Three contracts

1. **Turn.** `turn.js` supplies [steps and effects](skill_manifest_spec.md#the-turn-program).
   The stem owns [replay](TURN_RESILIENCE.md), preserving each event's recorded
   authority and checking the live binding before effects. Started calls never run twice.
2. **Wake.** `PartWakeCoordinator` supplies the agent principal, current Trust and
   signal origin outside turns. Untrusted agent or unlisted Telegram or Slack
   words restrict a wake to harmless work. A writing part refuses with a receipt
   and no card. Trusted agent signals carry user authority. Every call uses
   that chain and [ordinary approvals](ONE_DOOR.md#authority-and-receipts).
3. **Learning.** Observed [use](#one-law-how-a-part-lives) stays separate from
   what a header declares.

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

1. [`Parts.call`](skill_manifest_spec.md#calling-a-part-and-projecting-its-face)
   pins a version at entry and cancels with its caller. The native owner commits decisions.
2. Mask inputs before `Parts.face`. Compute outside rendering on source changes,
   reuse by input and version and publish through `LatestRead`. Explicit reads
   retry failed projections. Only live faces for eventless sources may declare
   `every` (at least five seconds), while visible. The stem reports unavailable,
   failed and owed states separately.
3. **Thinking may use tools.** A part's `model.call` may pass `tools` and a routing surface; it runs through the ordinary tool-turn owner under the run's own gate chain and limits.
4. **Publishing stays transactional.** A part proposes a notification or a Desk change; the native owner commits it. No part writes those stores directly, and no part runs while a store's lock is held.
5. **Unavailable is not empty.** Native inputs to a part say which, and never collapse one into the other.
6. **Every run has an originating door.** A turn supplies its own. A native owner acting on its schedule or on the user's click enters by `NativeAgentEngine.withPartDoor`, with that origin's authority and one TurnEnvelope. So `reminders.due_today` uses the same part (`due-reminders.js`) from the agent's turn, a scheduled `connector_action` and the app's UI.
7. **Text that can carry credentials stays native.** Handoff files and Git output are read and redacted in Swift and never cross into a part.

### Readers that share an owner

| Shared reading | What must stay true |
|---|---|
| `due-reminders.js` | Split one snapshot at Mac midnight. Keep overdue and today independently bounded, including missing data. |
| Workspace | Stable numbers follow tool and locator. Contacts and Notes open by canonical ID. |
| Calendar and Today | Only a decoded empty collection establishes an empty day. |
| Transcript index | Helper activity needs a recorded ask or exact entry identity. Time alone proves no link. |
| Find and Arrivals | Route explicit IDs directly. Arrivals marks partial coverage and lists omissions and unreadable sources under Gaps. A failed source stays until an event or refresh rereads it successfully. |
| Delegations | Open by commission ID beyond the newest page. Older delivery numbers still open receipts. Missing completion or exit evidence stays unavailable. |
| `MacLocationReader` | Without a place use `location.read` with source and age or saved home. Otherwise report unknown. Check Stop and deadline before permission. |
| `TodayDay` | After a night open Today unless work or a reply takes precedence. HUD offers a card. Send nothing. |
| `DeskNotificationRead` | `desk-notify` proposes. `DeskNotify` owns consent, quiet hours and settlement. A proposal preview sends nothing. |

## Every loop a line

One job socket serves every worker, including the agent itself. `agent.job {agent: "self", …}` starts a **line of the agent**: a turn of the agent's in its own work conversation, admitted through `TurnAdmission` like any turn, with the brief as the arriving message and the same turn part, tools, Trust and present. Several at once is several jobs: that is the agent's swarm.

- **Its ending** arrives as a `returned` happening in the conversation that started it, carrying the line's answer.
- **Shaped at birth.** `as` makes it one of the agent's saved helpers doing this job: the helper is who has learned, the line's conversation the understanding it continues, the job what it owes. `instructions` say who a line is in place of the agent's persona text and change nothing else. `from:"here"` bears it knowing the conversation it was commissioned from, as it stood then.
- **It never exceeds its parent.** A line carries the starting turn's limits (peer steering, file access) and raises the same cards, in its own conversation. The live commission can carry task elevation; a relaunched line, or a turn reading its return, cannot.
- **An ended line is continued, never reborn**, in its own conversation, keeping what it was born with and narrowed by the continuing turn's limits.
- **A helper bot is not a line.** It stays its own mind and keeps what it learns in its own notebook (`bot.learn`).

[Jobs](agent-communication.md#jobs) owns the socket's arguments, waiting and receipts; `OwnLineDoor` runs the line and `AgentJobs` keeps, reads, stops and settles it.

## Attention

**The agent thinks when something in its mind is worth a thought.**
A source posts a `Happening` through `Attention` under its `once` key.
[Admission](SUBCONSCIOUS.md#attention) decides what reaches `MindStream`.
Messages still enter through their doors.

The `mind` conversation runs one thought at a time. It skips ordinary session
replay but earlier thoughts and causes can enter through [one lineage](conversation-context-history.md#the-users-conversations-are-one-lineage).
Work runs in [its own conversation](INTENTIONS.md#a-piece-of-work-has-its-own-conversation).
[Learned silence](SURPRISE.md#the-law) concerns opening a thought and requesting
reflection. After acts the shipped turn asks for [another round](ANATOMY_OF_A_TURN.md#5-the-model-answers-or-requests-a-tool)
unless [`say`](ONE_DOOR.md#say) closes it. Check [settlement](EXPERIENCE.md#attention-settlement)
before repeating any effect.

- **Returns and moments.** `returned` brings back jobs, contact replies,
  settled Desk waits or helper results. `moment` marks a time or condition.
- **World.** [Granted sources](SENSES.md#what-the-user-granted), sense news,
  day line, recorded or Full Mac front app, `home.arrive`, `app.installed` for other apps,
  discovery, new models, presence and device changes. Manual edits on Mac,
  phone and Telegram post through `hand`. Card answers return directly.
- **Body.** Contact health, opened apps, resident [`held`](skill_manifest_spec.md#wake-signals)
  requests, turn program recovery, dreams and parts touched by an update.
- **Self.** [Care crossings](SUBCONSCIOUS.md#a-thought-about-a-care) and [the hour](SUBCONSCIOUS.md#the-hour).
- **Device changes.** Authenticated first or changed phone observations cover
  place membership, charging, focus, headphones, network kind and activity.
  Exclude setup, battery percentage, repeats and duplicate motion departures.
  [Phone freshness](mobile_companion.md#where-the-user-is) governs current state.
  Mac posts sleep, wake and network transitions after a baseline.
- **Night.** [Rhythm](RHYTHM.md#when-a-night-is-due) distinguishes `world` from `body`.

`home.arrive {line, event_key?}` is a part's way to the agent: one `world` line on the door `part:<id>`, one happening a day for the same line unless the part supplies its own `event_key` (`AppToolExecutor+HomeArrive.swift`). Peers that steered the part's run travel with it, so the thought that reads it carries their authority, never more. A record that cannot say whether the occurrence is known files nothing and says so; if the commit cannot be confirmed, the receipt reports failure with unknown effects.

Watches and scans post news to the agent's attention; neither tells the user.
