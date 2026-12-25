# One door: the contract

The agent has one door, `app`: one tool with one schema, always on. Through it the agent reads its home and pages, acts, finds what it has not
used, and runs scripts. The body's own actions (files, shell, the Mac, the Desk and so on) are the app's; abilities are programs the agent wrote
or was given, built from those actions, and they stand beside them like any other.

This page holds the laws of the door: how a call is read, what its answer proves, what authority it carries. What one action takes and returns is
said once, in its own description, which `find` and each page's `actions` show; it is not repeated here. Who keeps this page, and who decides a
change to the agent's powers or the user's levers, is in [AGENTS.md](../AGENTS.md#where-things-are).

## One door, every action

`ToolDispatcher.alwaysOnCoreNames` is `app` alone. `AppActions` is the registry, `ActionCatalogue.swift` its checked inventory, made again only
when an ability or a sense changes.

| Call | Meaning |
|---|---|
| `app {}` | Home: what the agent has going on, its places, the pages and the actions that work on every page. `pages_version` names the catalogue. |
| `app {"page":"<page>","item":"<optional>"}` | A page or one of its items with content first, then a version and `page_actions`. Rows name their calls and share repeated arguments within a section. |
| `app {"page":"<page>","item":"actions"}` | That page's actions with signatures, descriptions and what blocks them. |
| `app {"item":"<name or ref>","args":{…}}` | Opens or acts on a name Home, the glance or a room gave (`today`, `desk.N`, `approval:<id>`, `mail.N`, an agent, a helper). |
| `app {"find":"<words>"}` | Pages and actions that match. The first action has an example. Naming an action gives its schema and result shape. |
| `app {"action":"<id>","args":{…}}` | One action. |
| `app {"actions":[{…},…]}` | An ordered list of calls the agent already knows ([below](#a-list-of-calls)). |
| `app {"script":"<JavaScript>"}` | A program over the same calls ([scripts](#scripts)). |
| `…,"step":"<words>"` | Names any call in the agent's words, one line of at most 80 characters, which is how the user sees the step from start to settlement. A step without a name is named by what it ran. |
| `…,"say":"<words>"` | The words that end the turn if everything lands ([say](#say)). |

An action that declares its own `step` or `say` argument takes the flat key as that argument; `say` beside `args` is always the closing words.

The door asks the agent to use the user’s language for words written for them, including later delivery.
Every name resolves to its present owner, and every read or act re-enters that owner's full gates under its real name.

**Seen means shown.** Home and its rooms tell what changed since the agent last looked, and a look counts only for what the page printed. A row
past a section's cap stays unseen and is told again. An older look never replaces a newer one.
[Ongoing work](agent-communication.md#ongoing-work) is one reading, shared with Home and the
turn's glance; seeing a return never judges it. Context reports `waiting` for a turn whose snapshot is still coming, and `unavailable` when there
is no evidence.

**Home Today** (`app {page:"home",item:"today"}`) opens the account on a verified user turn with Remember across conversations on.
What waits on the user now comes first. Results and arrivals, trouble, recorded session reports and the agent's own work follow,
from the previous verified user message across devices. Work still running is current. Earlier activity today stands apart.
With no previous time the account starts at local midnight. Conversations span both periods, newest first, with a key for `chat.search`.
A preview or a limited work audience gets only the existing conversation view.

The account reads Today's waiting list, news, job exclusions and pursuit results, Desk, jobs,
held exchanges, [current asks](agent-communication.md#ongoing-work) and the experience record. Direct chat questions,
session questions and linked Desk waits use the same next move as Ongoing work. Only endings told to attention
appear in the historical reports. Each matching heading shows its newest report and count within the period. The current ending
of a session appears once. Peer words carry their source, and the turn's session access still applies. Reading leaves the user's
news, decisions and returned work untouched.

### A list of calls

Each entry is its own call through every gate and reports itself. A step that is refused or filed on a card is reported in its place and the rest
go on. After a step that fails, or waits in place for the user, later changes do not run and later reads still do; the answer names what blocked,
what was skipped and what ran (`AppToolExecutor+DoorBatch.swift`). An action's single value given as a list runs once for each value under the
same law.

A list has no language of its own: work that uses, checks or answers from an earlier result is a [script](#scripts), and the fields that would
borrow one are refused whole (`retired_batch_keys`) before anything runs.

## How a call is read

A call becomes one canonical `{action, args}` once, where it is admitted (`ToolNameAliases.doorCall`), so gates, receipts and advice see the same call.

- **Names bind through one binder** (`AppActions.boundArguments`). An unknown name binds only to one declared meaning or the one missing argument of its
  type; an irreversible action takes only a declared meaning; two targets or a collision leave the call as it is, to be refused. The receipt says what
  was understood. With `args`, any other key stays where it was sent and is refused, and an `item` beside an action is `beside_action`.
- **A `why`** in `args` is the agent's own reason and is dropped unless the action declares it. A `session_id` may be a unique prefix of at least eight
  characters.
- **Secrets** are removed from the arguments before any transcript, trace, card or receipt sees them. An approval's replay keeps them only in memory.
- **`preview:true`** says what would happen and does nothing. It decodes and checks the arguments the way the run will, then policy and the chosen
  targets. Steps that only read run live when reading leaves no trace ([read decisions](skill_manifest_spec.md#preview-read-decisions)).
  `expected_version` guards against a page that changed since it was read. Home items take neither: a home item can send at once, so read its room
  first.
- **An unknown action** is read as words of intent and ranked as `find` ranks them. Suggestions put reads first and name their `effects`, so taking the
  first one never sends or changes anything by accident.

**The door's judgment is a refusal; an owner's evidence is a failure.** When the call itself is wrong (route, arguments, version, a name not found) and
nothing changed, the answer is a refusal with its `remedy` and `try_instead` (`ChatToolOutcome.refusedBeforeRunning`) and one `argument_form` line made
from the action's schema. An owner that refuses a value the schema accepts says what it takes. Whatever goes wrong after work began keeps its owner, its
effects and its next step.

**A next call already decided is made.** When an answer names a read as its one next call, the agent's body makes it, through the full gates of the same
turn, and records it as the body's (`TurnEngine+DeterminedReads.swift`). Writes, the user's decisions, previews and paging are never followed. An
identical read already made in the turn is pointed at, not repeated.

## What a call answers

**A call says what it did and what it came to, once.** `did` is `looked`, `kept` (the agent's own record), `ran`, `sent` or `changed`: known from the
action before it runs (`ActDid`), narrowed by its receipt, never widened by a missing one. `came` is `done`, `not done` or `not known`, with one sentence
from the act's owner when there is something to say (`ActCame`). Everything that asks what an act did reads those two. An owner's own state word
(`queued`, `held`, `partial`) stays as `status`. A send held here says `kept` and `not done` until later evidence
stands beside it [by exchange id](agent-communication.md#what-a-receipt-knows).

**The agent reads the answer; the record keeps the proof.** The dispatch record, trace, transcript and Face hold the whole receipt.
`TurnEngine.modelReceipt` makes the text the model gets:

- A clean script reads as `returned`, `log`, `changed` (one short row for each call that changed something, equal ones counted in `times`) and `reads`. A
  single action and each step of a batch keeps what it came to and its owner's answer without the door's paperwork.
- A call that failed, waits on someone, was cut short or whose effects are unknown keeps everything it says. Someone else's words keep every mark of
  whose they are.
- An answer past the inline limit is a bounded view with a handle for `result.page`.

**In later turns** a call reads from its saved evidence: the agent's own words for it, what it asked, and what came back in brief
(`ChatTranscriptEvidenceRendering+Call.swift`, `+Script.swift`). Batches and scripts share the [numbered record](#numbered-steps). `context.expand` with its `history:` id opens it whole. A failed call keeps its evidence.

**A saved script keeps its code** except words that may be secret: a text that could be typed into an app or page, or be a key, stands only where it
cannot be those words, and otherwise reads `[hidden text, N characters]` (`ScriptTextRedaction.swift`). Run again like that it is `script_text_hidden`.

**Whether an answer goes on** has one judge (`AppToolExecutor.doorReadsOn`), for a read's coverage and for what a script holds. First the whole result: a
partial read, fewer rows `shown` than `count`, a result not kept whole or a source that continues is never whole. Then each list's own marks (`<list>_has_more`, `next_<list>`,
`<list>_total` and so on), then any mark of more on what holds it, even beside `has_more: false`. Only then does a total count, and only for the one
collection it belongs to. A list as long as its limit with no mark is unknown. A projection may weaken the proof, never make it. So a producer returns
its own `offset` and, for a capped list, its total or `has_more`.

**A batch** ends as its worst step did. A step can finish with incomplete coverage even when it also changed something.
The batch marks that gap with `partial`. A message from the user in this conversation hands the batch back before its next step
(`person_arrival`) with every receipt so far. This is neither a failure nor a Stop. A batch that fits one card is checked whole before the card is raised.

[What is wrong now](EXPERIENCE.md#a-fault-is-read) stands on Home, read from the thing that has it, with its next call or the user's tap. Never repeat an
effect for proof.

### Whose words an answer holds

Words are the user's, the agent's, or someone else's with who and where, settled where they come in. Every action declares whose it returns
(`WhoseWords`); one that declares nothing returns someone else's. The outermost answer carries it as `whose`, a short list such as `page example.com`,
`mail from …`, `file notes.txt` or `command output`; without it an answer holds only the app's own facts. A script, a batch, an ability and a helper of
the same turn carry all that their calls read (`WordsRead`).

`whose` decides nothing and withholds nothing. Another agent's words keep their own marks (`peer_sources`, `untrusted_remote_data`), which alone decide
steering.

When an act's arguments hold an address, a link, a number or a piece of a command that stands in someone else's words read this turn, and not in what the
user asked, its answer and its preview say so in `sight`. It is a plain match of text.

### Say

`say` beside a call means: say this if all of it lands. A script can return `{say: "<the answer>"}` instead, words its own code formed from what came
back. One judge settles both, for the agent and its helpers (`TurnEngine.judgingSay`).

The words stand when it was no preview, every step landed with nothing stopped, unknown, partial or waiting, no step is irreversible, no message from the
user waits, and the words fit one page and hold nothing that reads as a secret. Words sent before the call ran cannot know what it found, so they also
need every change confirmed by its receipt and an answer that is whole. The receipt says `said: {stands, words}` or why not. The turn ends in them with no
further model call when every call of the round has words that stand ([turn anatomy](ANATOMY_OF_A_TURN.md#5-the-model-answers-or-requests-a-tool)).

## Scripts

`AppScriptRunner` runs fresh JavaScript through [`OwnedProgramRunner`](../Modules/NativeAgentCore/Sources/SenseCore/AuthoredCapabilities/OwnedProgramRunner.swift)
with `app.<action>(args)`, `app.call(id, args)`, `app.read`, `app.find`, `app.past` and `app.log`. There is no direct filesystem, network, process or timer.
Every call inside enters the same gates with its own class, writes keep their own receipts, and a refused call throws an `AppError` the code can catch. A
call that raises a card stops the script there. A script is not a transaction: what landed before a failure stays landed.

**A page is for a mind; code gets the whole of what it asked for.** A list read made by a script or an ability answers every match, up to the `limit` it gave
(`Reach`). The one bound is what a program may hold: 8 MiB for a script, half of what is left of its ledger for an ability; a read that reaches it says where
to go on. Reads ranked by likeness keep their usual count, and what is not the app's to widen stays in pages: a web page, a provider's page size, another
agent's long session.

**What it returns is given as it is.** Three helps stand beside it, written after the code has ended (`Resources/Senses/part-kit.js`):

- A returned text that was cut in the middle of a sentence and stands in exactly one thing the script read comes back whole, within 4,000 characters for
  the call; `more` says where it was cut otherwise.
- `found` gives the value and place of a field the script looked for in the wrong place. After a failure, `error.holding` says what the answer really held.
- `{say: "<the answer>"}` ends the turn in its words ([say](#say)).

**An answer knows whether it is whole.** Every object answer carries `form`, not serialized: `form.value`, the answer's own list or value; `form.complete`, true
or false on the owner's word and null when there is none; `form.why`; and `r.more()`, the next read when there is one.

**A call that landed is a value the agent keeps.** `trace.calls {action}` gives back the exact arguments of calls that landed, newest first, and
`app.past(action)` the newest in a script, whose `again(changes)` makes the call anew under the ordinary gates. Nothing is kept that a redactor would alter,
that declares a secret argument or writes a credential, or that passes 16 KiB, and a turn an untrusted voice steers gets none.

**What a turn has read stands in its next script** as `reads['<name>']`, by the name in `checked` (before any `#`), `in_script` or an ordinary call's `result_handle`.

- It is the answer as it was read, masked as the door masks it. Reading the source again always runs it. It grants no authority and proves no version, so
  a write still meets the live checks.
- Only live scripts of the same turn, authority, steering and audience can use the names, and they end with the turn: up to 256 reads and 8 MiB. `dropped`
  and `not_held` say what is not there and why.
- When the code threw and changed nothing, each clean read brings its value along, as far as 48,000 bytes go.

**`result.page`** opens a kept long result by its `result_handle`: pages, `select`, or `query`. `next_call` is the only continuation, and it holds across
relaunches. It reads the kept body and changes nothing about what the call recorded.
A query places a hit at `section` of `section_count` and, for lines, `line` of `line_count` within its path.
These positions start at one. Both `section_page` and `offset` start at zero. An offset comes with the length
of the retained line or value in Unicode scalars.

Stop ends the helper at once and waits for what the running call came to; the journal and receipt keep it. A completed call is replayed from its saved
answer, never run again. The time limit is on no progress, waits of the host left out (`ProgramProgressWindow`).

## Finding, and the hand

In a direct conversation with the user, `app {find:"how much ChatGPT is left"}` or
`app {find:"when does Claude come back"}` asks for one named account. The answer's `message`
gives the same dated reading as [Providers](SETTINGS.md#mac--control--providers), including
any grant deadlines and what the agent could not check. A question about both usage and another
subject keeps the usual discovery results alongside the reading. A provider name and a question
about how much work remains go through discovery. Only the user can redeem a reset or buy credits.

**`find`** ranks actions, pages, active abilities and live senses by meaning in one checked inventory (`AppActions+Ranking.swift`). An exact action ID
comes first, then the actions of a named contact or helper, or of a page named alone. The first five matches and every explicitly named ID appear.
The first action carries an example. Each named action carries its schema, example and `returns`. Code also gets this detail
for the first action. Other actions take one line. With `action:"find"`, a lone flat `find` supplies `args.query`.
A find names candidates, never a recipient or a permission. When nothing fits, `reason: no_match` marks the nearest suggestion and
`matched_actions` is zero. A suggestion never opens a page or runs an action. Account items lead to the corresponding Providers reading. A short line can give the qualification that distinguishes a read.
The full match leaves out a scope description identical to the label. The words of a page or action are the words people ask with. When the index or the embedder
fails, the search fails with its cause; there is no word-only search, and a gap is never proof of absence.

**A thing has one form.** Every action that makes, finds, reads or changes a thing answers with that thing's one struct (`DoorThing`: a reminder, an event,
a mail, a memory, a desk item, a tab, a piece, a job), and an action about it takes the thing itself: `app.reminders.delete({id: r})`, or the thing alone: `app.reminders.delete(r)`.

- An action declares its answer as the struct that writes it (`answers:` on its `AppAction` or `ActionDescriptor`); one that declares none does not compile.
  `AnswerForm` reads the fields off the struct: snake_case, `?` on one that may be missing, a kind spelled out once and named after. A field without a value
  is left out, never null.
- An action line ends with that form in 160 characters (`→ reminder{id, title, list?, due_at?, …}`); an exact find gives it as `returns`,
  up to 2,000 characters, and `guide:<action>:returns` spells all of it.
- A thing also answers to its page address in an id field. For example, `page:make/<ref>` names the same piece in `make.read` and
  `queue.update`'s `best:{ref, version}`. A choice still needs its version. A versioned Desk link carries that number into actions that take a version.
  An explicit `version` or `of` must agree with the link, including inside a handed piece.
- A handed thing brings what stands beside it (`DoorThing.beside`): a piece its version, a saved message its conversation. An explicit argument wins over a value supplied by the thing alone.
- Given the thing, the app checks what the agent saw against what stands now, and a difference is refused with the current thing. A bare id acts. A recurring
  event is one occurrence, so the event carries its start (`ThingArgument.swift`).
- **A script is read before it runs.** A field no answer of the action has is named with its line and what the action does answer, before anything lands;
  `r.a || r.b` passes when either is a field (`AppActions+Unread.swift`). An ability is read the same way when it is saved, after an update and before a run,
  and one that asks an answer for a field it does not have is held and told once. Fields inside a field, and what a page's own code reads, are not checked.
- What only the body reads (`ok`, `operation_id`, `verification`) does not reach the agent: `came` and `status` say it.

**An action's arguments are declared once**, in the shape its handler enforces, by its domain. Discovery, binding, redaction and the hand all use that
declaration. An ability's `params` are description strings, `{type, description?}` or an object schema (`Parts+Parameters.swift`). Date fields take period
words (`today`, `this week`) in the Mac's time zone; an instant keeps its own offset.

**The hand is what the agent comes back to.** The schema of `app` ends with the verbs a hand is born knowing (`AppActions.bornKnowing`) and every action the
agent's own mind has completed in three turns or more, native and its own alike, each once as `id(args)`. Up to 24 of the most used also show an answer form.
What was used once or twice is one `find` away, and an action in the hand is never suggested again beside the ask.

- A successful direct call by the model counts, also inside a script or a batch. A preview, an automatic call, an unknown outcome, and what an ability
  calls underneath do not (`TurnTracePersistLane.doneVerbs`). It lasts as long as the record's detail horizon, so a verb no longer used fades.
- **It is frozen for the process once drawn,** so the warm prompt cache holds. A form in the hand that changed or went since, and a verb that became
  a habit since, stand in the catalogue appendix of each turn; what the agent can call is not affected. A turn's catalogue never changes while it runs.
- `chat/hand.json` keeps the drawing. A relaunch keeps it when it was used within 3,660 seconds (the longest provider cache lifetime and a minute), belongs
  to this data root and life, and still gives the same digest with the same choice of answer forms; otherwise it is drawn afresh.

Each turn also carries the few actions outside the hand, and the pages, that its ask touches, by the same index with stricter evidence
([turn anatomy](ANATOMY_OF_A_TURN.md#3-nativeagent-prepares-the-working-set-in-parallel)).

On a model that writes its calls as text, the same `app` calls are read by the text-marker reader; one that gives a parameter twice runs nothing, and a
malformed one gets one correction.

## No loading lifecycle

Nothing is loaded or unloaded: there is no catalogue to open, no per-turn preload, no set of active tools. A schema change applies from the next turn.

`ToolNameAliases` binds the internal executors to app actions and
[`canonical`](../Modules/NativeAgentCore/Sources/DeskCore/ToolRegistry/ToolNameAliases.swift) is the one declaration of names. Internal names still exist
where executors, saved Trust keys and blocks need them; they are never offered to the agent, and a name the door does not know is an unknown call.
Arguments are checked against the owner's schema ([DoorArgs.swift](../Modules/NativeAgentCore/Sources/BodyRuntime/AppDoor/Arguments/DoorArgs.swift)) and held
decoded for that exact call, so preflight, the card's words and the run read one value. A model's `__` fields are dropped before the host adds its own. A
contract that cannot be read refuses the call. A failed read never becomes an empty list, and an effect that committed keeps its receipt when what is
shown afterwards fails.

## Extending the agent's reach

- **`web.read`** fetches a `url` afresh over HTTP in a private session without app cookies, cache or credentials.
  A later `find` can use that turn’s HTTP `source_id` to stay on the same edition. A fetch that began at a public address is never
  redirected to a private one; addresses are checked but the connection is not pinned to them, so DNS rebinding remains a residual. The page's main region
  comes first and `coverage.reading_order` says how the text is laid out. It reports a whole text only when transfer, extraction and selection all were. A
  thin or script-gated page reached by URL opens [through Chrome](../Extensions/NativeAgentChrome/README.md#webread-through-chrome).
  When Chrome gives no page the read stays partial and carries Chrome's failure. A failed fetch never opens a tab.
- **`web.search`** uses a configured SearXNG address, otherwise the user's search engine in a Chrome tab of the agent's own.
  Neither stands in for a failed search. On a Mac with neither, `no_search_route` points to a separate Mac window read.
  An empty result with `gaps` never proves there is nothing.
- **`chrome.hand_over`** gives the user a page only they can answer, with one card, and the errand waits on that card on the Desk: `handle` is the item it
  already is, `then` files its next step. It comes back when the page is past or the card is dismissed; no timer asks again. A second errand at the same
  address joins the same card ([a page only the user can answer](../Extensions/NativeAgentChrome/README.md#a-page-only-the-user-can-answer)).
- **The self** (`persona.read`, `persona.doc`, `persona.write`, `persona.append`, `persona.rest`) is held in mind and nowhere else
  ([the self](AGENT_IS_THE_APP.md#the-self)). A write is one change in mind, answered with the digest of the words it kept. `from` takes memories into the
  section, and they leave recall as graduated. `persona.rest` lets a paragraph leave mind and become one memory, still recalled: resting is not removing. USER
  includes eligible pins at read time and is read-only here.
- **Abilities** grow with `ability.save` and run as `authored.<id>`, their `face.action` or the verbs they answer; the [manifest](skill_manifest_spec.md) owns
  the form, admission and updates. Only the user can lift an off mark the user set. An ask like ones met before opens with
  [how they were done](HABITS.md#h3--keep-what-repeats-not-what-happened-once); nothing runs by itself.
- **Own lines and other agents' jobs** are `agent.job` ([jobs](agent-communication.md#jobs)).
- **Memories:** `memory.rewrite` with `context_topics` replaces the whole set of a correction, instruction or preference, up to eight phrases; an empty list
  clears it, and a turn another agent steers cannot change it. [What my hands learned](MEMORY_SYSTEM_MAP.md#what-my-hands-learned) can be forgotten, not
  rewritten.
- **GitHub** uses [the project’s remote or a GitHub.com address](CAPABILITIES.md#files-and-shell). The agent reads through the active
  `gh` account on a trusted Full Mac turn or reads public data without credentials. A failed account check stays a failure.
  `github.comment` is an irreversible send. A handed thread carries its identity and last update for comparison before sending.
- **`maps.route`** gives times without traffic and says so.

## Where actions come from

An action is declared natively in `AppActions`, by a part's header `answers`, or, for every runnable ability, as `authored.<id>`. The door registers an
answered verb on the part's page, checks its arguments against the declared schema, judges it by its declared class and the integration switch of its app, and
runs the part with `{verb, ...args}`. A native declaration of the same ID wins. An empty entry for one of the body's verbs is [a hand](HABITS.md#a-hand);
`find` and the page's `hands` say that one stands there.

Mail, Notes, Messages, Music, Chrome history and `mac.carry` are answered by shipped parts the agent can revise. The stem keeps the AppleScript executor and
its checks, Trust and the cards. A verb a shipped part answers never ranks below that part's class, whatever a revision declares: a send stays a send. One that
reads the user's files with no app switch over them needs Full Mac.

## Reads with a law of their own

- **`record.read`** reads the live attention notebook or [committed history](EXPERIENCE.md#reading-the-agents-own-record).
  A historical count takes one call. Under untrusted steering only the serving conversation’s history is available.
- **`turn.record`** is a turn as the app keeps it, never as anyone says it went (`TurnRecord`): its state, phase, clock and steps, one for each call the agent
  made, each with the state its receipt gave; an unknown outcome is `unconfirmed`. The newest 32 turns and the ones conversations show are kept
  (`no_turn_record` otherwise). It says `turn.step` whenever it moves, which is what a live view hears.
- **`turn.assembly`** shows the agent what would reach it for an opening here, with sizes, and what leaving exact lines out would remove. Only the agent
  itself, in its own turn.
- **`chat.working_memory`** holds one private choice or unspoken plan in this conversation; it appears in no receipt and is refused inside a script
  ([turn anatomy](ANATOMY_OF_A_TURN.md#3-nativeagent-prepares-the-working-set-in-parallel)).
- **`chat.search`** finds messages (`hits`) and matching titles (`conversations`). Word search also asks for the base forms used in [recall](MEMORY_SYSTEM_MAP.md).
  Exact mode keeps the phrase. A time alone gives one digest per conversation (`mode:"day_digest"`). With `full:true` the hits carry the saved text. `speaker` is who wrote the words, as recorded on
  that message (`owner`, a contact's name or `peer:<id>`, `myself`, `helper:<id>`, `unknown`); `relay` is how they arrived. An agent that quotes the user is the speaker of
  its report. Hits carry the same evidence as `chat.message`.
- **`app {page:"chat", item:<id>}`** reads any saved conversation without selecting it for the user ([conversations](session-conversations.md)). A part that
  failed makes the page `partial`, never `ok`.
- **`context.expand`** opens an exact pointer: `history:<session>/<id>`, `memory:`, `result:`, `kg:`, `body:<joint>`. Each prefix enters its own action's gate
  and has exactly that action's rights (`ContextExpandRoute.swift`). What another agent said in a chat is part of that chat.
- **`trace.recent`** gives events newest first. **`trace.receipts`** gives one line per dispatch, with automatic dispatches
  counted in `left_out` unless requested by name, turn or receipt. Its `receipt_id` takes one receipt or a list. Absence from an
  incomplete page proves nothing. `emptied_by` identifies restrictions. `trace.usage` gives model usage and `trace.calls` past
  calls with their arguments. A message receipt gains
  `later_facts` ([what a receipt knows](agent-communication.md#what-a-receipt-knows)).
- **`claude.worklog`** reads the file the Claude Code contact's own recipe names; with none it says `no_worklog`, never that nothing was done.

## One made thing

A made thing has one place, Make, and one set of contents, whoever looks and wherever from (`MakeStudio`, `BoardDocument`). Its contents are elements, each
with an `id` that stays: a sheet's rows, a document's paragraphs, a whiteboard's shapes and cards, a view's rows and settings, a film's places and sounds.
HTML on the shelf runs no script.

- **One act on one element.** `piece.put`, `piece.cross` and `piece.remove` change one element of a piece, or of the Desk's standing board when `ref` is left
  out. A `make.read` of a piece gives `parts_detail` only when its parts could not be read. The agent, the user in Make, in a pane and on the iPhone all make that same act. A value keeps its kind. `make.add` with `content` replaces the whole,
  in the piece's own kind; an element keeps its id only where the new contents surely hold the same one.
- **Everyone sees the newest version,** and an earlier one opens as it was and changes nothing. What the user sets in a view is saved with whose hand set it.
- **An act carries the version it saw** (`SeenPieces`). When the user has changed the piece by hand since, whatever came after, it is refused as
  `changed_by_hand` and nothing is written.
- **The next attempt is the same piece** (`MakeStudio+Coming.swift`): by `ref`, or by a path shelved before. `from` names the files it was made from, kept
  beside the version, and `changed` says what is different. When Make cannot keep a given one, nothing is attached.
- **A version can name its checks.** On a file or content, `make.add` takes `checked`, an ordered list of keys from this turn's
  [held reads](#scripts). Copy the receipt’s `checked` keys or use the read’s `dispatch_receipt_id` from the script. A key selects one `chat.message` window or `files.read` text window. For a `trace.receipts` row or a readable row from a script’s evidence set use
  `<key>#<index>` with the first row at zero. A masked, unheld, unsupported or out-of-scope selection stops the add.
  The version keeps the source identifiers, revision, window and coverage, including a PDF page selected with `at` and the receipt
  fields requested even when the payload was empty. Selecting a row again keeps those arguments. A different selection makes a new version even for identical bytes.
  The fresh look and `make.read` give the set's address, `ref@n`. Reading `make.read {evidence:"ref@n"}` opens the exact sources
  through the current turn's gates. The comparison reads the saved window before the caller's page limit applies to the answer.
  The ordered `evidence` rows give `index`, what it is `of` and `state` (`same`, `changed`, `coverage_changed`,
  `gone` or `unavailable`). Only a confirmed absence counts as gone. A script gets the current readable `value` with its action and
  arguments and can return just the discrepancies. Pass `next_from` as `from` if the set exceeds the script's room.
  Reading a receipt never runs the recorded action. Fresh searches remain independent of these checks.
- **A try is kept by itself** (`MakeStudio+Takes.swift`, `BodyCommands+Making.swift`). A file a command of the turn, or a running job of its work, was writing
  when it came, and that `files.read` then opened, is cloned into Make as a take, with the scripts the command named by their resolved paths. The answer's `take` names it. It joins
  the piece made before at that path, or the one piece whose script changed since, never one of the same kind alone; otherwise it stands with the work, unshown.
  It is no version and not on the wall until it is shown, attached or chosen. `piece:<ref>` is the version a piece stands at, the chosen one or else the
  newest, and `piece:<ref>@<n>` one version or take.
- **What the user says of it stays on it** (`MakeStudio+Said.swift`). A message sent with a version, an area or a moment held leaves a pointer on the piece;
  `make.read` and the work's fresh look read the words back from the conversation, so words deleted there are gone here.
- **Which version is the answer belongs to the work:** a step names it with `queue.update {id, best:{ref, version}}`, and the piece is marked with the last
  one chosen. A version some work chose is never pruned, and sending or exporting a piece without a version takes the one the work in that conversation chose, else the newest; when
  two pieces of work there chose differently it asks `which_version`.
- **What became of it** is kept: why it was made, and that it was attached, copied, saved out, opened, used for another or changed
  (`MakeStudio+Landed.swift`).
- Make counts unreadable items separately on Mac and phone. Other items still open. A linked item
  with unreadable details stays unavailable, and a failed folder read marks the list as possibly out of date.
  A door read never creates a shelf.

**A film is made of places** (`.reel`, `Reel`): `place` has `text`, `seconds` and `piece`, its take, with `in` for the second of the take it starts at and
`level` for its sound; `sound` lies under them from `at`. Their order is the film's order. A place with no take shows its words. `piece` names another piece,
`<ref>` for the version it stands at, so a newer one is in the film by itself, or `<ref>@<n>` for one version. The first moving take sets size and rate, else
1920x1080 at 24. It plays from its takes with nothing rendered (`ReelFilm`); a take that is missing or can't be read shows the place's words, and `make.read`
marks it `missing`. It is written as one video only when it leaves (`make.export`, `reply.attach`, `chat.post`, saved, copied or dragged out, opened on the
iPhone), kept under the piece's `out` and used again while its places and takes are the same. Work that has a film carries one line of it: how many places, how many
are still only words, and what changed last.

`make.export` writes a piece as `xlsx`, `csv`, `docx`, `pdf`, `png` or `mp4`, or as its own file, whichever its kind has.
`LeavingFormat` supplies the choices for export and attachment. The door accepts extensions with a dot or capitals,
and reads Excel as `xlsx` and Word as `docx`. On a film, `format:"mp4"` and omission give the same kept video. A view's rows are only what that version draws
(`no_rows` when none). A Markdown version keeps the drawing each picture named when added, even after a different take is chosen.
Edits copy the kept drawing for each unchanged address. Changing the drawing makes a new version. Word and PDF use those copies. For an older unbound piece link a unique kept export of the requested format
can leave again, with the original drawing marked unknown. Otherwise an unknown drawing stays out. Export and attachment answers name omissions in `left_out`. A page prints with no scripts and no network.

**What is attached is what was allowed.** `reply.attach` and `chat.post` take a picture's ID, a piece, or a file inside the Trust workspace, at any size. It is
copied once at that moment under the name of its own bytes (`KeptCopy`) and that copy is what every door sends, checked again each time; one that is gone or
changed is not sent, and is said. How much goes is the door's own: the Mac shows the kept copy whole, and Telegram (50 MB) and the phone are sent a smaller
copy when it is larger, made as it leaves and said (`KeptCopy+Smaller.swift`).
A reply keeps the chosen piece and version on the attachment. A question about a marked moment
names that cut and any newer version at lookup. Only the marked copy supplies the pictures.

**The standing board** is the `table` ref; [Desk](DESK.md#table-and-pieces) owns what it means and `ToolDispatcher+TableChange.swift` its checks. A position comes
from `x`, `y` or one anchor, never from a guess. A card stands for a Desk item only there; crossing it closes the item only if the item is still as the call read
it (`table_text_changed`). The window draws the last reading with what the hand holds laid over it, and lets go of that when a newer version comes.

## Files and pictures

- A [project name](CAPABILITIES.md#files-and-shell) in a path or working directory binds to one known folder before Trust sees the call.
  Its absolute path carries the usual file ceiling, approval and sensitive-path checks.
- `files.list` with `recursive:true` searches a tree including home by name or picture type. `next` pages that same search this turn. `files.read` with `tail:true` starts at the last complete lines of a text file.
  Both use the usual [positions and bounds](CAPABILITIES.md#files-and-shell).

- **`files.read`** of a file, a folder with `match` and `query`, a page or an area ([positions and bounds](CAPABILITIES.md#files-and-shell)). Relative paths resolve
  once from the workspace root, and the app's own `docs/` paths from the app; neither tries the other. A sense's failure on a file is returned as itself.
- **A comparison** uses a [numbered sheet](CAPABILITIES.md#files-and-shell) of ordered `paths` or a folder with `sheet:true` and optional
  `match`. The turn holds the original path and revision behind each named cell. The sheet has its own image ID. Both `files.read` and
  `reply.attach` check access again and refuse a changed original. Attaching the readable set checks each in order and reports any gaps.
  A single picture read keeps its usual detail.
- **What a file looks like** comes with it (`Sight`). A movie or timed GIF shows samples labelled at decoded times. A TIFF shows its pages.
  Image attachments use the same sequence views. Without vision, OCR identifies the first page or frame and the sequence length.
  Other views include a picture, a sound as its wave, a document's pages, an HTML page without scripts or network, a
  3D file from four sides. `at` is one of them at full size, `crop` a part. The Read PDFs setting stands before every way of opening a PDF, and the Word
  setting before a Word file. A page whose text held something secret is not shown. PDF pages open with their text. Chat, file queries and
  folder searches share versioned PDF pages and Word paragraphs, redaction and coverage. Each hit gives its page or paragraph and the total.
  A text grep counts these documents as gaps and offers a [document search](CAPABILITIES.md#files-and-shell). The document reader checks the version against
  the same source used for search. Word files with no extractable text stay unread in text coverage and can still open visually. Search draws no previews.
  For other binary documents recognized by macOS, a preview alone gives no text coverage. The agent can inspect the open window
  with `mac.look`. The suggested `mac.go` opens the file in its app as a separate act under Trust.
- **What a file sounds like** comes with a single movie or recording. `SoundHearing` gives [levels and timing](CAPABILITIES.md#files-and-shell),
  silence and clipping. A whole read adds [the words heard](ANATOMY_OF_A_TURN.md) and sounds the Mac recognizes. A close read measures
  the selected stretch. The file must still match the opened version before the agent receives the reading.
- **Picture reads share the round's room.** The fitted request, output allowance, pictures already held and provider limits decide what fits.
  A single path and a folder match check room before opening each picture, allowing for a full view and charging the delivered size.
  A folder starts the same way with `offset:0` or no offset. Without vision, an ordinary image read returns the file reference,
  `image_pixels:false` and locally recognized words. Those words count as text and the folder's usual text limit applies.
  `pending_pictures` counts views left unread. One `next_call` gives those reads in order, including their `at` and `crop`.
- **Every picture a model sees** is upright and no larger than that model takes in whole (`PictureLimit`). `width` and `height` are as seen, `source_width` and
  `source_height` as stored. Inside a script, or without a place for an image, the answer says `image_pixels:false`: checked bytes, seen by nobody.
- **`reply.attach` puts a picture or file in the current reply.** The answer identifies the reply surface when known.
  Selection for the reply proves neither delivery nor sight. It stands after the paragraph that held the last word before it wherever the reply is read. Pictures from the last seven days can be sent by their ID. A generated image goes with the reply by itself.
- Before a call changes a file, the agent meets [how that file stands on this Mac](ANATOMY_OF_A_TURN.md#5-the-model-answers-or-requests-a-tool).

## Views

A view is a face over something live, in the agent's hands and the user's. Living views is what it is,
the one renderer how it is drawn, HUD where it stands on the desktop, and `pane.show`'s own guide what
to pass. The laws of the door on it:

- **It shows a thing.** `pane.show {of}` shows anything the app opens, a file, an address, a Make piece or a read, and composes a face by the shape
  of the answer when none is given (`ConversationPanes+Shape.swift`). A `face` is data; `code` is `function face(input)`, a projection run on CPU
  with no actions, no notebook and no model.
- **It reads with the asking turn's authority,** and only reads: at most eight, named in `reads`. Each runs once through the turn at the show, for the
  pane, so it marks nothing as seen by the turn. Afterwards each runs as a page's own read, only while the view is in sight or rests as its line. A
  failed read keeps its last good value and says since when. The input is masked, so a credential stays masked in the drawing.
- **Its sources are admitted where it is published** (`ConversationPanes+Sources.swift`): a file by the attachments' fence, an address only where
  `browser.open` would open it without a card, a piece at its version. What is refused or missing is drawn as that, never as a blank. A live page is
  not the user's logins and plays only on the user's gesture. A file's grant never leaves this Mac.
- A fixed face given to `pane.show` can give `blocks` in place of `sections`. Each block’s key names its section.
  A block with just a key and text is a document. A table row’s one stray field can spell an absent, unbound
  `label`, `value` or `status` with one letter doubled. The resulting sections are checked, held and read back in the usual form.
- **A bad face shows nothing** and is refused as `bad_face`, naming every fault by its path. What the agent made and has not shown is held for the
  turn (`HeldDesigns`, the newest eight): `dry:true` tries a show whole without showing it, `tried` shows exactly that design later, and `repair` mends
  a held or refused one by path. The suggested repair uses the validator’s paths, including quoted keys, with null for stray fields in a composition. On a dry show, `widths:[320,640]` in place of `width` draws the same admitted
  face at each requested width in order. Each image names its width and surface. A real show reads afresh.
- **The answer says where it is** (`presentation`): `visible`, `in_conversation`, `drawing`, `held`, `other_conversation`, `waiting_for_advanced`,
  `closed_by_user`, `closed`, `folded`, `covered`, `resting`, `undrawn` or `unconfirmed`. On a live show, `on_screen` reports
  whether the Mac confirmed visibility, even on a repeat. The phone draws its own view. Neither proves the user read it.
- **A turn the user did not start** may show nothing: `owners_screen`, except in Full Mac.

`pane.show {view:"steps"|"screen"|"make"|"table"}` checks the selected Work pane and its host or the table window.
For a Make piece the answer is what the open piece itself says it shows
(`MadeSight`). Without that reading the presentation is unconfirmed. A picture counts as shown only when the drawing matches the current revision of the file. A version the user picked stands
over the one the agent asks for. Closing the Work pane holds against that turn's later shows. Where a
view has no Work pane (Simple, Agent, and Steps and Screen in the HUD) it refuses `work_pane_unhosted`; the table is a window of its own.

### A view rests as its line

A view has one line, a few words or a figure, and a tone (`ViewLine`): the face's own, else its first figure, else what the thing says of itself. A
read that fails makes the line say so and since when, never a value.

Only a turn of the tone to `attention` or `failed` is news. The live line rises on the card.
A press opens the view beside it and a second press puts it back (a watch).
Only the whole result in sight on the card or at the top of the opened view earns a reading.
The card joins lines with spaces. A quick close leaves the result unread. A watch set to end
when done waits for a reading of the same showing and full text drawn from the current answers.
An unchanged answer stays fresh with each successful read. Once read, the same tone can be
news again after the user sees it calm. If sent back, it waits for the user to open it.

`until` says how long it stays (`ConversationPanes+Until.swift`): `done`, the default, until its line says done; `closed`, for one the user asked to
keep; or a time (`"in 15 minutes"`, `"at <ISO time with offset>"`), which needs no queue step. A new showing replaces the deadline.

An ending stops its reads and levers and publishes the last drawing. A view that reads its turn's `turn.record` always reads the turn that showed
it (`turn_record_other_turn` otherwise), and settles on the finished turn. One out on the desktop leaves as soon as the user has no hold of it; one
the user moved or acted in stays, a still, until it is closed.

### A view's one place

A pane is in one place at a time, owned by its showing (`ConversationPanes.Showing`), so nothing meant for an older showing reaches a newer one.

- **In its conversation.** The saved row of the show names the pane and that showing
  (`ChatMessageMetadata.views`), its still on disk before anything else changes; a still that cannot
  be saved refuses the show `view_not_saved` and the older showing of that name stays, and a row
  that was not written ends the showing. The transcript draws it there (`TranscriptViewPlace`),
  live, through the pane's one session, door and slot, at its natural height up to 480 points (less
  in a small HUD chat), then scrolling inside. Send stands under it when it has controls; Keep, Take
  out and Close are quiet words on hover or keyboard focus, always there to accessibility and in its
  menu. It reads only while in sight; out of sight it keeps its height and session, and its page,
  movie or mockup rests as the user left it. A contact's thread draws a view shown in one of its
  conversations the same way, under the last words of the turn that showed it, or the message
  that started that turn when it said nothing. Arriving or changing height, it never moves the line being read in a new answer; a conversation just opened holds its opening line. A
  conversation keeps its newest 12, live or waiting to come back; older ones settle.
- **In the card:** one line while the HUD is up, true all the time, with no window until it comes out.
- **Out:** on the desktop in the HUD, or in the Work pane's Pane tab. The user takes it out by dragging or a menu, and any row of any page too, except
  on Trust and a row that answers an approval. The agent takes it out only by `place`, `x` or `y`.
- **Ended:** the still of that showing, with links and copying and no levers, kept with the conversation
  (`chat/views/<conversation>/<showing>.json`). It holds no secret field, call, read or file grant. The phone draws it too.

**The user's hand wins.** A pane the user dragged, sized, folded or is touching is not moved; the answer's `held` says which part was not taken and
why, and it is not remembered. What the user set in a view stands through a new design (`settings:{stand, fresh}`) unless `reset:true`. A place is `place` or
`x` and `y` (−20000 to 20000 points), a size `width` (160 to 8000) and `height` (100 to 8000); outside that is `bad_frame`. `pane.room` reads where
everything stands and moves nothing.

**What lasts is a piece in Make.** Keep turns a pane into one ([one made thing](#one-made-thing)). Any other pane that closes is forgotten. One still
open keeps its ask in `panes.json`, never its drawing or a file grant, and comes back after a relaunch when its place comes into sight, through the same show and its admissions; one that cannot is listed closed with its
`fault`. `pane.hide` closes a pane and only looks in this conversation, `all:true` in every one.

**A tap can be the user's word.** A row or canvas item with an `ask` starts one turn in the pane's conversation with what was asked and every control's
value; Send does the same for the whole pane. Only the user's tap at the Mac fires one, it adds no authority beyond a message from the user, and it
waits while the agent answers there. Send, Keep, Take out and Close are bound to the showing they were drawn on (`pane_replaced`).

**The agent's own eyes and hand.** `pane.look` draws a pane apart from every window, whole or in parts, `pane.read` gives back what `pane.show` last
accepted and what its live pages say, and `pane.set` moves its controls as the user's hand would. The value stands even when the drawing breaks;
`drew` and `broke` say which. Send and Keep stay the user's.

**What the user points at** (a thing held in a pane, or words selected in the transcript) goes with the next message as one framed sentence, told
once, apart from the user's own words and never as a request (the user's hand).

`hud.set` moves the chat, locks the layout and sets the glass, through the HUD's own controls; `pane_in_hand` refuses it while the user holds the
pane. Words stay readable on any glass: `GlassLook.drawn` limits what was asked, and the answer gives the contrast.

## The Mac

`mac.look`, `mac.act`, `mac.carry` and the rest of the Mac verbs are the Mac hand: how a look moves nothing, how an act is
posted and heard, what it came to, and how the hand yields to the user. A [sense](SENSES.md) can stand between a place and its page; `raw` reads past it.

## A press on a page

A press in Chrome (a click, a double click, a key, a drag, the send of a field batch) carries what it sets off.

- **Under Full Mac it goes.** Nothing is asked and nothing is read first.
- **Where the posture would ask,** the press goes at once when the page's own structure shows that nothing leaves the page
  ([`onlyInside`](../Extensions/NativeAgentChrome/protocol/PROTOCOL.md#acts)). Otherwise the page is read and the agent's own model is asked one question, by
  the control and not by the aim: nothing, sends, buys, deletes, signs in, or cannot tell (`SetsOffJudge.swift`). No list of button words decides, in any
  language.
- **Anything but nothing** comes back as the call's terms (`PagePress.swift`): the site, the control, the total the page shows, what the form holds. The call
  then has the class of what it sets off, so Work asks, Safe refuses, and the card says the terms. The yes holds only for the same element in the same
  document, including both ends of a drag. The page is read again before the press. Missing identity or changed terms end it unsent. A caller cannot supply terms.
- A turn steered by an agent the user has not trusted asks before every act on a page. `only_inside:true` presses only where nothing leaves the page and
  otherwise returns `sets_off`.
- When a control disappears, changes form or moves to another section before input, the refused press keeps its code and `dispatched:false`. One read supplies
  `page` and `current_rows.source.choices` (also `destination` for a drag) on the action result in `AppError.receipt`.
  Choices use the displayed `node_id`. A name match is only a hint. A read showing content loading says `unseen` for a missing control.
  A failed read says why. Earlier field effects stand. The agent never repeats the press automatically, including a form submit.
- **An end that was not seen:** the same press again on the same control shows the page first; the one after it goes.

A batch of fields goes only into the site it opened or read, one document and one form, and stops at the first field that did not keep its value
([a held form](../Extensions/NativeAgentChrome/protocol/PROTOCOL.md#a-held-form)).

## Words and files sent out

**`chat.post`** puts the agent's words in this conversation, or an open one with the user named by `session_id`, and knocks where the user's notification
policy says. Its route is read first, and one that cannot be read stops the post instead of choosing another place. The same words in the same turn are
one message; there is no hourly quota, so a correction reaches the user at once.

- Its receipt keeps the words in the transcript (`message_facts.accepted`), the knock (`knock_id`, `destinations`) and the reading by the user apart; the
  last is unknown without evidence. A repeat after an interruption files only a knock that was never filed.
- It may carry one picture or file (`image`, `path` or `ref`), admitted as `reply.attach` admits it; a refused one posts nothing. A door that took the words
  is never sent to again, and `destinations` says when the file did not go.

**`chat.reply`** returns the `delivery_id` and the saved row. A refresh or CloudKit's acceptance is not reach.

## Settings and refusals to know

- Settings pages, levers and actions share one checked reading. An unreadable setting is unavailable, never assumed, and a phone row that cannot be read is
  shown read-only with its cause. A Mac integration's page carries its own Trust setting.
- Thinking levels come only from the selected model's own description.
- An act that landed keeps its receipt when reading the page afterwards fails: `readback_failure` asks for a read, never for another write.
- A missing file names its nearest existing folder. A failed read says it changed nothing.
- An error in ability JavaScript names the ability, version, line and cause, and in `holding` the shape of what the line read, never its content.
- Desk writes are serialized by the store. Only a stopped run with a checkpoint holds Desk items, those its own receipts name, until it is resumed or
  released (`DeskHolds.swift`).
- An ability's file changes compare the app's protected stores without letter case, also for paths that do not exist yet.
- **A helper's notebook** is written by the helper at work with `bot.learn`, and only by the agent from outside (`bot.update`). It holds the newest dated
  notes within 4,000 characters, comes to mind each time that helper works, and never reaches or is written by a turn an untrusted agent steers.
- **In the card.** Where a watch rests while the HUD is up: one line under what the agent is doing, true all the
  time, since its reads stay armed under a demand of its own that is no look (`FaceDemand.line`: `pane.look` still
  answers `on_screen:false`). It has no window until it comes out. With the HUD down it is in its conversation, and
  its line is in the card again when the HUD comes up.
- **Out.** The user drags it by its title or picks Take out: onto the desktop in the HUD, into the
  Work pane's Pane tab in the window. In the HUD the user also takes any row out of any page, by a drag or its menu:
  it stands where it was let go as a live view of what the row opens, or of the row itself (`FaceTakeOut`,
  `ConversationPanes.takeOut`), except on Trust and a row that answers an approval. What the user took out stays exactly
  where they put it, its folds and snaps with it, across a relaunch. The agent takes a view out only by `place`, `x` or `y`. Its place
  is then one quiet line; that line or Close, the user's or the agent's, puts it back. One out on
  the desktop goes to the Work pane when the HUD goes down and back out when it comes up. A show
  with no row to stand under (a saved part's own thought) is out from the start.
- **Ended.** Its line done or its time over, closed in place, or shown again elsewhere, it keeps that
  showing's still and time: no reads or levers, no newer version of a piece; links and copying work.
  The still is `chat/views/<conversation>/<showing>.json`, masked and at most 2 MB, archived,
  restored, cleared, exported (its title, time and words) and backed up with the conversation. It
  names what it carries, so it holds no secret field, call, read or file grant, and a field with a
  secret's name is masked: a file is admitted afresh and shown only while it is the version drawn; a
  movie or live page is named, not played. One missing, unreadable or too large says so in one line.
  The phone draws it from an optional field on the row (`viewFacesJSON`, up to 48 KB a still), sent
  when the view settles.

A turn the user did not start may not show a view, in the conversation or out of it: like every
action on the user's screen it refuses `owners_screen`, except in Full Mac.

Out on the desktop each pane is a window of its own (`HUDPane.own`, keyed by its page key;
`HUDController.framePane`), placed, sized, dragged and resized apart from every
other, as many at once as the agent shows; no cap, since nothing breaks without one.
The agent places it with `place` (`center`, `left`, `right`, `top`, `bottom`,
`top_left`, `top_right`, `bottom_left`, `bottom_right`, on the display the pane is
on) or `x` and `y`, the glass's top-left corner in points from the main display's
top-left with y down (−20000 to 20000, so any display; either beside `place` moves
only that axis), and sizes it with `width` (160–8000 points) and `height`
(100–8000), either alone keeping the other and the pane's resting corner: the top-left, or the right or bottom edge when the pane sits flush against it; an open pane eases to its new size. Given no `height`, a pane is as tall as its drawing: it opens at the drawing's height and follows it as it grows or shrinks, its resting corner held, between a floor of the title bar, one row and the strip and a ceiling of the lesser of 70% of the display's visible height and the room between its resting edge and the nearest other pane that way, or the visible frame's far edge, so it never grows over a neighbour or off the display, past which the face scrolls; a show of a pane that follows its drawing answers once the revision it published has measured (body, bar and strip) at the pane's own width and the window has taken that height, so the answer's frame is the settled one and `settled` is true; when it cannot, `settled` is false and the answer says why in plain words (a newer show replaced it, its height is fixed, the user's hand has it or has folded it, it cannot draw, said at once for a revision already known not to, it closed, or the call was cancelled), and a pane closed before its window opened answers that its window is not open (`presentation` `closed`); the window settles every wait on a revision its pane's slot no longer publishes, once each, as soon as it sees the newer presentation published (drawn or not), and a late show of a displaced revision answers at once without touching the newer one's wait; a `height`, or the user resizing the pane by hand, is exact and ends that for the pane. Width never follows the drawing. The window process
fits them to the visible frame of the display the pane lands on; the floor keeps
the title bar's grip and Close usable. A value outside its range, or a `place` not
listed, refuses `bad_frame` naming its `argument_path` and shows nothing. While the
user is dragging or resizing that pane the user's hand wins, and while the layout is locked
the lock does: nothing moves, the answer's `held` says which part (its place, its size or both)
and why, and that part is neither remembered nor applied later: a placement exists once the
window has accepted it, so one held, replaced by a newer show before the pane opened,
cancelled (its window, not shown yet, goes with it), or asked while no window answered or the pane is in its conversation is written nowhere,
and asking for it again asks afresh. The first showing of a pane
that has no place yet is placed, locked or not. A folded pane given a place stays an orb and
its orb goes there. A
new pane given no place is measured once at its real width, unseen, and opens at its real height on the free spot nearest beside Presence, the desktop's windows read once for it and for the answer's `front`: inside the
visible frame, its glass a margin clear of the other panes, the frontmost app's
windows (when the app itself is in front, as while the user types in the HUD, the
app's whose window stands frontmost behind it) and the pointer; only when the screen holds no such spot does it step down and right past
any pane whose top-left it would share. What is kept in `HUDLayout` under its key, whether the agent
placed it or the user dragged it, is its standing: its display, its snapped edges or share of the free
room there, its size, whether it is folded; the frame is worked out from that and the displays there are
(HUD, Memory). Depth is the user's: a first showing and a show that gives
a new place come in front, yielding to a resting pointer; a re-show, a new version, a deadline or a live
read changes no order and takes no focus, and panes come back in the order the user left them. A show
that repeats the position (or the size) it last gave an open pane does not move (or
resize) it, so a pane the user dragged stays where they put it; only a new position
or size from the agent moves it. The title
bar's Close on a live pane is the user's tap on its Close lever (the same act,
admitted the same way), so the pane goes back into its conversation; on a kept page's window it only hides
the window, which the places open again. A put-back pane keeps its frame for the next time; tossing it forgets it. A kept page's window keeps
its frame across closes. Keep moves nothing: the pane stays where it is. Kept pages, places and
threads stay in the single page pane; Look, Make and Sense show in the HUD's Work
pane beside it, so the page stays. `pane.room` (a read; nothing moves) reads the room, and
every `pane.show` and `pane.hide` that reaches a window process answers with it as
`room` (`PaneRoom`): `displays` (each display's visible frame), `hud` (the HUD's own
panes on screen: presence, the agent's card; chat, small or open; page, work, palette), `panes` (every pane window of
the agent's, with its `conversation`) and `front` (the frontmost app's on-screen
windows, read the same way, each named by the app, frames only, from the window list's bounds, which
need no Screen Recording grant; never the app's own; `null`, and said so, when
unreadable or when no other app's window shows), each
`{name, x, y, width, height, display, on_screen}` where the glass is, in the same
points `x` and `y` take; a show also answers with `frame`, that pane's window. A
window still settling toward a place or size is reported at the frame it settles
to, so the answer carries the frame applied. With
the HUD off the Work pane's Pane tab shows the pane last taken out of that
conversation, and place and size are not applied; the answer says so. A pane is
one pane wherever it shows: what the user typed, selected, unfolded and scrolled to
goes with it from its HUD window to the Pane tab and back (and is let go when the
pane is), and leaving the HUD turns the Work pane to its Pane tab when the pane it
holds for the open conversation, the one last taken out, was showing in its
own window. With several there, the tab shows the one the user last took out and its title opens the others. A show
(`presentation`), `pane.room` (`panes`, each pane this conversation holds with its `presentation`,
each HUD pane resolved on its own; the closed ones a show brings back are in `closed`) and `pane.look` (`presentation`) all answer
with the one presentation the window reads from what it shows and from the presentation
a live host has mounted on screen, judged with the asking turn, in the window's words:
`visible` (its current presentation in sight in the conversation, mounted in its own HUD window, or on the Pane tab
of the open conversation in Advanced with the Work pane on that tab), `in_conversation` (in its place, not in sight), `drawing` (its
place is open but that presentation is not drawn yet), `held` (on the Pane tab behind
another pane, another tab, a closed Work pane or a hidden window), `other_conversation`,
`waiting_for_advanced` (the window is in Simple or another view that draws no Work
pane), `closed_by_user` (the user closed the Work pane during the asking turn), `closed`
(its HUD window is not open), `folded` (the user has folded its window to an orb; it goes on there), `covered`
(drawn in its HUD window, but something covers it or the display is asleep) or `undrawn` (the window could not draw it, and why). Whether a pane is in its conversation or out of it, and out to
which host, is the body's fact, carried in the ask for each pane (`PaneRoom.Standing`), never inferred by the window: a
pane in a conversation the user does not have open is `other_conversation`, never `closed`. A control or
form the packet gives no setter is bound to the pane's own `pane.set`: what the
user moves is kept by row id in `controls` and the face drawn again, and no turn
runs. A face is drawn
again only when its input changed (a control moved, a read gave a different
answer, or a read went stale or fresh again), and published only when what it drew changed, except that a move
the user's hand made is always published. While the user drags
a slider bound to `pane.set` at the Mac, its value goes out as it moves, one at a time, each after the last move was
accepted; the value let go of is sent even when a move before it was refused, and an unchanged value sends nothing; a canvas `handle` or numeric chart line with `control` naming that slider's row is
the same control in the user's hand, set the same way (only a row the pane's own setter sets; a mark with a
handle never asks). What the user holds in a pane (a thing with an `about` name,
clicked) is the user pointing: it is in `pane.look`'s words, and it is that conversation's hand
(one-renderer.md). Exploring in Read drawing or with
VoiceOver leaves the hand alone. Ask about this takes the named mark on that showing without
calling the mark. A chart press also keeps the exact
reading and drawing time, or the printed table cell with its row and column. A conversation has one hand: the words the user selected last in
the transcript, or one thing by its name (a message, picture, file, step, table row, code block, view, another agent's exchange).
What the user sends carries what was in it at the press, and the agent is told once: when the message is saved the body
writes one sentence, whose message and when with its pointer and the words quoted in full up to 2,000 characters, or 16,000 for words from outside, which stand nowhere else (it says when
they are cut), or the thing and, quoted under it in the same frame, its names and addresses each on a line of its own. Secrets come out of the whole
before anything is cut from it. What the user pointed at is looked up at admission: words or a message no longer there are not sent, and the line and the
sentence both say so. The
sentence is part of that message in history from then on, in front of the user's own words; it is quoted as what the user points at and
never as a request, another agent's words are told as that agent's, and `text` stays the user's words alone, so
nothing that asks what the user said reads it (`chat.message` gives it apart, as `pointed_at`, and where they cut in on a spoken answer as `heard_to`). Send and an ask, which save no message, keep it as its own field of
the turn they start and in that turn's checkpoint, never inside their words. A pane is live only
while a window holds its page on screen (`LiveFaces`, told by `PartFaces` when
a page comes into or leaves sight; a pane folded to an orb is out of it): unseen, nothing reads; seen again, the face draws
again with its reads' true ages, missing readings run, and caused readings refresh
unless checked within five seconds, with `turn.record` exempt from that delay. Afterwards a read runs as a page's own read
(`tools.pageRead`'s path, the app's authority, the same action and args); a
failed read reaches the face as `{error, at}`, beside its last good `value` and
marked `stale` when it had one; a read that stops answering on its interval is
marked `stale` by its own hold on the one clock, the one redraw time alone
causes; a face that throws or draws no face keeps its last good drawing with what is set in it, and says
that it broke and why beside what broke it, until it draws again (one that never drew shows that row alone). The value set
stands either way, and the user's own press is answered with the break. The agent reads the same break, with its cause,
revision and mend, in the view's words and as `drew:false` and `broke`, the next time it shows, sets, looks at or reads the view. The stem's levers beside
it are the user's: Send, Keep and an ask first set the edits still pending in the
pane's own setters (its text fields, folded, filtered or not, and its forms, through the
form's own validation), after a slider's or a handle's last value has its answer, one at a time, each once the last one is drawn back and
only while the same presentation still holds that control, then act; when one is not taken the fields keep what the user wrote, the act says so and
nothing is sent or kept. A setter the packet gives is never run this way: its draft waits
for the user's own submission, and protected entry is never touched. Send (drawn only when the face holds a control or an ask; a
pane that only shows has nothing to send) starts one hidden card-answer turn here
with the words
`The user sent the pane "<title>" (<id>). Its values now: …`; Close ends it, or puts back one that is out.
Send, Keep, Take out and Close are each bound to the showing they were drawn on (`shown`), so one drawn before a re-show
refuses `pane_replaced` and the newer pane stays. So is a press on an item of the app's own drawn in a pane by `of`
(`ConversationPanes.passed`): it runs as that item's own page runs it only for the showing, row and call it was made on and while
they are still drawn there; while its source does not answer, the item is drawn without its acts.
Keep makes the pane a piece in Make ([one made thing](#one-made-thing)) and leaves it open where it is, now that same piece;
`make.add {pane:"<id>"}` is the agent's own hand on the same act, and a second Keep answers with the piece it already is. A failing face
is not kept (`face_failing`), nor is one that follows a turn, which ends (`follows_a_turn`); Keep is drawn unavailable with why, and the
pane stays. A link on the pane (an approval's included) is
followed through the page's own link handler, an approval opening its detail sheet,
and a link that fails says why under the pane.

`hud.set {chat:"away"|"small"|"open", locked:true|false, glass:{tint?, clearness?}|"default"}`
takes any of them (`chat:"folded"` is read as `away`; away is in the card, or an orb at the place the user gave the chat).
`locked` holds every pane where it stands against the user's hand and the agent's `place`, `x`, `y`, `width` and `height` alike; folding still works. `chat` and `locked` change the HUD through its own controls
without taking keyboard focus and return both current values and the
`pane.room` reading; a change while the user is moving or sizing the pane it would touch
refuses `pane_in_hand` and changes nothing; they require an attached window in HUD view and name the
current view when they refuse outside HUD. `glass` is the HUD's glass look (`GlassLook`), the one material its chat,
presence and panes are drawn in: `tint` is `#RRGGBB` or a tone token (`accent`, `good`,
`warn`, `bad`), `clearness` how much desktop shows through, 0 (solid) to 0.7 (clear); with
none set the glass is today's, black at 0.33, and `"default"` goes back to it. It is a
preference (`nativeagent.hudGlass`), saved without a window (beside `chat` or `locked`, once the window has applied them), and every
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
(`issue`) when something does. Keep carries the pane's glass into the piece. A bad look refuses `bad_glass` naming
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
`pane.look {id?, page?, surface?: "conversation"|"hud"|"window", width?}` (a read) has the
window process draw the pane (or `page`, a kept page of its own) with the
shared `FaceView` and its Send/Keep/Close strip (on the HUD look the bar carries the
title and Close, so the strip there draws neither; held at its foot, as the live pane
holds it: the face scrolls above the strip, which no face pushes out of view and no filter hides; a drawing past the height cap cuts the face, never the strip) in a window never ordered in,
at 2x (`drawPane`, `PaneLook.swift`); on the HUD look its glass is the solid ground of its look (the pane's own over
the HUD's), and in the conversation it is drawn whole, at the conversation's width. `surface`
defaults to where the pane is now, else the conversation (a kept page, the HUD). When `width` is omitted, a pane showing in the HUD is drawn at
its window's own width and height (the glass, as `room` gives it), the visible Work
pane at its measured width, an offscreen window drawing at the Work pane's stored
width, or 420 (HUD) or 520 (window) when no such width applies; with `width` it is
drawn that wide, as tall as it runs. A widthless look at the visible Work pane
reports `pane_layout_pending` while its first measurement is pending. Widths are
`pane.show`'s, 160–8000 points (`PaneRoom.widths`), and the answer identifies a
measured width limited to that range. It also says, for a pane, the same one
presentation a show answers with (`presentation`, judged with the looking turn), and for
a kept page whether the user has it on screen (`PartFaces.seen`). A look at a closed pane a show opens again
draws nothing and reopens nothing: it refuses `pane_closed`, saying how to bring it
back. A drawing is at most 2,400 points tall: the answer says how much was drawn of how much (`drawn_from`, `drawn_to`,
`drawn_of`, `drawn_has_more`), and `next:true` draws the part below, of that same drawing at the same width (`PaneLooks`, held by the
turn), saying so when the view has changed since. With several previews, `width` selects which to continue, otherwise the last one continues. The image reaches the turn the way a look's pixels do, with
no frame_id, beside the pane's words, and stays with the turn even when another step of
the same call fails: a call's delivered images are dropped only when it was stopped
(`TurnEngine+DispatchRound.swift`); with no window process it refuses
`no_window`. Kept page lookups return inventory and claim failures from the
page owner, including `page_claim_conflict` for competing claims. A successful
inventory read with no matching claim returns `no_page` and names available kept pages. The pane lookup
covers this conversation's panes; `id` may be left out only while it holds one, and
otherwise refuses `pane_id_required` naming them.
`pane.read {id?}` (a read) reads the pane back. Its answer key is `declaration`: what
`pane.show` last accepted for the pane, as a value the agent can pass back (`view`, `id`, the
title the agent gave, `of`, `face` or `code`, `reads` and `keys` as given, `until`, the pane's own
`glass`, and for a pane with an ask the `place`, `x`, `y`, `width` and `height` it last
gave), masked as the turn's trace masks arguments (`TurnTraceRedactor`), whole, needing no window (`ConversationPanes+Declaration.swift`).
`revision` is the presentation identifier that `pane.show` also returns. A re-show gives a new
one. Live redraws, glass-only changes and the user's moves can keep it as the content changes.
`drew` says whether that revision draws, `broke` why not and where to mend it. When masking changed any part, `declaration_masked` is true and those parts must be given again, not passed back. `pane_state` is `open`,
`closed` (from its ask in `panes.json`, with `closed_at`, no
revision and, when it could not come back, its `fault`) or `waiting` (not back since launch: it comes back once in sight, or
with the HUD when it is out); an id nothing holds refuses `no_pane`, since a pane with a deadline or one that reads its turn's record keeps
`closed` (a pane that could not come back, from its ask in `panes.json`, with `closed_at`, its `fault` and no
revision) or `waiting` (kept until closed and not back since launch: it comes back once in sight, or
with the HUD when it is out); an id nothing holds refuses `no_pane`, since a pane shown until its turn or a time keeps
no declaration once it closes. Then it reads each view in an open pane as the window holds it: a source
that failed to load or play after admission says why, and each live page gives, from one
snapshot of the page the pane was admitted with, the address it is on after the user's
clicks, its title and the text in its viewport, or why it could not be read (refused, not
seen, an earlier source still in the window, failed); every field and the words built from
them pass the redactor `browser.read_text` uses, an address loses its user and password, and
the answer names the pane in `whose`; with no window process the views are said unread
(`views_unread`) beside the declaration.
`pane.set {id?, controls:{row: value}}` moves controls as the user's hand does
(the control state is kept, the face drawn again, reads untouched) under
`pane.show`'s gate and fence, never carding; a row that is no control, or a
value that does not fit it, refuses naming `args.controls.<row>` and moves
nothing, and a pane that is over refuses `view_settled`. It answers with the pane's words and whether the view drew with the
value or broke: a value taken is not a drawing drawn, and it stands either way. Send and Keep stay the user's;
`close:true` and `pane.hide` are the agent's Close.

A step in `actions` may carry `step`, its name in the agent's words, beside its
call; an action declaring its own `step` argument (as `ability.read` does) takes
the flat `step` as that argument. `say` sits beside a step the same way ([say](#say)). The list has no language of its own: a call
that sends `expect`, `as`, `cleanup`, `then_say` or `with` beside an action that
declares no such argument, or a list whose step still borrows a value as
`{found: "…"}` or `{only: "…"}`, is refused whole (`retired_batch_keys`) in one
sentence that gives the script form, and nothing runs. Checking a result, passing a value
from one call to the next, putting back what a failed deed moved and answering
from what came back are ordinary code in a script. `AppToolExecutor+DoorBatch.swift`
owns the receipt fields.

Whether an answer reads on past what it carries has one judge
(`AppToolExecutor.doorReadsOn`, `AppToolExecutor+ListCoverage.swift`), used by a
read's recorded coverage and a script's held observations, in this order. First
the whole result: a partial or incomplete read, `reading_complete: false`,
`shown` below `count`, `total_is_complete: false`, incomplete coverage, a retained result that was not kept whole
(`full_result_retained: false` or `omitted_bytes` past 0) or a source that
continues is never whole; coverage that says complete speaks for the scan, not
the list. Then each list's own markers (`<list>_has_more`, `next_<list>`,
`<list>_offset`, `<list>_count` or `<list>_total`, `<list>_omitted`,
`additional_<list>`, `<list>_truncated` beside it). Then the holder's explicit
marks of more: `has_more` true; any nonempty next offset, cursor, page or page
token, `next_after_id`, `continuation`, `older_before_*` or
`source_continues`, even beside `has_more: false`; an `offset` past 0, or a
`start` or `skip` past 0 where it holds a list; a `page` past 0, or a span
beginning at `page` and covering `pages_read` (one when absent) that ends
before `page_count`; `truncated` true or a nonempty list of reasons; `at_limit`,
`limit_reached` or `more_matches_in_page` true; `omitted` past 0; a stray
`*_has_more`, `*_omitted`, `additional_*` or `*_truncated` naming no other
field it holds. Only after all of those does a total count, and only when the
holder holds exactly one list and declares no other `unit` for its counts: a
`total`, `total_size`, `matched_count`, `matching_sections`
or `matching_total` larger than that list is more, a `total` equal to it proves
it whole, and without either a list as long as its declared `limit` or
`row_cap` with no `has_more` is unknown. A total speaks only for the collection
it belongs to, so a holder of several lists gives each that needs one its own
`<list>_total`. Producers keep that evidence: a page returns its own starting
`offset` (a raw `result.page` page in bytes, saying `unit: "bytes"`), a capped
list its total or `has_more`. `result.page`'s `select` keeps, beside what it
names, each enclosing object's whole-result marks and coverage booleans, and the
named list's or field's own paging fields and `<list>_*` markers, never other
siblings; when the holder has several lists, no count unit and no marker
belonging to the named list, a larger unassigned total becomes
`<list>_has_more: true`, and a number selected from an object that is not whole
comes with `partial: true`, so a projection may weaken the proof and never makes it.

A batch that qualifies for one card checks the grouped changes through action
argument admission. When the user's own words authorize the batch, the steps
run in order through ordinary admission. Otherwise the first grouped argument
refusal ends the batch before any step runs or any card is raised.

Each step's owner reports whether it ran or was previewed. A full page counts as complete even when more rows remain.
The receipt keeps the continuation and any independent coverage gaps. A step that succeeded with incomplete coverage counts
as completed even if the step also changed something. The batch marks `partial: true` and counts those steps in `detail`.
A clean success needs no summary. The step that blocked later changes is `stopped_at.step`. A step still waiting on an
answer leaves the batch unknown. When every ending is known the batch ends as its worst step did.
A preview beside a completed change never relabels the batch
as `preview`. An empty `find` does not stop later changes. Stop before the
first step returns `canceled`; Stop after a step retains `partial` and the
individual receipts.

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

`record.read {of:"notebook"}` alone reads the values the turn program uses now. The global notebook is unavailable under untrusted steering.
For `experiences` and `details`, `record.read` asks `ExperienceStore` for a count, first and last, an optional grouping and
the rows when `limit`, an exact `id`, `message_id` or a continued page asks for them.
[Experience](EXPERIENCE.md#reading-the-agents-own-record) owns its filters,
fields, order, page bounds and absence semantics. A model's page holds at most 200 rows and stops before 256 KiB,
always keeping one row (a detail too large for one answer comes clipped). A call among several comes as its account: what it was, what it touched and how it
ended; read alone (`limit:1`) or from a script it comes whole. `next` continues by
`before` and `skip` without naming an anonymous row, covering every match once.
An exact `id` adds `history`: each obligation's phases in order with their `at`
and `attempt`, and the outcome's `at`, collected in the read's own checked replay. In a turn an untrusted peer steers, both reads keep to that turn's own conversation: a readable row from another conversation is left out, and an unreadable row, whose conversation cannot be verified, is an anonymous gap without its id or words. Missing storage fails
without initializing it. For work that comes back, the body [repeats its last reads and shows what is
new](INTENTIONS.md#a-piece-opens-already-looked-at); no review position is kept beside it.

`turn.record {turn?}` (a read) reads a turn's record as the app keeps it,
never as anyone says it went (`TurnRecord`, folded by `TurnFaceProjection`
from each turn face it posts): `turn`, `conversation`, `state` (running or
ended), `phase`, `started_at`, `ended_at`, `elapsed` seconds, `answering`
(the model call answering now), `doing`,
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
between two of its updates are not counted) and `n` counting from there, each carrying its stable `id` (the same step keeps it as the list moves, so a row drawn from it can name it in its `tell`), each with the state its receipt gave: running, done, failed, dropped or
unconfirmed (an unknown outcome is unconfirmed), its words as the turn line
says them, its start and its elapsed seconds: so far while it runs, start to
the moment the record first saw it finished once it has), `moved_at` (when the
record last moved) and `read_at`. Its start and end come from the turn's
lifecycle. `turn` defaults to the calling turn; a background turn is read by
its id. The app keeps the record each conversation shows and the newest 32;
another refuses `no_turn_record`, as does another conversation's in a turn an
untrusted peer steers. When a record's steps, phase, doing, answering, clock or
end move it says `turn.step` once on the live faces' bus (no payload); a turn settles its record when its terminal trace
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
from this call's assembled persona in order; `removed` says for each, in the order given,
whether it was found and taken out. The read needs no card and the opening earns no
delivery credit. The calling turn keeps the read in its ordinary records.

`chat.working_memory {text:"…"}` holds one private choice or unspoken plan in
the serving conversation. The agent reads it in its live context each turn while it is held; the action's
receipt contains no choice text. The session is transport-bound, never selected
by an argument. Nonempty private text must be a single app action; saved script
source refuses it. [Turn anatomy](ANATOMY_OF_A_TURN.md#3-nativeagent-prepares-the-working-set-in-parallel)
owns delivery and privacy.

`claude.worklog` reads the tail of the file the connected Claude Code contact's own
recipe names as `host.worklog` (saved with `agent.recipe_write`). With none named it is
not offered by that contact's name, and a call says so with `reason:"no_worklog"`. A shortened summary ends at a word boundary and carries `cut:true` and
a `read_with` locator. Pass `time` alone, exactly as listed, to read the
complete entry across the file. A missing or ambiguous timestamp is unavailable.
Missing, unreadable or malformed source
returns unavailable with its cause and repair path, never a claim that Claude
has done no work.

`app {page:"chat"}` reads the selected conversation once for its message count,
what its turns changed and saved cards. The count includes the same live rows as the
display. This text read leaves each window’s loaded range alone. Attachment previews
belong to visual readers. A failed transcript read makes the page incomplete.

`app {page:"chat", item:<conversation id>}` reads saved chat and bridge sessions
and contact conversation ids through their existing owners; it does not select
the user's conversation. The [conversation contract](session-conversations.md)
owns resolution, bounded history and reply eligibility. A failed or incomplete
read part makes the page `partial` while retaining that part's cause; a readable
page shell never labels a failed conversation read `ok`.

`chat.search` returns an array in `hits` on every page, including empty pages; each hit is the
message as `chat.message` answers it (`SavedMessage`), and `chat.message` takes the hit itself.
Older copied Desk openings stay readable by message id. Search and day digests count only the original exchange.
With only a time bound (`after`, `before` or `since`) across conversations, without a query,
message filter (`role`, `author`, `speaker`, `relay` or `attribution`) or request for quotes,
`mode:"day_digest"` groups matches into one row per conversation in `conversations`, and `hits` is empty. Otherwise each hit is a
message with its exact-message locator. This includes reading one conversation
(`session_id` or `scope`), with or without a time bound, or
using a message filter alone. With no words the default is newest first, even with just a limit.
Scope also accepts `current`, `previous` and `all`. `hit_count` counts matching messages before
grouping. `returned_count` counts the messages in this answer, or its conversations in a day digest. The model follows `next_call` to continue.

A title match gives one `session_id` and `title` in `conversations` after the message hits, within the same page limit.
Titles come from saved conversations in scope, including empty ones. A message filter or date bound requires an eligible message.
Only messages contribute to `hit_count`. Exact mode requires the phrase in the message itself.
Each hit carries its own `session_id` and `message_id`. Pass the hit to `chat.message` for the full record and position.
The first hit per conversation on each page gives the title and creation time when known.
Compare `session_id` with the page’s `current_session_id` to identify the current conversation.
Word and phrase searches include the score. By default the match appears in `preview`.
With `preview_is_text:true`, the preview is the entire saved message text, including its original spacing.
`full:true` gives the matching messages in `hits` even across conversations with only a time bound.
Each hit gives `text` in place of the preview. A display label, such as an incomplete reply warning, goes in `note`.
For `role:"tool"` the text is the saved receipt projection with its usual redactions and cuts.
Assistant answers in full hits and `chat.message` give the recorded `turn_id` when known.
A separate `exchange` can show a paired request or closing answer, a recorded act and outcome, or a file name
with `open_current_file` for a reusable absolute path. File references include the result inside a saved action receipt.
An incomplete exchange says `incomplete`. Continuity also shows eligible
messages from the preceding and following exchanges in `surrounding_messages`.

With `mode:"quotes"`, search for the request or the reply, using `sort:"newest"` for the latest.
The usual message matches stay in order. Search reads Markdown blockquotes from a matching assistant
reply or the eligible closing reply to a matching user request. `exchange.reply_quotes` gives each passage
as Copy reads it, with secret redaction. The exchange gives `reply_message_id`
and, for a paired reply, `reply_at` when known. The same reply's quotes appear once per page.
On a request hit these replace the short answer excerpt unless it carries a status.
Filters also apply to the paired reply. A time bound alone in this mode returns messages.
A quote may be a draft or reported speech. Publication needs independent evidence.

By default `artifact.find` ranks recorded files by name and exchange across live and archived conversations.
An explicit `session_id` or a turn under an untrusted peer's steering stays in one conversation.
Otherwise the search includes live Desk links once. Missing transcripts for live conversations with recorded messages leave coverage incomplete. Use `next_session_offset` as `session_offset`
to continue by ranked match. A recorded path opens the current file. Verify the version,
availability and any approval separately.

With trusted Full Mac file access, `artifact.find` with `current:true` returns existing paths in `files`,
newest source record first. Give a `query` (name or purpose), `kind` (video, sound, picture, page or app)
or `by` (part of the recorded source name or ID). `kind` and `by` also select current search, as do
`project` (exact name or root), `since` and `until` (inclusive local days or ISO times).
An explicit `session_id` stays in that conversation. Otherwise the agent also checks Make versions,
job deliverables and known project folders. With Spotlight Read and no `by`, indexed names can
supply more paths dated by modification. A recorded source takes precedence over an index hit for the same path.
`at` dates the source and `modified_at` gives a differing file date. A source can be the person who
shared the file. Check the file before attributing authorship. Use the exact path as `mac.go`'s `name`
or `files.read`'s `path`, or show a specific Make `ref` and `version` with `reply.attach`.

For changes in one external session only, give `thread` for Codex or `session` for Claude Code.
Use an ID or `latest` for the first session in that provider's listing. Words are optional.
Dates here are exchange times. `next` holds the whole arguments of the next call: the rest of the
current matches first, then older exchanges, with the session pinned once `latest` has been resolved.
`gaps` names incomplete sources and `unavailable_paths` counts missing paths. A search never opens a result.

To find who said something, use `speaker` with `owner`, a contact's name or `peer:<id>`,
`myself`, `helper:<id>` or `unknown`. If no contact matches the name, `user` means `owner` and `assistant` or `agent` means `myself`.
Only the speaker recorded on that message can match.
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

A message can be named by its saved id or the exact turn id Desk shows in `heard_in`. The heard turn points to the incoming
opening in its own conversation. `chat.message` and `record.read` also resolve an unambiguous short message id.
A joined message opens the receiving turn’s work. The [record](EXPERIENCE.md) marks its arrival in
`messages[].additions` and identifies calls that began earlier or whose timing is unknown.
A `history:<session>/<id>` pointer and a supplied session must agree. A reply still requires the exact last row.

Assistant rows from Chat items, `chat.message` and `chat.search` can include
`based_on`, the turn's outcomes from its retained dispatch receipts
(`ConversationReader.basedOn`). The [conversation contract](session-conversations.md#recent-reads-and-reply-routes)
describes what missing evidence means; `based_on_unread` is true when they could not be read.

`context.expand` opens an exact `history:<session>/<id>`, read in that conversation
alone (`history:<session>/moment:<run>` opens a settled moment whole, a page at a time), or an older `history:<id>` (the serving conversation first, then the user's
others) across saved conversations,
including agent conversations, without pinning it to the serving conversation;
an accompanying `agent` cannot narrow an exact id, and collisions and
unresolved names still refuse. It also dereferences `memory:`, `result:` and
`kg:` handles through `memory.recall`, `result.page` and `graph.search`
(`ContextExpandRoute.swift`). Each delegated prefix re-enters
its named action's exact dispatch admission gate on the dispatch surface and
holds exactly the rights that action has when called directly: what a document said to
the agent in a chat is part of that chat and opens under the rule for its history, checked
again after the read for an outside message that joined meanwhile; `result.page`
keeps its own rule on the paging read (an untrusted-steered turn reads only
results its conversation, or its sessionless turn, produced), and mismatched
paging arguments refuse.
Context atom pointers remain limited to the serving turn's offered generation.
A missing or expired atom that cannot be opened returns that turn's `offered_atom_ids`.
The `# Deeper context` association pointers carry their verified graph bridge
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
signature. There is no per-turn copy of the catalog. Suggested actions
list read-only ones first and each names its `effects`, so taking the first
suggestion never posts, sends or changes anything by accident. An unknown
action id is read as intent words and ranked by the same checked semantic
index and ranking owner as `find`; a shared catalog/index or
query-embedding failure reports its cause and repair rather than word-only advice.

**A call says what it did and what it came to, once.** `did` is `looked`, `kept` (the agent's own record),
`ran`, `sent` or `changed`: known from the action's binding before it runs (`ActDid.asked`), narrowed by its receipt and
never widened by a missing one (`ActDid.settled`), so a change that changed nothing has none. A script, a batch and an
ability say `ran`, or `looked` when every step only looked. `came` is `done`, `not done` or `not known`, with one sentence
after a colon when there is something to say: the act's owner writes it, and `ActCame.init(_:)` settles it from the
result for every other. The dispatcher writes both on the result, the receipt, each step and the act's account at completion
(`ActSaid`), and everything that asks what an act did reads those two. A receipt saved before a call said either is read into
them in one place (`ActDid(in:)`, `ActCame(in:)`), or into not known.
`came` stands first in what the agent reads, and the fields that said the same are gone: `ok`, a plain `status`, `execution`,
`verification`, an `outcome` that only repeats it, `effects` it covers, and the `detail` or `message` that is its sentence. A look
or a script that came off says none: its answer is the verdict. An owner's own state word (`queued`, `held`, `sent`,
`partial`) stays as `status`. A script reads each step whole: `status` is the owner's state word there, as it always was,
and `came` is there when there is more to say than done. The door's declared `effect`, `read_only` and `irreversible` stay in the
receipt as the action's contract.

**The agent reads the answer; the record keeps the proof.** The dispatch record,
trace, transcript and Face hold the whole receipt. The text sent to the model is made
from it in one place (`TurnEngine.modelReceipt`, `TurnEngine+ModelReceipt.swift`). A
script that settled cleanly reads as `returned`, `log`, `changed` and `reads`:
`changed` has one short row per call that changed something, with the ids, versions,
path or undo `receipt` its `returned` did not already say, and equal rows in a run become one
with `times`; `reads` gives each held read's name (a run of like reads as its first and last), its `call`, the `keys`
it held and its `coverage` when that is not complete. A single action, and each
step of a batch, keeps what it came to and the owner's answer without the door's own stamp
(`ToolResult.doorReceiptFields`: argument form, class, execution, dispatch receipt id) or a process
run's proof (`ToolResult.processReceiptFields`). A call that failed, waits on
someone, was cut short or whose effects are unknown keeps everything else it says:
inside a script its ledger row stands in `calls` with its number. Someone else's
words lose the same paperwork and keep every mark of whose they are (`whose`, `sight`, and for another agent's
`untrusted_remote_data`, `source_boundary`, `peer_sources`, `agent`, `trusted`). A script
that itself failed keeps its error, remedy and any effect it had, and its `changed` rows carry
`n`. When even the short form passes the inline limit, the model gets the
whole receipt's bounded view and handle. Model receipts put `came` first when present and omit spaces
between JSON fields and values, including on replay. Text keeps its own spaces and readable characters in
every language. Control and invisible characters are escaped.
JSON kept in files, digests and signatures stays plain ASCII (`JSONValue+Serialization.swift`).

In later turns an earlier call reads from its saved evidence. It opens with the agent's own words for the
step (`step`) and what it asked (`args`, near 240 characters). What came back is told in brief: the
smallest facts whole and the longest text clipped, about 600 characters in all, with its full length named
(`ChatTranscriptEvidenceRendering+Call.swift`). `context.expand` with its `history:` id reads the whole row.

#### Numbered steps

`ReceiptSteps` joins each batch receipt to the requested step with that number.
The receipt says what happened. The request can name the target but proves no change.
A read after a failed step still counts. The saved line names changed targets,
gives failed steps by number and reason, and lists steps the door says never started
separately. A partial change can appear beside the failure. Missing or conflicting
step receipts leave the outcome unknown. The window uses the same match for a change
and its link.

A script's numbered calls use the same reading. Its return is clipped near 1,600 characters
with the original length named (`ChatTranscriptEvidenceRendering+Script.swift`).
`not_ok` holds the retained operation rows for failures and open steps. Both forms
keep redacted operations in `receiptEvidence.ops` before a long result is clipped.
The saved tool row holds the owner's before and after values for each reversible step.
An operation names its step by receipt ID. The history of a removal keeps the ID with
the file name or Make ref. `undo` takes that receipt, or the last change here
when none is given. Only a removal can be named from another conversation.
The Mac resolves both paths and checks the item's identity under the same Trust as
`files.move`. A collision offers another name with its own receipt argument.
Layouts and recipes must match both saved versions and their contents. A step is
taken back only after a change and a matching readback.
Older rows use the numbered evidence they kept. Omitted evidence stays unknown,
and `fields_omitted` still names anything left out of `returned` at the time.

A saved script keeps its code. When it names an action whose words may be secret (text
typed into an app or page, a key, a token), each text in it stands only where it cannot
be those words: as the plain value of an argument that is not one of them, in a call through
`app` or `host` that names its action outright, an action's id, a name, or a constant used
only in such places. Under an argument that holds secret words nothing stands, a number
included. Every other text reads `[hidden text, N characters]`, and so does any text or comment that repeats it. A
script that cannot be read as JavaScript is withheld whole (`ScriptTextRedaction.swift`).
A script run again with a hidden text still in it is refused as `script_text_hidden`.

The door's own judgment of the agent's call is a refusal; an owner's evidence is a
failure. When the door finds the agent's call wrong (route, arguments, version,
ambiguity, a name not found) and nothing changed, it answers with
`ChatToolOutcome.refusedBeforeRunning`, which owns the refusal shape and keeps
its `remedy` and `try_instead`. An owner that refuses a value the schema accepts says
in its `detail` what it takes; no form is proposed beside it. An owner's repair remedy,
and any result after partial work or settlement, keeps the failure shape and its
effect evidence, so what went wrong keeps its owner and next step.

[What is wrong now](EXPERIENCE.md#a-fault-is-read) is on Home, read from the thing that has it, each with
its words and its next call or the user's tap. An ability's comes from its own last run and is gone when its
selected version runs well. Reconcile earlier effects, and never repeat one for proof. Nothing there is let
go by hand; `reply.let_go` lets go of a reply no door can carry, with its id and a reason.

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
What the agent reads names a next call once: `modelReceipt` drops a `next_call` or
`try_instead` equal to `remedy.next_call`, and a followed read's `remedy` says
`next_result` answers it.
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
its own keeps its own read. What waits on the user is one list
(its owner): Home,
Today's Waiting for you, the Inbox's Waiting for you and Desk's Needs you draw the
same matters, another agent's session that waits on the user among them, answered beside their whole words, and a source it could not read is named there.
The Inbox reads Earlier only when it is opened: `item:"earlier"`.

`trace.recent` rejects blank selectors. An event row lists its available payload
keys. Without `fields`, events include the retained receipt. With `fields`, only requested keys appear in `payload`,
including `receipt` when selected. An exact folded action in `kind` selects dispatches by name. A conflicting name fails.
On a model's page each row may use the full 8 KiB field budget. If it fits only on a fresh page, that row
starts the next page. `payload_truncated` marks fields that exceed the per-row
budget or a withheld nested trace result. A single summary too large to page
reports an error without advancing the cursor.
A `session_id` beside `scope: "all"` reads that one conversation.
All four reads take `until` as another spelling of `before`. A local day or date word includes the whole period through its end.
`trace.calls` requires one action and takes the same conversation, turn and receipt filters as receipts.
For dispatch events across actions, use `trace.recent` with `kind:"tool.dispatch"`.
`trace.usage` takes `since`, `before`, `limit`, `session_id` and `turn_id`, and groups by model, provider, purpose, surface, day or turn.
Without `since`, the read starts at the beginning of the cutoff’s local day unless `turn_id` selects the whole retained turn through the cutoff.
Each group and the totals keep separate units by provider, model, input cache convention and reported key source.
Missing counts distinguish unreported fields from zero. OpenRouter credits cover the calls reporting cost and can
exclude upstream charges on the user's key. Private plan details stay out of `record.read`.
Count model calls with `record.read {of:"details",kind:"llm.call"}`. Each action refuses unsupported filters.
Event and receipt pages say `scope:all` or `scope:session`. Counts stand in the page fields. `coverage.note` appears for
limits or gaps, `lives_note` for a failed read of app starts and ends. A script opens a turn by turn and session id.
Receipt pages show one line per dispatch, with their coverage
explicit (`ToolDispatcher+ContextTrace.swift`). They are what the agent did: what the body did by itself is counted in `left_out` and
comes with a `name`, `turn_id` or `receipt_id`. They never show a dispatch's
`called`, which only `trace.calls` gives back ([scripts](#scripts)). Absence from an incomplete
page proves nothing. A list in `receipt_id` is read as a set. Missing and ambiguous ids have their own lines
after the matches on a multi-id read. Those lines take page space and do not count as matches.
Receipt matches count before pagination. An offset beyond
the last line returns an empty page and preserves the match count. A read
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

A [script's read](#scripts) walks the retained window newest first, one row at
a time (`TraceRows.swift`), and stops at the limit it gave or at what a program
may hold. Matches past that point are not counted: `matched_count` is null and
`coverage.note` says so. Its rows carry `turn_id` and `session_id` and no
`read_ref`, so reading many saves nothing. A named receipt or turn is read the
same way for both readers.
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
`later_facts` from later receipts, including an exact `agent.read`, in the same scanned window that carry its
id: for each fact, the latest observed state when it differs from the send's,
with its evidence id, `at` and the witnessing `receipt_id`, never the answer's
words and never in place of the send-time facts ([agent communication](agent-communication.md)).
Event reads that say nothing about scope use a nonblank `session_id`, else the
verified calling conversation, else everything the turn may read, and the answer's
`scope` says which. `scope:conversation` needs one of the first two.

Cross-field refusals keep their owner's proposed call. Stale versions keep
their reread remedy. A malformed batch refusal carries the corrected
batch, with the supplied values, as its next call when one can be derived from
them, and otherwise the batch form alone; each entry still passes its own admission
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
through settlement. Reservation bookkeeping failures retain the produced result and name the owner to put right.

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
Discovery, web paragraphs and file lines share `MeaningSearch`. The installed embedder reads the question in query mode and compares
passages from the same model epoch. Memory’s word forms strengthen the score, skipping common English function words.
Discovery has an index, so meaning decides there, a complete word match also qualifies and an unreadable model fails the search with its cause.
A page or file has none, so words decide its hits: every word as written, or in memory’s word forms. When nothing holds them all, the 64 places
sharing the most words are compared by meaning and the best three are `nearest`. A model that can’t be read is named in the note.
Action discovery gives exact action IDs first priority, then actions for a
named contact or helper in order of semantic similarity. A contact name or
taken conversation label points to the general contact actions and the session
actions its contact advertises. A shared name gathers the supported actions of
each matching contact. Only a contact whose recipe names a worklog also
identifies the Claude worklog. This identifies candidates, never the recipient
or permission to send. The roster and its host recipes come from one checked read.

Naming just a page or Mac integration brings all its actions forward. In a longer question, a page and a word from an action’s
ID or label can qualify the action. Meaning and word coverage decide the order, with warning and guide words helping break ties.
Each action appears once, and `-<action id>` excludes one. A semantic match must meet the model’s relevance floor and stand
two standard deviations out of the catalogue (`ContextSelectionConfiguration.memoryStandoutDeviations`). Pages share the index and threshold.
Active authored abilities and current on senses
share this ranking and appear in
`actions`, not separate lists. `AppActions+Ranking.swift` owns the order, and
`AppToolExecutor+DoorReading.swift` the rows a find returns: an exact-id find
carries the action's `args_schema`, example and `returns`, its whole answer. An action's owner declares the ways to call it, including
required fields, fixed values and exclusions. The signature, argument check, first
`example` and full set in `examples` share those forms. A correction favors matching
fields and values and avoids exclusions. A refused stop identifies the target and
gives a read to check it without proposing a different stop. The first action carries an example. Each named action and the first action in a script also carry the
schema and answer. Other rows give a one-line form without the action's authoring notes. An action with
a `brief` uses that short discovery line; an action that sends keeps its warning on it. For example, `pane.show` names what it
shows and points to `guide:pane.show`. That guide opens with a complete bar chart and the topics the agent can read.
A long guide opens by topic through the same item, such as `guide:pane.show:chart`, `guide:ability.save:network`
or `guide:mac.act:steps`. Use `:usage` for the call, `:args` for argument help, `:returns` for the answer and `:all` for the full guide.
Known service blockers are saved setup
verdicts, not network-health checks, and do not change execution admission.

An action line without a separate `returns` field (a short `find` row, a page's `actions` item, a
short guide opening, the reads that come to mind for an ask, the hand's most used
actions and a refusal that quotes the line) ends with what the action answers,
as `→ [{…}]` or `→ kind{…}` in at most 160 characters, `…` for what is left out: each field with
its type unless it is text, `?` when it may be missing, a list as `[…]`, a thing by
its kind. An action whose arguments decide between two answers shows both,
joined by ` | `. The form is the struct the action declares and writes
(`AnswerForm.swift`, `ActionAnswers.swift`), so nothing is learned from what an
answer once held.

Discovery requires the checked semantic index and embedder; their failures return
the source cause and repair, with no word-only search. Lookup, page actions,
policy projection and ranking use one checked inventory. `find` uses the same
checked ability catalog read for active action status and disabled matches. A
selected action's parameter-schema failure is reported alongside the usable
matches; a gap is never evidence of absence. That action's admission still
refuses, without manufacturing arguments from display text. Shared inventory or
semantic-index failures still fail the search.

Before answering about its own pages, parts or permissions, the agent reads
home or uses `find`. Page and action descriptions use the words people ask
with. Texts are in Messages (`messages.recent`), calendars visible to Apple Calendar in
`calendar.calendars`, and standing helpers on Helpers (`bot.list`). Read Trust
for what the agent can do on this Mac and what still needs the user.
Read home first for the iPhone's last-reported senses and their ages.
Page item descriptions live in `AppDoorNames.swift`.

A saved helper keeps what it learns. A helper at work (its standing session, or a line
of the agent's commissioned `as` it) keeps a note with `bot.learn {text}`; only the agent writes a note to a helper or clears its
notebook, with `bot.update {id, fields:{notebook}}` (an empty string clears; a helper
at work is pointed to `bot.learn`). A note is asked to stay within 600 characters; a longer one that the notebook can hold is kept, and the answer says so. Runs an untrusted agent steers see read-only guidance. The notebook
is whole dated notes on the helper's saved definition, the newest kept within 4,000
rendered characters, the oldest whole notes dropping. Every note records the run and
conversation that wrote it; a `bot.learn` note is refused, saying why, when the helper was
deleted or its assignment (brief or personality) rewritten since that turn began; runs
under the same assignment all keep theirs. It rides in the helper's
system instructions every time it works (`BotChatContract.instructions`, "What you
have learned doing this work:"), and only `bot.list` with `details` shows it, never
to a turn carrying untrusted steering. Both writes refuse a turn an untrusted
agent steers, or the wrong writer, at preflight, before any card.

Fields whose `args_schema` declares `format: "date"` or `format: "date-time"`
accept period words (`today`, `this week` and so on) in the Mac's time zone;
Calendar and Reminders date ranges use the same words
(`NativeTimestampFormat.swift`, `LocalPIMConnectorActions+Calendar.swift`).
A date word or YYYY-MM-DD names a local day. A time, including midnight, or epoch seconds names an instant.
Reminder answers keep `due_at` and distinguish `all_day`. An open reminder past its time says `overdue` even inside
the `today` group of `reminders.due_today`. That group and Today split at local day start.
`calendar.upcoming` and `calendar.free_busy` cover only Apple Calendar. No matching calendar fails the read, so a watch
cannot mistake a missing source for an empty schedule. An empty event search names the source outside the watch.
`calendar.upcoming` keeps each calendar's row, notes and ID. When the returned rows group into fewer entries on Today,
`agenda_count` gives that count. Today and Trust group matching titled events across calendars by start, end, all-day status,
cancellation and location. Each calendar contributes at most one row per group.
`calendar.create` infers `all_day` from a day given as the start unless explicitly set. All-day spans take dates and
end exclusively, defaulting to one local day. Timed events default to one hour. Changing only the start preserves
the number of local days or elapsed time. An explicit end resizes the same occurrence.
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
Graph search checks disclosure and [linked names](MEMORY_SYSTEM_MAP.md#knowledge-graph-and-user)
in the same database snapshot as the rows it reads. A linked person points back to the fact
and distinguishes a connection the user gave from one the agent checked.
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
`TurnTracePersistLane.Deed` recognizes the wrapper and its immediate children.
The hand keeps only the action ID. The record's detail horizon is the window.
The hand distinguishes a reply attachment, a view in the conversation, a watch on the card,
a Mac page or piece and a file or address opened for the user in a named Mac app.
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
from, the IDs whose answer forms it showed, the digest of the drawn `app` schema, each ability's file stamp and
the authored actions as they stood at the drawing, and a use stamp:
`ModelRoundKernel.streamRound` marks use before streaming every round carrying
`app` of resident, helper, ephemeral and part-thought turns and standing helpers,
written at most once a minute and advanced only once written; the mark alone does
not prove the provider received the request, and a manifest, capabilities or
phone read never marks it. A launch keeps that drawing when its saved use stamp
is no more than 3,660 seconds old (the hour of the longest provider cache
lifetime plus the stamp's minute), belongs to this data root and life, and its verbs drawn from this build's declarations and
the current inventory give the same digest. Answer forms are checked for the IDs chosen at the drawing.
Changes in use alone cannot move them. For an older drawing without those IDs the digest still
has to match the selection by recorded use. The dispatcher then confirms it at
its first collection for a model through `ToolDispatcher.offers`, the
availability it applies to every catalog: a kept form it would not offer that
turn draws the hand afresh, and so does a part thought that collects before
any confirmation. Abilities added or changed since the drawing, and authored
actions since removed, ride the appendix as they would have without the
relaunch. Otherwise the hand is drawn afresh from what the record holds, which
costs nothing: the cache is cold, or a build, an ability or a lever changed the
contract anyway. A drawing made with a hand gap is not kept.

The admitted model and its adapter must both support native calls to receive
native tools. Otherwise the agent calls `app` in text with the same authority.
A completed native Anthropic round without native calls reads calls written as
markup outside quoted examples with the text-marker reader. Both wires accept
the offered `app` with its usual object or a registered action ID with its
argument object. A written call that gives one parameter more than once is
refused and runs nothing. A malformed call, including a broken opening after prose,
gets one format correction in resident and helper turns. A violation in the
round right after a correction ends the turn with a provider failure. Bare call-attribute lines and dangling
call openings are stripped from reply prose.

Both native-tool and text-marker requests carry the hand's changed forms and the IDs of
its removed or disabled abilities. If the launch
inventory cannot be read, the next collection attempts the first drawing again.
A newborn agent's hand is
what it was born knowing; an unreadable record, an unread inventory or an
unrendered verb is traced as `app.hand` and never fails a turn. Checked schemas
and examples still arrive through discovery. Each turn's context also carries
the actions outside the hand and the pages the ask touches. They use the same
index as `find` with stricter evidence for an automatic suggestion
([ANATOMY_OF_A_TURN §3](ANATOMY_OF_A_TURN.md#3-nativeagent-prepares-the-working-set-in-parallel)).
The personal ability list uses that same ranking plus explicit names. It keeps
relevant last-run problems. An empty list stays out of the turn, while the
preview still counts abilities that run on their own. A form already in the working set appears
again only when its row has last-run problem evidence. The volatile catalog
appendix still carries the current forms and IDs described above.
The turn's contact glance keeps every name. Full rows, with reach and the Trust
and Table grants, cover the sender, contacts named in the message, displayed waking
or due Desk work, or selected resident-work evidence in the context packet. A full row
also says where that agent's sessions stand and since when, and with none open how the last
one ended, four at most, those that wait first. Titles, questions and closing words come only from
a contact the user trusts, for a turn with file access that no untrusted source steers; otherwise the standing alone.
The Agents page offers `app {action:"agent.contacts", args:{details:true}}`
to read reach, saved Trust settings and reply health. Add `discover` with the saved
peer ID for [connection evidence](agent-communication.md#agent-facing-actions).
For [current work](agent-communication.md#ongoing-work), `agent.jobs {detail:"now"}` shows whose move each ask is,
oldest user waits first. In the user's conversation the read joins other sessions, jobs and held exchanges with
Desk items and, with recall on, other direct chats, including the user's private Telegram chat. Use the opening message ID
of a chat exchange for its [Desk reference](DESK.md). A follow-up received in that exchange keeps the same ask ID.
Narrow by `agent` or by `project` with Full Mac file access.
Both session lists give the latest outcome or progress when available. On either session read, pass the previous
`through` as `since` for short updates. Keep that starting point when paging.
For [local Codex sessions](agent-communication.md#codex-sessions), use
`codex.sessions` to find a chat and `codex.read` for what was asked in it, what
came of each and where it stands. `agent.job` starts a
new Codex chat or takes one turn in `codex_thread`. The separate
`codex.queue` and `codex.stop` actions address the chat's own client.
An optional `pickup_by` on the queue asks for a single notice if the
exact submission is still waiting at the requested time.
For [local Claude Code sessions](agent-communication.md#claude-code-sessions),
`claude.sessions` lists live and saved sessions, `claude.read` answers in the
same shape as `codex.read`, and `claude.send` reaches a loaded session through its
own inbox. Each [live commission](agent-communication.md#live-session-jobs) has
a job before dispatch. Both sends take an optional `desk` item and a local
`done` check for a modified file or matching text. The job checks the named
file when the session finishes. Both sends and `agent.job` can carry a [destination](agent-communication.md#jobs).
With trusted Full Mac file access, `agent.read {job}` traces the recorded commits to that remote branch and optional pull.
The first page of a current Codex story
shows pending `pickup` for this conversation's sends without a matched turn.
An observed request for a decision reaches the
commissioning conversation through that job. Its ending returns once with
the permitted question, evidence and exact read. An unwatchable or
unconfirmed send reports the uncertainty through that same return.
After relaunch the job checks the original turn and resumes observation
if needed, without sending again. If the watch can no longer establish
the outcome, the return says its ending is unknown and why. Verified delivery remains
separate from the watch outcome. Read the receipt's `job` with `agent.read`.
A Claude job keeps its initial `relay_delivery`. A connected Claude session can also
return questions and one report to that job through `agent_message` with the relay’s
`reply_to`, even after compaction. When one job for the contact awaits a relay answer
in that session, `claude.send` answers on the same attempt. Delivery resumes the watch
from that answer. A held or refused answer leaves the question open. A report still needs judgment.
An unbound job read or cancellation without a peer scope returns
`conversation_required`. [Job scope](agent-communication.md#jobs) also
governs waits for jobs and live sends. Use `agent.read {job, wait_seconds}` for one attempt or
`agent.read {await_jobs:[ids]}` for the first ending, question or loss of the runner.
`agent.cancel {job, attempt}` stops the attempt it names, or only the watch
on a live send. With `exchange` the agent withdraws one waiting send only.
With `agent` and the conversation, the stop addresses the current answer. Follow-ups
proceed unless `clear_queue:true` withdraws them. `agent.accept` and `agent.release` judge one exact ending, and
`agent.check` runs a finished job's own check once more. `agent.read` gives each
of these calls already filled in, under the job's `choices`. [Judgment](agent-communication.md#ongoing-work) also
travels with the next act on the commission. An acceptance can name its `basis`.
The job read groups previous attempts with their reports and separates each
attempt's usage from shared commissioning turns for trusted readers.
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
A Chrome field batch goes only into the site it opened or read, and is held to
one document, frame and form, and each field to its section, from its first
field to its send. The page is read again only when an act says its
structure changed; every field, the finished ones too, must then be found again
by one unambiguous match of that whole context. Right before the send the page
reads back everything that was asked. A field that did not keep its value, a
changed form or a failed read stops later effects while retaining completed
field receipts; a row whose name is only close is named, never used. Navigation-observer failure leaves the completed act intact and
reports why no fresh page is attached. Sense-watch selection failures report a
capture error rather than presenting the watch as switched off.

A press on a page (`chrome.click`, `double_click`, `keypress`, `drag` and the send of a field batch) carries what it sets off.
Under Full Mac it goes: nothing is asked and nothing is read first. Where the posture would ask for a send, the page is asked
first: the press goes at once when the page's own structure shows that nothing leaves it (a plain link, a field, a tab, a form
the page itself marks as a search). Otherwise the page is read and the agent's own model is asked one question, at low effort, by the control and
not by the aim: nothing, sends, buys, deletes, signs in or cannot tell (`SetsOffJudge.swift`). No list of button words decides in any language.
Nothing goes; every other answer comes back to the door as the call's terms (`PagePress.swift`): the site, the control, the total
the page shows and what the form holds. With them the call has the class of what it sets off (`send`, a purchase with
`money`, `destructive`), so Work mode asks, Safe refuses, and the card says "Order from X, $84.20" or that no total can be
read. Approval binds the element and its document at each end of the act. On the fresh read, a missing identity or a change in
address (query included), control, form, destination or total ends the act unsent. The agent's next press asks anew. Fields named by row
number are refused after the yes once the page was read again. A caller cannot supply terms. A turn an agent the user has not trusted steers asks before every act on a page, as before.
`only_inside:true` presses only where nothing leaves the page and otherwise returns `sets_off`; `mac.carry` presses pages that way.

A press whose end was not seen says what to look for. The same press again, on the same site and control in that conversation,
shows the page first instead of going; the one after it goes. This is held in memory, so a relaunch forgets it
(`AppToolExecutor+ChromePress.swift`).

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

For unasked news, **Raise things unasked** set to **Off** or **When I'm back** files the
words in Inbox before any chat post. The result says `status: inbox` and `posted: false`.
Only the second choice can raise a grouped notice on return. A scheduled `chat.post`, `notify.mac`
or `notify.phone` keeps the request from the [step that scheduled it](INTENTIONS.md). A notice sent from
the user's own conversation opens it; one sent from an agent's thread or the agent's own work opens as its Inbox note.

`chat.post` carries one picture or file with its words when given `image` (the ID of any picture it was shown in the last seven days),
`path` or `ref` with `format`, admitted and kept exactly as `reply.attach` does; a refused one posts nothing and the
receipt's `carried` names what the message holds. The file stands after the message's words, and the matter keeps its
path (`CarriedFile`), so a held or retried knock still has it. Telegram and Slack send it through the driver
that sends a reply there (`TelegramAssistantDeliveryDriver`, `SlackReplyDriver`): words and files in the order the text has them,
formatted as a reply is, a file the door refuses or does not confirm named in a line there. Words a door refused leave the file unsent, so the retry sends each once. `destinations` says
what each door got: `accepted, words and file`, `accepted, words only, the file did not go: <why>`, or that the file's
arrival is unconfirmed; `knock` says the same in short, a door the file did not reach apart from one where its arrival is
unconfirmed. A kept copy whose bytes are no longer the ones admitted does not go. That verdict is kept as the delivery's evidence and
a door that took the words is never sent to again. The phone's alert and the Mac's banner are notices of the words; the file
stands in the conversation both open. `chat.post` returns the committed session and run, including for a verified
duplicate. Its `message_facts.accepted` records transcript commitment. The delivery record names the
saved message in that conversation. The reader finds earlier posts by their recorded run. The
exact run's `knock_id` and destination outcomes describe the notification
attempt. The words and their knock are one matter: a repeat after an interruption files a knock the record
shows was never filed, under the first run's `knock_id`, and never posts the words again or resends a knock
whose outcome is unknown. One held by quiet hours still says it is deferred, and until when; `waiting` means the user was looking at that conversation, so nothing rang yet ([known](EXPERIENCE.md#known)). A knock leaves reach and read of the chat message unknown.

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
A look reads and never arranges: a window is read and pictured where it stands, and one that
is covered, minimized, hidden or on another Space is said to be (`window_state`), never moved
or reported as none (event-mac-control.md).
On a repeat look the agent sees the new frame and the changed span of the window text. The object in `sense_place`
as `mac.look` arguments reopens the held page. Scripts receive the full page text. Use `structured:true` for
`things` and `detail.controls` in either form.
A look at a browser window says its page's title and address, the words selected on it and
whether the page changed while it was read.
**On a Mac with Chrome, web work is Chrome's**, connected or not: `browser.go`, open-link actions, `web.search` without a service, thin
`web.read` pages and `mac.go` with a web address all go there. A lost link is one failure, `chrome_disconnected`, whose next call files the
**Reconnect Chrome** card; its button opens Chrome, waits for the installed extension and loads it only when it is missing. Nothing moves to another browser.
Only a Mac with no Chrome uses its own browser: `mac.go` opens the address, the agent reads the window with `mac.look` and can search in a
new tab or fill fields with `mac.act` under Mac control (`BrowserConnectionMirror.usesChrome`).
Tab names and `chrome.*` stay bound to Chrome. A [watch on a read](INTENTIONS.md#watching-a-read)
compares what the read can see at each occurrence. Only connected Chrome tabs supply live page news.
An empty named-app look is a successful observation; it launches nothing and
creates no window. An act on an app reaches its window where it sits, behind the
user's own, and never takes the user's front app, pointer or keyboard: the window's
seat (event-mac-control.md). `front:true`
means only that the user should see it: the app comes forward as `mac.go` brings it,
the act runs, and it stays in front. Acts keep their preconditions, except that an act naming an
app that is not open opens that app behind, through `mac.go`'s application opening
(`MacFourVerbs.openApplication`), and acts only once it has landed verified on the
app's process, by its bundle id; the reply says
"Opened <app> first" only when the opening launched it, and an opening that fails or
does not land verified is the act's reply with nothing sent to the app. A resumed
stopped batch does not reopen its app (`MacFourVerbs+Seat.swift`,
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
launched during an act may restore old windows, so the windows it shows are named for what is
known: the agent opened the app and they came up with it, new or restored from before, never as windows the agent opened,
except the one new window of a `mac.go` whose requested document arrived, which is the agent's;
the look names only what was settled and never says which windows the agent did
not open. An act that closes a shown window, titled or not, of a process it acted
in says whose it was: the agent's (`"Report" is closed (mine).`), one that came up with the app the agent opened, or not known,
since what the agent opened before NativeAgent started is not held; a window inventory that could not be read
whole, or an acted process whose window list could not be read, changes nothing
(`MacOwnWindows.swift`).

The hand keeps the user's room. When a turn first uses it, the body notes the app and window in front and the pointer, and
again before and after every act. A call that used the hand, a script being one call, ends with one line, `room`, when there is
something new to say: what is in front now because of the agent and what the user had there, that the pointer was moved, the apps the
agent opened that still run, and its windows that still stand, unsaved work marked. When nothing moved and nothing is left:
"The user's front window never changed. Nothing of mine is left open." The same line is not said twice in a turn. A change is
the agent's only when it came during an act, or from an app the agent opened, and the user pressed nothing; any other change is
the user's, becomes the room to keep and is not spoken of. What was left open belongs to the conversation it was made in and is
still said in its next turn, until it is gone (`MacRoom.swift`, `MacOwnWindows.swift`).

An act in a named window goes to that window, by name, by key or at
a point of its picture. With a title and no app, the window belongs to the app in front,
even when the first point is on another app in the image. A batch resolves the title once.
Every step and the resulting look stay on that native window and document.
Input that would leave it for the system, including a Dock press, hover or move,
is refused before dispatch (`outside_window`). When the app names no document, the window is
the identity: a page that changes its title goes on, and so does a new document that gets its file, by a save or by the app itself.
A stopped prefix only counts there, even with a fresh look. Without a document, filename or
nonblank title it cannot resume.
A check that cannot read its target names the failed condition and offers readable handles in that window. An act or a batch also takes, as `window`, the `frame_id` of the latest look: it is then
bound to the very window that look read, by the window's own identity and document, and when another is in front of the
app by then, or that one has closed, it refuses with `sighted_window_changed` or `sighted_window_closed` and nothing is
sent; a look that is no longer the latest is `stale_frame`. A look names its window in `detail.window_id`
(`MacControl+SemanticLook.swift`, `MacFourVerbs+Seat.swift`).
`mac.go {name, front:true}` brings a destination forward when asked. For a file or web URL,
`app` selects an installed handler by exact name, bundle ID or path. Launch Services must list
that handler for the destination and the receiving bundle must match. For example, to show a URL
in Google Chrome, give `app:"Google Chrome"`. Without a handler the Mac uses its default.
`mac.go` on an installed `.app` path opens it through the same application
resolver as a name. An app landing is read from the process the open returned,
bound before reading, so another process's window is never the landing; a path
landing also needs that process to own the window read and still run that
bundle. An app that has finished launching has landed too when its window list was read and is empty and none of its windows is on another Space, and a list that could not be read is not an empty one: one that was already running and left behind is read
once, and one just launched or brought forward is read once more when it has gone quiet, since it may still open one. The wait hears the app finish launching and
quit, and listens to its windows from its first answer when it could not before; an app that quits ends it.
`verified` and `verification` report landing. A foreground request also requires
`presentation:visible` for verification. The receiving process must be in front, the window
read must be its focused or main window and some part must be in view. A windowless app can
land without being shown. `activation_verified` reports activation separately (`MacFourVerbs+Navigation.swift`,
`MacControl+SemanticLook.swift`, `MacApplications.swift`). A file or web address
lands only when it arrives as the receiving app's document, read from the process
the open returned, whose window alone the reply shows: a file when that app's focused
or main window identifies the same file by AXDocument or, when absent, an
absolute AXFilename. A bare name cannot identify a file. A web address lands when the connected
browser's active tab, read since the request, or else the window's AXDocument or
AXURL equals it after scheme and host case and a trailing literal slash of the encoded
path. A redirect, another address or a file whose identity cannot be read stays
unresolved, never matched; `app_arrived` and `document_arrival` (`arrived`,
`elsewhere`, `awaiting`, `unreadable`) say the app's and the document's arrival apart
from activation, and `landing_reason` says in one sentence why a landing is uncertain,
wherever a sent request ended without one: read elsewhere, not read, not answered or
cancelled. The wait goes on while the app is still launching, its window is new
during this go or the connected browser's tab has not answered; an established window
that exposes no address ends it at its first read (`MacFourVerbs+DocumentArrival.swift`).
While a document is pending, notifications check its address alone. The final look
checks the address again. The landing keeps read gaps and nonzero omissions.
`mac.look` gives the full reading of the window.
`mac.carry` is a movement that carries itself: `{aim, done, given?, app | tab_id | url}`. The part reads the window
or the page of a tab of the agent's own, asks the turn's chosen model at low effort for the next steps with that view, that aim
and the texts in `given` alone (no memory, conversation, persona or other reach), acts through `mac.act` or `chrome.*`, says
what came of it in the next asking, and goes on. Steps the view already makes certain go in one `mac.act`; a page takes one act
at a time, a form's fields in one. The mind that plans a step does not judge what it sets off. On a page the press itself finds
that out (`only_inside`); in a window, a second short question, the same one, goes out before it acts with the window and the steps, by the controls they use, and not the aim. Scrolling,
hovering, focusing and typing a text without a line break are not asked about, and neither is a plain click as the first step on a control the look
lists in `only_opens`. The round acts up to the first step whose answer
is not that nothing leaves here and it can be undone. Such a first step, one that sends, buys, deletes, signs in or cannot be told
from the window, a text that is not in `given` (checked on the exact text that goes out; a key that types a character is one), a
window or site the last step was not meant to open, a refusal at a gate and the user taking the Mac end it there:
`ended:"choice"`, with the look; `came` is `done` only when it ended so, else `not done` with what it stopped at. Its acts go to the very window its look read, so another window in front of the app ends it with
`choice` too, and nothing is sent. `ended:"done"` returns the look that shows it; `ended:"stuck"` comes when two
steps in a row brought it nothing nearer. No count or clock ends it. Every act in it is an ordinary act of the same turn, judged
by the same gates, and Stop or an arriving message reaches it between two steps; `again` goes on from there. `landed` is the
steps whose own outcome says they worked, in the form the acts take, so the agent can keep them as an ability for that app;
`not_known` is those that went out and could not be confirmed (`Resources/abilities/native-carry.js`).
A requested visual read that fails, or has no capture timestamp, remains
unavailable with its cause and repair alongside any structural evidence.
Structural evidence never substitutes for a successful visual observation.
A look that pictures a window carries its own `detail.pixels` verdict beside
the words: `attached`, `unchanged` (the same image as before) or `unavailable`
with a `reason`; a picture that could not be delivered leaves the structural look
successful and says so there (`ToolDispatcher+MacVerbs.swift`, `FourVerbPixelAttachment.swift`).
A named-app `mac.look` picture is checked against its captured window's
identity and frame; if the captured window changes or cannot be confirmed,
`capture_window_changed` withholds its picture. Screen Recording still applies. With Full Mac on,
the agent's pictures show the screen as the person at the Mac sees it, masked nowhere; the text of
a look and every saved receipt keep their redaction.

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
this?" (⌃⌥⌘W by default, `nativeagent.whatIsThisShortcut`, on or off in Settings).
It sends nothing. The words selected in the app under the pointer, or else the
redacted control there with a picture of that spot, go
into the user's hand in the open
conversation, and the question stands selected in an empty field. Return asks it.
Typing replaces it, as does dictation in the HUD. A fresh small chat
leaves room for the original target when possible. A secure field's selection is never read,
and the picture draws only the windows of the app pointed at. The attachment keeps the pointer
as fractions of the actual capture from the top left. Only the model's copy rings the spot and
gives its pixel coordinates after fitting. A pointer outside the picture is reported as outside.
It refuses over NativeAgent's own windows, over an excluded app, or while secure input is on. It checks app
exclusions before looking and after collecting the pointer details and picture
(`PointerAsk.swift`, `MacPointerSight.swift`).

Unknown, noneditable or secure focus refuses typing. Point objects take only
`x` and `y`. An undeclared field in a batch step or its points refuses the batch
before any act runs. Batch handle steps re-resolve the recorded identity live,
stop when it cannot be confirmed or the declared effect mismatches, and judge
each effect against the current before-observation. The post-action observation
supplies the next act's view of that window while the owner, focus, window geometry, document and frame lifetime still match. A pointer
move or press travels there first, from where the agent's hand last was, along
one deterministic minimum-jerk path in 70 to 260 ms, and the on-screen agent
pointer shows that path, only where the window it is for shows at the point; an act
on a covered window has no reach to wait for. The pointer passes over everything on the way without
an event, and an event for a window goes to that window, so the user's cursor stays where it is. A hover keeps the cursor at its
point through its dwell, as a resting hand does, so a menu item stays lit and opens
its submenu and a tip can show; the user's cursor comes back when the dwell ends
(event-mac-control.md).
Pointer input rechecks the live window and any named accessibility target at the
point of emission. A gesture in flight belongs to its press: once a button is down,
the moves it carries and a plain release go where the press went and are not checked
again (the menu a right-click opens does not obstruct its own release); a drop's
release is. A press, a key or a scroll goes to the top window of the
act's own app at the point, its menus, pop-ups and open and save panels included, so
what other apps' windows cover does not matter; only a drop lands on whatever is on
top. A gesture stopped before its release lets the button go
where it was pressed, so a stopped drop drops nothing. A drop is let go
once the app shows its drag in flight, so a busy app does not take the release for
a click, and only over its own window, on top at the point and slid clear for it,
with the app it drops into still permitted; otherwise the drag goes back to where it
started and the act says the drop did not happen (`drop_window_covered`). A drag into
another app that never shows one is `no_drag_started`. A drag on a window's title bar
or edge moves or resizes that window through accessibility, by the asked travel; one
that did not move is `window_not_moved`. A drag
checks its secure controls before the press. A drag may drop into another
on-screen window of the same app named by that window's title, or into another
app's. A drop on a window lands on its open ground,
never on an item inside it nor where another window covers it. An image point
on a control the look recognized (its role and label read back at that point)
is judged at each input, the wheel of a scroll included and after the act's own
earlier steps too. The point follows its window. A recognized control in the same
frame keeps its role, label and any held native identity. A single `click` can
follow one enabled pressable control that moved inside the seated window. The
same native control must still be under the same offset in the same window and
document, outside rows and cells, with the same role, label, app identifier and size.
After a step of the same act has gone out, a control
the app names by its own identifier (`AXIdentifier`, never one made up from a nib, and never where the captured control or the one there now stands in a list row or cell, or where an element above it cannot be read) is
the same control when that identifier, its role and its frame are, whatever it reads now, as Play that became Pause. Anything else is
refused (`stale_frame`), naming what is there now and, when exactly one readable
control like it stands elsewhere in the window and a hit test at its center finds
it, where it is now (`"Play" moved to screen point 420,310: act there or look
again`). A point where the look recognized
no control (a canvas, an unread surface) stays a coordinate
(`MacImageCapture+Provenance.swift`). An image point
takes a scroll like any pointer verb, the wheel turning over that point. A
triple_click is three clicks at one point, as a person selects a line or
paragraph, and a double click, a triple click or a drag is judged by the text it selects: how
far the selection reaches (an insertion point, a part, a whole paragraph) is one of the facts the act is judged by, and a triple
click's wait goes on until it reaches a whole paragraph. A window's
tabs read by their names, as a person reads them, and a tab is pressed by its
name: macOS window tabs take no synthetic click. A press whose name matches
several controls asks among those controls alone. Part of a name is enough to scroll,
hover over or move to a thing; every other verb, and both ends of a drag, need its
whole name, an alias or its handle. A name that fits several things, or only part of
one, is answered with each of them beside the nearest text only its own row, section
or caption holds, and with its handle (`MacFourVerbs+Choices.swift`). The handle of a
control that others look like carries that same text (`MacOwnWords.swift`), so it stays
that thing when the list moves and is refused once it no longer tells it apart. A thing
nothing tells apart has a place (`row 3`) and no handle. A number is the whole request
(`row 3`), or the name beside it must match too: `Budget row 2` is never a row 2 of
another name. Focus sets keyboard focus or refuses with nothing
sent; it never presses the thing. A key's effect includes
its window's title changing, as a page loads. A type into a web page's field
goes by real keystrokes, as a page hears only those, and typed text the app
recased (auto-capitalization) reads as arrived once the field changed; a field already holding the
text in another case is still typed. A chord presses its modifier keys
around its key, as a person does, so cmd+tab switches apps. The front is where the
keys go: a system panel raised above the windows that holds the keyboard (Spotlight,
an open menu-bar panel) is the front a look reads and typed keys bind to, and typed
keys go on while the same window holds the focus and its document, however the window
moves or grows (as Spotlight's results do). A point
on a whole-desktop picture that falls on the menu bar stands as
the screen shows it where the picture showed no window there, so a click there lands
as a person's does, even when the app in front shows no window; where the picture
showed a window the point is that window's, whatever lies over it now; and its answer reads back: an app come forward,
a window back on screen, a menu or panel opened or closed. An item of the Dock is known
by what it is, its title and what it opens, never by where it stands. `app:"Dock"` names
one as `target`, and a point on an item a whole-desktop picture showed is that item. Both
go one way: the live item is found at the press and pressed as itself through
accessibility, `click`, `double_click` and `open` opening it and `right_click` opening its
menu, whatever app is in front and wherever the Dock has moved; the answer says what came
up, or the menu's items. The pointer never presses the Dock. Any other gesture there, an
item no longer in the Dock, and a point where an item stands now that the picture did not
show are refused before any input (`MacDockItems.swift`, `MacFourVerbs+Dock.swift`,
`MacControl+Dock.swift`). A whole-desktop picture is the primary screen as the person sees
it, in one shot once its windows hold still (at most 1.5 seconds), without NativeAgent's own
windows: the menu bar, the Dock and Mission Control's thumbnails are in it
(`SystemMacScreenCaptureSource+Desktop.swift`). A
click on a thumbnail lands as a person's does. An arrow or
function key carries the Fn and keypad flags a keyboard sends, so system shortcuts
such as Mission Control answer. A key, a click, a hold, a drag and a menu command are answered by one reading of
the thing they were for (`MacWindowThing`), taken before the input and again at each notification, and the wait ends at the
first difference: the app gone, another app in front, another window of the app in front (the one rule below), a
sheet or popover opened or closed, a window or document gone, the window's file or unsaved changes, how much is selected in the element that kept the focus,
the selected text bold or no longer bold; for a key, a menu command and a click on the window's own title-bar buttons also its
title, its place and size, minimizing and full screen. For a title-bar click those
facts belong to the window hit even if another has the focus. An ordinary window
in a desktop picture does not incur a wait for a pop-up to close.
The clipboard changing, the focus, the insertion point and the focused element's value moving
(and a title or shape nobody asked of the window) are said as observed (`verification` `not_required`, `verification_scope`
`readout_only`), never as the effect asked for verified, and are not counted as a
verified effect of repeated keys. Each fact is there with its value, not there, or not read, and a difference is two successful reads that differ; a
failed read never counts, the file and the number of documents included, and a field's value is read only once its role and subrole
read as not secure, whole, and compared by its digest, an empty one included. With no difference the last reading comes once the app has notified and then been quiet for a quarter of a second, counted from the end of the input, or
when the wait is over (a second for a key, a double or triple click and a title-bar button, 0.3 seconds for the rest), and only then has nothing changed. An app that comes forward proves the act only when the user's presses can be heard (Input Monitoring) and there was none since
the act began. When they cannot be heard it is said as seen ("X is in front now"), neither proof nor `focus_stolen`; after a press of
the user's it is theirs. A save is judged by its file alone (`MacControl+HandGestures.swift`, `MacWindowThing+Differences.swift`). A window's picture shows the app's own pop-ups over it (a list, a menu), as a
person sees them, and a point in one is a point on what the picture showed; a
click on a pop-up's item waits for the pop-up to close before the after-look, so
the reading shows what the item did; letters typed while the app's menu is open go
to the menu as type-ahead, with no text field asked for. A
drag from an image point may end beyond the picture, as a person drags a
window's corner or title past its edge. A named
click on a thing that offers no press is done by hand at the thing, and a named
open is a double-click by hand, as a person clicks what
they see; a double-click waits, for at most a second, for the window or app it
opens to come forward before it is judged. Neither needs a readable enabled state:
the app itself ignores a click on what is disabled. A thing drawn by another
process inside the window, such as a file in an Open panel, is under the pointer
when the hit test stops at the view that holds it and the point is inside it. Matches of one name nested
one inside another, such as a row and the text written in it, are one thing,
and the act goes to the innermost. A name is looked up in everything the app can do: the window, then what the hand
remembers of the app, then its menus. A plain name that the window was read well enough not to have, that the hand does not
remember, and that is exactly one command's title is pressed as that command, by the road a path takes, and the words and
`detail.menu_path` say which. Of several with that name the one that is enabled is pressed; else they are named and nothing is.
A `dismiss` with nothing named closes the sheet, dialog or popover in front. A menu or submenu, a name that is only near, an optional step, a press with a key held, and any name while a sheet or dialog is in front or the window shows
almost nothing, are never pressed that way: the answer says where the menus have it. When nothing answers to a name, the
nearest are offered together, in one order by shared words: controls here, remembered places with directions, and menu commands. The
order never chooses a press (`MacFourVerbs+MenuCommands.swift`, `MacFourVerbs+TargetResolution.swift`). With no window, a menu path goes to the app
that owns the menu bar, and a plain name is refused. The reading of a focused text shows what is selected in
it. A key
burst uses its initial observation to establish attention, checks focus after
keyboard clearance, and observes once at the end or when a change stops it.
Every act ends with `came`: done, not done or not known, and one sentence of what was seen, made in one place from the thing as
it stood before the act and as it stands after it (`MacFourVerbs+Outcome.swift`), never from the verb, the app or how the message to
the app went. It says what differs in the user's terms: `The Save sheet is up on "Untitled".`, which window came or went and whose it
was, that the app runs no more, unsaved changes, what a field reads now, what is selected, the file that was saved and where
(`MacWindowThing+Differences.swift`). When none of that differs and up to three short texts of the window, each compared with the same
place before the act, read differently, it says them as they read now, never one that is redacted. What a field holds, how long it is and
how much of it is selected are said only when nothing that names the field names a secret and all of that could be read
(`labelNamesNoSecret`); of any other field it says only that it changed. A declared `after` is
answered first. An act whose effect is seen is done, and an error or silence of the app on the way is not mentioned; nothing seen
is not known, and says only that. An act whose own check could not prove it (a save, a folder, a scroll bar that
stayed, a window opened behind, a held doubt) is not known whatever else in the window changed, and what changed is told beside it;
only a scroll with no bar to read and text the app never gives are answered by the act's own window having changed. For a list of
steps it is the last step's sentence, with a line for each step that did not land.
Unsaved changes are said when the window marks them, on its close button or as the "Edited" button an app that saves by itself puts
in its title bar; that they are gone only when a mark that was there is gone and the window names a file, since a window that marks
nothing proves nothing. The judge's own fields (`verification`, `status_reason`, `step_outcomes`) stay in the receipt with one
meaning each for the abilities that read them; the agent reads `came` instead (`MacFourVerbsReply+Shown.swift`).

A press is remembered as it settles: the app, the control, what appeared, what closed, what else it did, by which route
and when (`MacControlMemory.swift`, `her_screen/controls.sqlite`). A single unmodified left click in a picture with the same
proof at button down as a moved control can identify one control in the before view. Its own changes count as for a named
press. With a verified effect and a readable after view it teaches the same row, without the image or point. Controls with a name and a lasting handle are kept; list rows, page
content, typed text, document tabs, anything redacted and a handle that is only a position never are. Exact and nearby names
share one read of the app's controls and one search from enabled controls in view and remembered menu paths. Each hidden
place gets one direction, preferring openers alone. The answer names other effects along the way and says when no start
is in view. Only an exact match, including any requested control kind, can lead to a press (`MacFourVerbs+Reaching.swift`). Only controls whose press was seen to bring a window, sheet, popover, menu or tab forward, or to move a
selection, and that never did anything else, are walked, at most 12
presses an act, each through the same gates as an ordinary press and each checked to open it again; if one does not, the act
stops there with the full look (`way_changed`) and the receipts of the presses made. When a step on the way ever edited, saved, sent, closed or answered something,
or only showed the thing in place, the answer says the thing isn't on screen, names that step and presses nothing (`behind_a_deed`); two places with one name are listed and nothing is pressed. `detail.went_through` names
the presses made. After an app's update the one row a control has stays as the last version's, is said as that, and is walked with the same checks;
the first press whose effect is seen in the new version confirms or replaces it. `mac.look` lists in `detail.only_opens` the controls of the window, and the
menu commands, that in this version only ever opened something and would open it as things stand. A handle keeps its meaning for as long as its frame is the latest; one that is only a place among
several alike keeps it for 180 seconds, as a point in a picture does.

Looking at an app, or missing a name in it, also names the active abilities whose declared reach is that app, since that work needs no
window, and says when the app has its own door for agents: an MCP switch or tool it ships, found by name in its bundle
(`MacAppAbilities.swift`, `MacAppIndex.swift`). `mac.apps` and `app.anatomy` give the file that shows it as `agent_door`.
Whether that door is open is the app's own setting, which the user turns on.
The optional `defaults` in `mac.apps` names current macOS handlers for mail and calendar links, calendar and contact files,
Word documents, spreadsheets and slides. A name filter narrows the inventory alone. A handler tells which app opens a link
or file type. Check the actual app or site with `mac.look` for the user's account and current work.

The words under the sentence are the window as it stands after the input, or the one that is in front of it now. What was seen in the
act's own window is its answer: the act is `acted` and ok. One rule holds for a press, a menu command, a key and a double-click alike: when the app's
own front window is another one after the input (File › New, cmd+n, a row opened, a preferences window), that is the app's
answer to it and it is proven, so a batch goes on into that window. The windows are read from the app before and
after (`MacWindowSurface` for a press, `MacWindowThing` for the rest), as the hand holds them: it follows a window its own step opened,
not one the user brought up or one that was already open behind. A window that came up after an input
without coming to the front is told and not proven (`opened_behind`), and stops a batch as any unconfirmed step does,
unless the control did exactly this the last time. Readouts that changed in the act's own window are its answer as far as sight
goes (a calculator's display after its key), so a batch goes on, and are never called the pressed control's own effect. Once they have
changed and read the same again, the press waits for nothing more, and the look after it takes no picture unless the window needs one to be read
or the user has the screen preview on. Readouts that keep changing are no answer: the press waits its time and is pictured. No look turns an unproven save,
folder or scroll into a done one: its verdict and what is missing stay.
An accessibility action that was sent but answered with an error, as a panel
drawn by another process does, is judged by what is seen, as an answered one is: the window reads differently or
another came in front, and the act is `acted` and ok, with the error kept in `detail.ax_outcomes`. Typing is not judged so, and
neither is a held doubt; and when nothing changed the act stays `outcome_unknown` and is not repeated. An
action the app took but did not answer in time says `ax_outcome: unanswered` with the
native code: it was sent, `performed` is unknown, and only what is seen judges it. Input that may or may not have gone out, or input after which the window
could not be read, is `outcome_unknown`, and so are the held doubts below. A declared expectation (`after`, the
exact typed text, a file panel's folder, a save's file, an answer readout) is judged apart
and settles `came`: met is done, unmet (`acted_mismatch`) not done, and one that could not be read is not known, with one sentence
naming the check, which leaves an act whose window changed ok; a batch goes no further past an
`after` left unread. Text typed where the app never gives its text (a terminal, a canvas editor) is judged by the window alone.
Typed text that reads unchanged or different (`text_unchanged`,
`text_differs`), text that could be read before the typing and not after it (`text_lost`), and an unread or unchanged answer (`answer_unreadable`,
`answer_unchanged`) keep their verdicts and stay unknown. In a batch, unconfirmed keys, typing
and clicks name the dispatched input and what was seen, in the line of the step that did not land.
For literal typing and a completed burst of printable keys without `after`,
the same focused editor can verify the insertion. Its complete value must
match the prior text with the characters inserted at the caret or replacing
the selection. A burst reads the value and selection at keyboard focus
before input and makes one final comparison. It reports the match without
quoting the insertion. Typing into a named editor goes only over the text and
selection that were read: the write compares them at the last moment, reads once
more if they moved, and goes on when the caret alone moved. The same words must be
selected, not only the same place, and before each further key the caret must still
be inside what is being typed; a stop midway says how many characters went out. If other text is
selected by then nothing is typed (`text_selection_moved`); an editor whose text or
selection cannot be read takes no accessibility write (`text_selection_unreadable`)
(`MacControl+TextEditing.swift`). Typing is literal in every field: a path typed
into a name field is that field's text. Pointing an open or save panel at a folder is
its own act, `go_to_folder` with the folder in `text`. A single panel needs no target. Name a control to choose among several. A panel is one only by the identifier the system gives it; anywhere else
nothing is sent. Its folder control says the folder's name and its listing the address,
so the answer reads the address back after, or the name where nothing is listed, and a path typed and
left in the Go-to-folder sheet is said (`typed_path`) (`MacGoToFolder.swift`,
`MacFilePanel.swift`). A save is judged one way from the app's Save command, a save
panel's button or a click at a point (`MacSavedFile.swift`): where it goes is taken
before the press (the document the window names, or the panel's folder and the leaf
name in its name field), and it is done when that regular file is not the one that was
there before. The place is checked against the policy `files.read` keeps before it is
touched. `detail.saved_file` gives its path and whether it was `written`. A verified write after
a folder request on that panel also reports `requested_folder` and whether the actual
parent matches (`folder_matches`). The first proven write settles the result, including
the actual path and mismatch for a write elsewhere. A sheet that opens to name the file or ask about it is `save_waiting`: seen, answered next, nothing
saved. Anything else is `save_unproven` and says which proof is missing.

One top-level `after` judges a single act, all `steps` or all repetitions
after the last input. With `front:true` the app
comes forward before the act and stays there; with a top-level `handle`, `after`
and `front:true` do not go together. An `after` object excludes `again:true`; the plain text `after` takes it. `after` excludes native surface
targets. A step carries no `after` of its own; its `until` is a wait (below).
A refusal or mismatch still stops the movement.
The easy form is plain text: `after: "Saved"` means that text is on the window
the act was admitted for, after the act; a number is turned into its text at the
door, before anything keeps it. With a top-level `handle` that window is the
handle's look's window; an act whose admission names no window (a named or key
act on the app) takes it from the look it already holds, else from a read of the app before anything is sent. When the app has no window
yet (File › New, then typing), the act goes on, the text is awaited on the first window it brought, held by its
identity, within the same two seconds, and when it is found the sentence says it was not there before. A window the user focuses meanwhile is not taken for it, and
when none comes it is not known. A window that is there and cannot be established (minimized, hidden, on another Space, unreadable) refuses
`after_target_unavailable`, nothing sent.
Inside the act the body waits for the text on that
window as `mac.wait` does, up to two seconds: done (showing the view that
matched and its `frame_id`) or not done (`MacFourVerbs+WorkspaceControl.swift`,
`judgingAct`). A text match confirms the words alone. If the file write is
unconfirmed, even a match for "Saved" leaves the save not known. If that window is gone or another window of the app is selected,
it is not known, and a blind last read gives
no `frame_id`. Text matches only what the window itself shows (its title,
labels, values and static text as the reader saw them), never words the reader
writes around them. Expected text that contains text the same call types (its
`text` or any step's) is called "the typed text" in every result, record and
trace, and text that is itself secret- or OTP-shaped is withheld. After the user
took the Mac no remedy repeats the earlier call: the window may stand differently, so it says to
look at the app as it stands when they ask for the act again, and do only what is still missing.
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
`came` not known whether or not the act was seen: a seen act stays ok and says the check could not be
read. With `cleanup` declared that rule does not apply: an unread check fails the
act as before the plain form, and cleanup runs as it did. The verdict names the location and the readable result
is in `answer.value`. Missing enabled state does not prevent a read. When
the label is unreadable, the look must show the complete editor value
byte for byte. A value equal to the declaration is not a secret from the agent:
when the description is the only attribute that could not be read, the
comparison reads the real value even where the shape rule withholds it, and a
match returns it in `answer.value`; a different value withheld that way gives
`acted_mismatch` saying the reading is withheld, and is published nowhere. That
read is never made when the title, help, placeholder, caption or a label that names it
names a secret, for any other withheld shape, or for a text restore. A field
secret by what it is (a secure role or subrole, a secret entry or record, a
withheld label, an unread title, caption or subrole) is never compared and
its expectation stays not known. Only a single exact
handle type/replace can add `cleanup: {verb: "restore_text", when: "mismatch"}`.
Restoration requires an observed mismatch on the acted field while it still
holds the write. Name that handle in `after.target` to check it even when focus
moves elsewhere. Stop skips cleanup.

When an image-targeted act or thin accessibility leaves the result dependent on
sight, or no check of the effect was met, the result can carry a crop in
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
takes that picture of the moment it ends, whatever ended it, and names the step in the delivery verdict: the last act's own look
where nothing came after it, otherwise (a wait met or not, a stop, optional steps that were not there) one fresh look then.
The look before a step aimed at an image takes one too, so the two can be compared. An earlier picture never stands in for a later
moment: when the last look cannot be read, the verdict says there is no picture. A window that needs a picture to be read is
still pictured at every step. Comparable pictures can identify the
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
replaces the picture, the interrupted step's own comparison, where it took a picture, is kept. No capture
is added for a comparison. Mechanical evidence of the declared effect needs no
attachment.
Screen Recording and window identity govern the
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
when that look is of the window the stopped batch recorded (same process launch,
window number and document). Any other window refuses them with nothing sent.
A call refused before execution, including one whose `after` target cannot be read,
leaves a stopped batch as it was.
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
absolute deadline covers every read, including renderer admission and picture
inspection. The wait listens before reading. A read that identifies a new process
is followed at once by a subscribed read there, with the same window binding.
Each change prompts a read immediately, with one pending change while a read
runs. A text wait rechecks a silent app and leaves time for a final read within
the deadline. A match says which read saw the words. A quiet wait reports only
that the readable view held still. A late or blind final read gives no earlier
sighting. It ends before what is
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
(no read after it, a window opened behind (`opened_behind`) that the control did not open the last time, a front window that is not proven
to be the act's answer, a held doubt about typed text or an answer, an `after` that could not be read back, or a save, folder or scroll that is not proven) stops the
flow there (`step_unconfirmed`) with the window as it is, before any later step
runs, and a resumed flow stops the same way at every kept unconfirmed step that
is not the last. `detail.step_outcomes` keeps, for the abilities that read it, what came of each step reached, in its own place: `done`, `not_known`, `skipped` or `failed`,
the word the same act alone would come to, so a press that went out and hit another target is `failed`, and a batch that stops comes to
what the step it stopped at came to. Whether input went out is said apart (`effects_may_have_occurred`) and decides what may be sent
again. Whether Return follows a write is judged on the next step that
sends input, past any wait-only step, so an inserted wait never changes how
the write goes in. Finished or stopped, a batch
keeps what its steps proved in `detail.step_receipts`: each step's `saved_file` and
native outcomes with that step's own verdict. A batch that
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
`front_window_changed`, `window_not_key`,
`focus_moved`, `target_point_obstructed`, `unknown_image`) keeps its own reply;
a refused dispatched act that shows the view read before it says that view is
from before the act (`MacFourVerbs+SemanticExecution.swift`);
when input already went out it adds that the input was not sent again and the
state must be established before acting again.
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
before anything is touched (`MacControl+ActAnswer.swift`). Every scroll,
by handle, name or point, is judged one way (`MacScroller.swift`): the bar of the
nearest area that has one on the asked axis went the asked way. A bar already at that
edge, one that stayed, one that went the other way and an area with no readable bar
are each said as themselves, the same however the area was named; only the last can be
answered by the window having changed, and another bar that moved instead is named beside a
handle scroll. A web page's plain up or down scroll turns the wheel by about its own
height over the page; it never sends a page key to whatever has focus.
Semantic handle presses and opens use that control's advertised handler;
missing support refuses the operation, never selecting an ancestor, an Open
chord, a click or a double-click.
AX read failures carry their cause; they never establish enabled state, an empty
subtree or a clear screen. Named activation and gestures such as hold require
enabled-state evidence. Named scrolling can use a control with unknown enabled
state if the usual target checks pass. A look's coverage is one verdict:
`detail.partial` and `detail.coverage` (`complete`, `missing`,
`optional_attribute_gaps`) read the same gaps, and a partial look also carries
top-level `partial: true`, so it never counts as complete read evidence. Cut
accessibility content, unreadable action names, an unreadable enabled state or
label (which withholds that control's verbs), unreadable editor values, failed
OCR tiles and a capped or failed menu read are missing; a menu read scoped to its
top-level names is not. Other unreadable attributes are metadata, counted in the
detail, and leave the look whole. The words name unread action names, states and labels only
when a control has them, in one line; the rest stays in the detail. The AX reader classifies the gaps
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
A menu command belongs to the window the act looked at: just before the press, the
window the app itself says has the focus (its main window when none has) must be that
window or its own sheet, holding the same document (a new one the app saves for the
first time, under the name its title showed, is the same), or nothing is pressed and the
answer names the one that has it. A focus that cannot be read is refused the same way
(`MacCommandWindow.swift`). An app with no window takes the command
itself. An unnamed menu act from a windowless look stays with the process sighted in
front. Popup readback requires a matching popup in the original window. A capped
menu listing reports incomplete coverage. When a menu branch cannot be read,
the listing gives the paths read elsewhere, says it is partial and names the gaps.
A press inside a branch that could not be read whole is refused.
A call stopped before starting reports `execution: not_run` and `effects: none`,
while an interrupted call reports `execution: attempted` and retains a confirmed
effect (`effects: occurred` with its id) when its owner can establish one,
otherwise reporting `effects: unknown` with instructions to check before
repeating it.
Foreground, Trust, Write and capture identity checks retain their existing owners.

An act whose receipt says its work is still going (`accepted`, `continued`, `held`, `pending`, `queued`, `running`,
`scheduled`, `submitted`, `waiting`, `working`, `enqueued`, `joined`) worked: the word names what the act set going,
which ends and comes back by itself (`ChatToolOutcome.exactResultClass`, class `succeeded`). The chat shows it as
Under way. Unknown effects, a dry run or `execution: not_run` keep their own ending, and the hand's `operation_state`
is read first.

When a read returns an answer described as `partial` or `answered`,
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

### Whose words an answer holds

Words are the user's, the agent's, or someone else's with who and where, and that is settled where they come in.
Every action declares it (`WhoseWords`), whole groups in one line: the app's own facts, a command's output, or someone
else's, with the argument or field that names the place. An action that declares nothing is someone else's. The door
writes it on the outermost answer as `whose`, a short list such as `page example.com`, `mail from …`, `app Safari`,
`file notes.txt` or `command output`; an answer without it holds only the app's own facts. A script, a batch, an ability and
a helper of the same turn carry the union of what their calls read (`WordsRead`, a part of the turn), and so does a later page of a kept
result. Another agent's words keep their own marks (`peer_sources`, `untrusted_remote_data`), which alone decide
steering: `whose` decides nothing, asks for nothing and withholds nothing.

When an act's own arguments hold an address, a link, a number or a piece of a command that stands in words someone
else wrote and this turn read, and not in what the user asked, its answer says so in `sight`, and so does the preview of
an act that has one. It is a plain match of text.

The saved receipt keeps the list, empty when nothing but the app's own facts was read. An earlier call reads with it in
later turns and in chat history. A call saved before that says what its action declares; a script or an ability saved
before that reads `not recorded`, never as clean.

### Say

`say` beside a call means: say this if all of it lands. A script may instead return `{say: "<the answer>"}`,
words its own code formed from what came back. One judge settles both (`TurnEngine.judgingSay`,
`TurnEngine+ClosingWords.swift`), for the agent's turns and its helpers alike. A batch's words are its entries'
in order, then its own; a script's returned words win over words sent beside it.

Words stand when the call was no preview; it and every step or nested call landed (`ok`, no card, nothing
stopped, unknown, partial, waiting or owed); no step is marked `irreversible: true`; no readable, untainted
message from the user waits and no arrival the turn has joined is unanswered (a peer's waiting message does
not keep them); they are not blank, no longer than one result page, and carry nothing that reads as a secret;
and no Stop was raised while they were judged. Words sent before the call ran cannot know what it found, so
they also need every change confirmed by its receipt and an answer that is whole: a call that only read or read
on after its change (`TurnEngine.leavesReading`), one whose receipt says nothing changed, one that was cut, or
one that brings a picture, a remedy or a note for the user goes back to the agent. The receipt carries
`said: {stands: true, words}` or `said: {stands: false, because}`; braces in the words are said as written.

A round closes in its words when every call in it has some that stand. The shipped turn then says them and
ends with no further model call. If only some do, a message arrived, or the reply did not come whole, none are
said and the agent is told so. See the [turn anatomy](ANATOMY_OF_A_TURN.md#5-the-model-answers-or-requests-a-tool).

## No loading lifecycle

There is no model-facing catalog/load/unload flow, turn-start schema preload
or per-session active-tools store. Installed schema updates apply next turn.

`ToolNameAliases` binds current internal executors to app actions and translates
only their declared public/internal argument names; [`ToolNameAliases.canonical`](../Modules/NativeAgentCore/Sources/DeskCore/ToolRegistry/ToolNameAliases.swift)
is the single name declaration. Retired tool-call names, action spellings and
discovery/load names are unknown calls: the refusal shows the actions nearest to
what was asked. Argument interpretation belongs to the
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
still check their own args. A part returning `needs_me` on any
[wake](skill_manifest_spec.md#wake-signals) asks for judgment once per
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
- A built-in browser run shows the address observed with its title in both the opening answer and status.
  When it differs, `requested_url` keeps the original request. Without an observation the run shows only the requested address.
- The built-in search action appears as `web.search`. `web.read`'s arguments,
  selection, paging, source receipt and failure codes are declared by its
  action (`BrowserActions.swift`, `ReadPageArgs.swift`) and served by the
  research fetch (`ResearchFetchRecord.swift`).
  HTML, text and PDF reads share the 32 MiB transfer bound. The request can time out while idle, with no
  resource deadline while bytes arrive. A cut transfer says so and never starts another read. The HTML reader
  scans decoded UTF-8 once, keeping open elements and ranges for reading order.
  `find` takes words or a nonempty list of questions. Each must have words. A paragraph holding every word is a hit, ignoring case and accents.
  When none does, `nearest` lists up to three paragraphs closest by meaning in the question’s counts, best first. Their text comes
  with context and counts as zero matches. Eight hits at a time per question bring `paragraphs_around`
  on each side (any nonnegative integer, default 1), up to the ends of the retained text. While more hits remain,
  `selection.next_after` goes back as `after` for the next eight.
  Overlapping or adjacent passages appear once in page order.
  `selection` gives `total_paragraphs` and one-based `paragraph_ranges`. For several questions, each range tags the
  one-based entries in `selection.questions` it answers. Each entry names the query and counts matching paragraphs,
  those returned (including hits in shared context) and those omitted. A zero count applies only to retained text.
  A single question keeps its counts directly in `selection`.
  A URL always starts a new fetch. For another find in the same turn, replace `url` with the HTTP
  `source_receipt.source_id` as `source_id` and omit `full`. The turn holds the byte count and digest of each saved
  HTTP receipt. To inspect the file, use `files.read` with `source_receipt.path` under normal file permissions.
  A missing, changed, unreadable or out-of-turn receipt fails explicitly. This read uses the same
  selector and sense without fetching or opening Chrome. Result paging searches only the answer already selected.
  On a direct read without find that is too large to answer whole, the model sees the opening of the first part, its title when present and
  coverage. `next_call` opens the retained answer at the start. Add `query` to search it. An explicit
  `full:true` requests the full extraction with ordinary result paging. The source receipt keeps the extraction. Pruning runs separately. Only an
  outstanding pruning failure adds `receipt_retention` to the live answer,
  with its cause and remedy. A successful pass clears it.
  The text of a fetched page opens with its main region (`main`, or articles that hold at least half of the page's own
  words), then link-only lists from before its prose or at its end, then the rest of the page. A region
  that reaches no prose keeps its lists where they stand. A table, figure, aside or `role="note"` between a heading and the
  region's first full paragraph (`p`, 80 letters or more outside links) follows that paragraph. Headings and short lines
  stay where they are, and a region that opens with its own list, quote, code or long unmarked text keeps its order.
  `coverage.reading_order` lists the parts the text really has, in order, each with its length. A page that marks no main
  region keeps its source order.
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
  A successful thin/JavaScript-gated HTTP extraction without a live Chrome connection keeps the HTTP
  selection and receipt with `status:partial`, `used_browser:false` and a note on opening the rendered page.
  With a connection the extraction opens the page in Chrome
  through the same app door (`chrome.navigate` with `new_tab:true`), which owns
  the settled page readback. For several questions the HTTP selection stays primary and `browser_read`
  carries Chrome’s separate page or blocker. For one question the read that holds the words wins,
  otherwise the longer source text wins. When Chrome supplies the text, `text`, `title`, `url` and the continuation
  `next` appear at the top level. `page` holds the remaining snapshot evidence and `http_read` holds the HTTP
  selection and receipt. Chrome’s snapshot cannot serve as an HTTP `source_id`. Chrome counts only source rows, apart from its title, address,
  coverage, directions and control guide. `not_covered` says what was not read and `next`
  is the call that goes on. A sign-in, one-time code, challenge or consent page is reported
  as one, never wins, and names `chrome.hand_over` (below)
  (`ToolDispatcher+ActionDispatch.swift`). That navigation carries the read
  as its occasion, so it opens no Chrome news watch of the tab; the tab and
  its readings stay reachable, and a `chrome.navigate` the agent makes itself
  watches as before. That navigation works in the background. To show a known URL in the
  user's Chrome, use `mac.go` with `front:true`. Chrome may use the signed-in
  session; no consent is dismissed. HTTP failures do not select Chrome.
  Chrome's [read contract](../Extensions/NativeAgentChrome/README.md) owns
  bounded settlement, overlays, graphics and continuations.
- `chrome.hand_over {url, needs, then | handle, tab_id?}` is for a page only the user can answer. It gives them the
  tab and files one card, `<site> needs you at the Mac`, on the Mac, the phone and Telegram, and the errand waits on that
  card: `handle` is the Desk item it already is, `then` files its next step. Only a tab that is the agent's now can be handed
  over, by the check every page action makes. The card is written first, then the step with what it waits on in one write to the
  Desk; when the Desk refuses it, a card written for it is taken back and the call says that the errand does not wait. The errand comes back
  when the page is past, by the [tab's own address](../Extensions/NativeAgentChrome/README.md), or when the user dismisses the
  card; no timer asks again. A second errand at the same address adds its tab and joins the same card, and `desk.wait {on:["<card_id>"]}` holds
  any other work on it (`AppToolExecutor+ChromeHandOver.swift`, `ChromeWall.swift`).
- `maps.search` and `maps.route` declare their query split, steps and timing
  in `ToolDispatcher+MacIntegration.swift`; route timing states
  `traffic:"not_included"` and never claims a traffic-aware ETA.
- `persona.write {kind, content}` returns `content_digest`, the SHA-256 of the words
  it committed. `persona.read {kind}` returns `content_digest`, the SHA-256 of the
  words it read, alongside `content` and `size_bytes`; `persona.doc {doc}` reads
  SOUL, USER, AGENTS, VOICE, GROWTH, MEMORY or `surface:<surface>` the same way,
  `truncated` past 64 KiB.
  The self is what the agent holds in mind, and it lives nowhere else
  ([the self](AGENT_IS_THE_APP.md#the-self)): a write, append or rest is one
  change in mind, and no result carries a `path`. USER is the agent's picture of the
  user. It includes authored paragraphs and the standing facts that fit on this surface now
  ([selection](MEMORY_SYSTEM_MAP.md#knowledge-graph-and-user)). These verbs do not write it.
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
  the agent can keep its own save immediately, once any examples it carries hold;
  other keeps need the user's exact-version card and the same rehearsal of any
  examples. Only the user can lift an off mark they set. Code, reach, input schema, fixtures and sandboxed ESTree
  analysis share one candidate and admission, checked on every run. Retained admissions keep their identity and their exact body supplies any analysis still needed. Authoring uses only these current action names; retired names
  remain unknown under the [dispatch contract](#no-loading-lifecycle).
  At launch, a changed bundled seed replaces an untouched installed seed,
  keeping the old version as previous; an ability the agent revised, in its code, its
  description, triggers, inputs or examples, stays its own,
  and it is told of the shipped one once, as settled news that opens no thought.
  The agent's turn is the app's turn with
  [what the agent wrote over it](skill_manifest_spec.md#the-agents-own-part), so
  every launch brings the app's part forward and leaves the agent's as written.
  Launch logs each seed's installed and bundle program digests and ownership without rewriting an
  unchanged seed. Persona, guidance, memory, diary, Desk and settings stay outside it. The seed
  catalog's shipped ids and `native-` are reserved for new parts; installed
  shipped abilities can be revised through normal admission. Turn records are
  a separate kind. Future shipped parts use `native-`. See the
  [manifest spec](skill_manifest_spec.md). An ask that [others like it](HABITS.md#h3--keep-what-repeats-not-what-happened-once)
  came before opens with the ability that did them, or was made from them, and its call. The agent decides whether
  to reuse it, keep a sibling or continue by hand. A meeting never runs an ability.
- A line of the agent's own (`agent.job {agent:"self"}`) is shaped at birth
  through the same action, no other door: `as` a saved helper (its words and
  pinned model, the agent's whole turn with that helper at work, a fresh
  conversation), a pinned `model` and `effort` (`provider` only when more than
  one connected provider offers the model), `from:"here"` (born knowing this
  conversation as it stood at the call) and `result` (a JSON schema of type
  object or array; `agent.read` returns `value`, `value_in_report` or
  `value_error`). Its read shows `as`, `model`, `from` and `result`; the contract is
  [Jobs](agent-communication.md#jobs).
- An ended line continues through the same action:
  `agent.job {agent:"self", continue:"<job id>", attempt?, brief}` from the
  conversation that started it gives the line its next turn in its own
  conversation under the same id, keeping what it was born with (the shaping
  fields, `done` and `desk` are refused with `continue`), narrowed by the
  sender's file access and peer sources. A working line is refused: wait for
  it with `await_with`, then continue it. Reads of an ended line that can
  continue name `continue_with`; the contract is
  [Jobs](agent-communication.md#jobs).

`web.search` has one road, chosen by what is set up before it searches. Where a
SearXNG address is set (`research.search_url`) it searches there. Without one, on a Mac with no Chrome,
`no_search_route` points to `mac.look` for the default browser when known. The query stays unsent.
With Chrome on the Mac and no service set, the search opens the user's own search engine (Chrome's `chrome.search`) in a background
tab of the agent's own. The built-in Chrome reader follows page and control continuations in that
document before closing the tab (`AppToolExecutor+ChromeSearch.swift`). Equal text at different positions stays.
Overlapping reads of the same element join at their text offsets. Result paging reads the captured
`text` and `links`, with each destination once. A text answer can have no links. An access wall is
`blocked`. Empty windows, movement, lost ownership and other gaps leave the read `partial` with the window
named. Only a lost connection gets reconnect advice. `categories` and `time_range` belong to SearXNG and
are named in `not_covered` on Chrome. `route` says which was used.
Neither road stands in when the other fails. SearXNG returns its results or an explicit failure
with repair guidance (`ResearchSearchResponse.swift`). Malformed
results, engine entries, answers and infobox fields produce named `gaps`.
Valid siblings still return. An empty result with gaps cannot establish
no matches or confirm that the search service is ready.
Required response/envelope failures still fail the search.
Cancellation stops the search.

## Where actions come from

An action is declared natively through `AppActions` (the registry's declaration and group extensions), by a part's header `answers`
([manifest spec](skill_manifest_spec.md)), or, for every runnable ability, as `authored.<id>`. An answered verb keeps its action id, arguments and class; the door registers it on the
part's `face.page`, admits its args against the declared schema, judges it by its declared class with the Mac integration switch of
the part's app reach, and runs the part with `{verb, ...args}`. No native schema, alias or route row remains for it, and a native
declaration of the same id wins until it is deleted. An empty entry, `answers: {"<the body's verb>": {}}`, declares nothing and is
[a hand](HABITS.md#a-hand): the agent's own calls of that verb run through it, and inside it the verb is the body's. `find`, the action's own entry and
its page's `hands` say that one stands there and how to read it. Mail, Notes, Messages, Music and Chrome history are answered by parts
(`native-mail`, `native-notes`, `native-messages`, `music`, `music-library`, `native-chrome-history`), and `mac.carry` by `native-carry`, that the agent can revise; the stem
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

**A page is for a mind; code gets the whole of what it asked for.** A list read made by a script or an ability
answers every match up to the `limit` it gave, or all of them when it gave none (`record.read` then gives its count), and the pages and row limits an
action states are the model's. The one bound is what a program may hold: 8 MiB for a script, half of what is left of
its ledger for an ability. A read that reaches it says so and names where to go on. One value on the turn decides it
(`Reach`), set where a call leaves a program and where a model's call begins; every list read asks it. A read ranked
by likeness (`memory.recall`, `graph.search`, a log's newest commits) keeps its usual count when none is given.
What stays in pages for code too is what is not the app's to widen: a web page, a provider's own page size, and the
walk back through another agent's long session.

In a live top-level script, `app.read("home", name)` can open a record such as a Desk item.
Home resolves the name once as for `find`. Only a concrete record reader with valid arguments can run.
The script receives that action's answer and records the action. This does not open commands, rooms or
unknown names, or apply to preview, saved parts or an omitted page.

Every registered action is callable from a script under its ordinary gates. Script
method lookup accepts the door's page prefixes without regard to case, as in
`app.diagnostics.doctor.run({})`.
Script composition has no effect class of its own: each nested call reaches
admission with its own class and the held request ceiling. Read-only requests
can compose reads; any write, send or destructive step is refused before it runs.
Each write retains its gates and receipt. A refused call throws `AppError`,
which the code can catch. What an ad hoc script returns is given as it is, with one exception (`view` in
`Resources/Senses/part-kit.js`): a returned text of 40 characters or more that was cut in the middle of a sentence,
and that occurs in exactly one thing the script read, comes back whole, shortest first, within 4,000 more characters
for the call. A whole sentence, a run of whole lines, and words found in more than one place stay as picked. Past the budget the text runs on from where it was cut and `more` says where:
`[{at: "returned.body", shown, of}]`, in characters. When a field the script read is not at that place and what it
returned has an empty value, or it threw or returned nothing, `found` gives the value and where it is, up to three:
`[{read: "mac.look", field: "image", at: "detail.image", value}]`, with `shown` and `of` when it was cut and
`keys` in place of a large object. A field some row at that place has is not missed, and one the answer holds
nowhere is not mentioned. The ending itself is written in Swift once the script's calls are closed (`JavaScriptProgramRuntime`);
the view gives only `returned`, `more`, `found` and, when the code threw, `holding`. When a script fails on something that is not there, `error.holding` says so from the
answer it holds: which read, which `field`, what it `is` (missing, null, a number, a list), on how many rows it stands, the `fields` that are there with their kinds, and the
`nearest` one, so a list read as an object names `items[].title` and an object read as a list names its one list. The remedy says the same in a sentence. An
ability's own failure, whose reads are not followed, says the shape of its last answer. The script's own logic sees exactly what it read. The answers stay plain data:
serialization, spreading, `Object.keys`, `in`, `Array.isArray`, equality and
passing one into another call behave as before (`follow` in
`Resources/Senses/part-kit.js`). A script that threw and changed nothing brings what it had read, as below.
A call that raises an approval card, like
`card.request`, is held for the user: the script stops there with the card's
pending receipt. What Full Mac runs without a card, and what still asks or stays
the user's, is stated under [authority and receipts](#authority-and-receipts).
A card's title is the lead of the action's line, up to its first `(`, `;`, `:`, `,` or sentence end,
so every line leads with what happens in words that stand alone, and the agent's detail follows.
Home may be read;
use named actions for its items. Secret arguments still require a single action.

A script that did the work and checked it returns `{say: "<the answer>"}` to end
the turn in its own words, judged as any call's [`say`](#say): when they stand
they are said and the turn closes with no further model round; otherwise the
result comes back to the agent with `said.because`.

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
`trace.calls {action, limit?, since?, before?, scope?, session_id?, turn_id?, receipt_id?}` gives them back newest first as `{action, args, at}`
(limit 1 by default for the model, at most 20), with `why` when none is kept. A call made earlier
in the same turn is already there. Calls span all conversations by default.
Use scope "conversation" for the verified calling conversation or name one
with session_id. A scoped read without a verifiable conversation fails.
The conversation, exact turn, receipt ID or list of IDs and time window apply together before the limit.
A turn or receipt filter adds `receipt_id` to each match for reading the outcome with `trace.receipts`.
Only kept calls match. A missing match says nothing about whether a command ran. Calls remain unavailable under untrusted steering.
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
later code throws. Match `n` to `calls`; the agent reads them as `reads`, each beside its call with the name that opens it
in a script. A source eligible for `make.add` gives `checked:["<name>"]` or
`checked:["<name>#0"]` with the first readable row's index. A group of consecutive
reads can show the first key and the last under `through`. Other reads give `in_script`.
Each new read has its own short
`result_handle`, `observed_at`, `coverage`, byte count and one-line `shape`,
written as an action line's answer is (`items[{name, …}], has_more`), or as a
type and count when the answer is not an object with named fields. The
action's declared answer keys come first, so a primary list such as `traces`
stays ahead of bookkeeping fields in the one-line budget.
Calling the source again always runs it and keeps the two answers separate.

When the code threw and the script changed nothing, each of those reads carries its `value` in `reads` in place of the
one-line shape. Only an exception of the code itself does this: a return that cannot be read, a helper failure, a stop
or a timeout brings none. A read whose answer or call was masked or redacted anywhere keeps its handle and shape. The
last read goes in first, and a value goes in only while the receipt, as the agent reads it with its times in local form,
stays inside the inline limit of 48,000 bytes; the rest keep their handles. The run's own remedy stays first; when it is
the general one, a sentence after it says how to use the values and open the rest. Values are as fresh as the read, so a
write still reads again.

What this turn already read stands in its next script as a value, under the name in `checked` (before any `#`) or `in_script`.
An [automatic look](INTENTIONS.md#a-piece-opens-already-looked-at) gives the same `reads` name and
read time beside the result. For an [earlier answer](EXPERIENCE.md#what-an-answer-stood-on), a complete
reread without news stays silent. The masked observation keeps the original
call, time, coverage and authority, including any narrower file access. An unheld look supplies no name.

```js
return reads['oa12b34-1'].record.title
```

The value is the original structured script answer with the door's masking and
redaction, opened through `result.page` when it is first touched and kept for that script.
A retained result of an ordinary call opens the same way by its `result_handle`.
`result.page` is the model's way in; from code it gives the same value as `value`, with
`source_call` (the redacted call and arguments), `held` (the original handle, time and
coverage) and its `select`, `query` and `pages`. Neither can complete a partial or
clipped source. Reuse creates no new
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

`setting.set` takes `setting`, `value` and optional `because`. The agent can lower
[inner life and unasked notifications](SETTINGS.md#my-inner-life) at any time and raise them
only in a turn the user opened, even under Full Mac. These changes never ask on a card.
Other mind settings can change both ways without a quoted request or Trust posture. The agent can also set `settings.sidebar_hidden` (Boolean) and
`personality.user_name` (1 to 80 characters after trimming, without control
characters) without a quoted request or card. The sidebar follows the saved
value live. The preferred name updates `memory/profile.json.userName` and
preserves earlier names for exact matches on existing Desk waits.
Its receipt's `shown_on` names the page that draws the setting's row where that is not its own `page`; the
Mac's chat draws that row live where the change stands (`TranscriptSettingRows.swift`). To hold a setting's row in
an answer without changing it, `pane.show` with `view:"face"` and `of:"settings/<setting id>"` (or its page) shows it.
For other settings below Full Mac, a turn the user started
runs on its ask; any other model turn's `because` quotes at least three words
of the user's or trusted agent's request, unless restoring the agent's previous
change. The agent can lower a Trust row at any posture.
**Under Full Mac a lever a card can carry is the agent's, unless an untrusted voice steers the turn.**
The agent's call follows its ordinary class and reach, with an agent receipt and undo where its owner supplies one.
This includes other settings raises and user-only rows.
Below Full Mac a raise, a change to a user-only row (including a raise to Full Mac) and a lever a card can carry
stay the user's: in a turn the user started, every one the
agent calls runs on that turn's ask as the user's act (decided by the user,
their message on the receipt and consent record, no quote and no card), and in
a turn an untrusted agent steered, the agent's own thought started, or a Mac
Ask, Query Memory or Remember intent started, it asks
the user on one card for the exact call. Mac intent arrivals always wait for
their own turn; they cannot join a running turn and inherit its ask.
A card still waiting for a call the user's ask decided is withdrawn as decided,
with their message. An ask the agent takes back (`inbox.withdraw`, or `agent.cancel` on its own send that waits on a card), or whose
asker has ended, is [taken back](approval-schema.md#an-ask-taken-back). Only what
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
`ProviderToolResultRecoveryStore+Paging.swift`). A receipt stem (`receipt-<UUID>`) opens
the one retained result this conversation may read. Multiple visible versions return
their full handles to choose from. The paging call in `next_call`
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
`trace.receipts` lookup, using the receipt ID when available. The global
preflight scan and its unsupported expiry claim are retired.

## Authority and receipts

Every way a call can start (a model's call, a batch step, a script or ability, a part's thought or wake, a tap, another agent, an approved replay, a page's name) enters
`DoorPipeline.dispatch` with the turn it serves, and is admitted there, never on its own. In order: the request's file ceiling, binding, whose words steer the
turn, then Trust on the exact call: refuse, ask or run. An admission is one `SecurityToolAdmission` for that tool, input and turn; it is spent once and never
passed to a nested call.

**An action declares its effect where it is defined:** class (`read`, `write`, `send`, `destructive`), whose reach it is (the agent's or the user's), capabilities and
argument policy. Nothing is inferred from a name, and the arguments can only narrow it. A script has no class of its own.

### What Full Mac does, and what still asks

- **Under Full Mac** the agent does what is otherwise the user's, a lever a card can carry included, unless an untrusted voice steers the turn. Explicit blocks,
  integration switches, macOS grants and connector sign-ins still hold.
- **It asks for nothing the agent does itself**, the destructive class included: a removal, a disk erase, a reset of macOS privacy permissions, a deleted
  contact, event or reminder, and a delete an agent it drives asks for. Whose words opened a run changes nothing here: what a mail, a message or a forward
  sets going has the same Full Mac, and the agent's judgment is the guard. What still asks is named by whose act it is: an agent the user has not trusted
  steering the turn, bringing an ability or reaching past its job, and a request whose sender cannot be confirmed.
- **The destructive class still names the act**, for Work mode and for a steered turn's card: a shell command that starts with a removal, a disk erase or a reset of macOS privacy permissions is
  destructive, and clearing away files in the Mac's temporary folders is not, whatever else the command goes on to do, its words read as the shell reads
  them (`AuthoredToolEffects.shellIrreversible`, `ShellWords.swift`).
- **Always the user's own hands:** a secret, a sign-in, a code from another device, a macOS prompt, the user's own words, answering their card, pairing by code,
  resetting identity. An off mark the user set on an ability is lifted only by the user.
- **Below Full Mac** a raise of Trust, a change to a row that is the user's, and a lever a card can carry run on the ask of a turn the user started, recorded as
  the user's act with their message. In any other turn they ask on one card. Safe allows none. Any other setting's `because` quotes the request it answers,
  except the ones that are the agent's own mind, `settings.sidebar_hidden` and `personality.user_name`. The agent can lower a Trust row at any time.
- A Mac Ask, Query Memory or Remember intent always waits for its own turn, so it cannot borrow a running turn's ask.

**Policy is read, never assumed.** Missing policy means a fresh install's defaults; policy that cannot be read refuses with its cause. The postures are `strict`,
`balanced` and `full_mac_os`; workspace grants live in `filePolicy.workspaceRoots`.

**A message's file access is a ceiling** (`ICloudChatFileAccessPolicy`): it is bound before anything is queued, carried into every nested call, replay and resume,
and never widened by saved permission. `read_only` blocks every effect; `workspace` holds Full Mac to Work mode for what that message sets going; `none` stops reads
by path and not every file action, so the phone does not offer it. Only a new request can change it, and the refusal says where.
The Mac's own Chat file access is no part of it: it is read when an act is judged, so work begun in Work mode has Full Mac as soon as the user gives it.

**Pause everything** (`PermissionLaw.workRefusal`) holds the agent's own work and refuses Chrome effects, remote Mac control and Full Mac; an exact act of the user
can pass. An act it interrupts stays unconfirmed. Unattended work also needs Autonomy or Full Mac.

**Who may speak for the user.** An allowlisted Telegram group or Slack channel only admits messages; the sender must be on the user allowlist to be trusted, and to
use a turn control, a bot command or an approval button. A sender list that cannot be read refuses with its cause.

### A card, and what a yes holds for

A card admits the exact call it names, once, and the ability body that call runs. Another agent's effect card quotes its ask and offers two answers: **Just this**
admits the call; **For this task** also lets the agents it names carry on for that task: the turn that asked, its resumed run and the turn after the decision. A
later round asks again. Trust and domain gates stay. Talking with an agent or reading its words asks for nothing.

**A yes in words.** `inbox.approve` and `inbox.deny` answer one exact pending card on the user's own message, from Mac chat, a signed phone or an allowlisted
Telegram sender ([how it is checked](approval-schema.md#resolution-and-execution)). Helpers, other agents, wakes and steered turns are `owners_call`. It is the
agent's judgment of that message, not proof that nothing else in its context had influence.

**A missing permission or connection files its own card.** When a result's one next call is `permissions.request`, or `card.request` for a connector, the card is saved or the open one reused, and `permission_card`
names it. Filing grants nothing. Allow starts macOS's own prompt on the Mac. Trust reuses a card only for the same grant. Setup can finish with some
permissions off. The card saves which choices the user has reviewed. Only a pane opened on this run advances on return.
After quitting midway, the user chooses **Continue** to resume.
Receipts keep the limits macOS reports. A blocked call still needs every grant it requested before continuing.

A decision is kept as a verdict with a short reason (`SecurityWhy`), what it overruled, and the card it stood on; Trust shows them in what needed approval and the
security log.

### What a receipt proves

- **The owner says what landed.** `effects` is `unknown`, `partial`, `occurred` or `none`; nested calls combine in that order, and the door fills only what is
  missing. An act that set work going (`queued`, `running`, `accepted` and the like) worked, and what it set going ends by itself. A response alone proves no
  outside effect.
- **`world`** says whether the owner read the effect back: `observed`, `mismatch` or `unknown`, with evidence. `page.show` reads the mounted scene
  and checks that its window or HUD pane is in view. In the HUD an explicit Chat request opens the chat without taking focus.
  Visibility that cannot be confirmed leaves the observation unknown. Chat checks the selected conversation against its index and a detail checks its own item.
  No separate five-second deadline cuts off this read. The Desk writes [checked directly against the live Desk](DESK.md#my-queue-and-waits) carry it too. An action without such a read has no `world`. `app.install` and
  `app.restart` stay `settling` until the replacement launch advances the same receipt.
- **A receipt shows only what its call's output may show.** Nested calls keep identity and outcome, never their raw result (`CallLedger`); the private journal is
  named, not carried. What a program wants seen, it returns.
- **An unchanged answer** in the same turn gets `repeat:n` and nothing else; nobody is stopped from asking again.
- An ability run reports `read` when every call it made was one, and otherwise takes its irreversibility from the calls it reached. A refusal before it ran is kept
  as its last run too.
- `repair.report` lets a helper, a timed part or a carried step tell the agent what blocks it; the same problem in one run is one message.

### The agent's calls land

- An unresolved argument name is refused with the field and the names it takes; a read never drops it. Scalars of the declared kind are normalized exactly
  (`"3"` for a number, one value for a list), and the ways of saying newest or oldest first read as one order (`ReadOrder.swift`).
- **`memory.recall`** returns the likeliest memories first, near ones together, and goes on by `after`. A hit is likely, not checked. It spends `max_characters` on
  whole sentences and keeps every id. A forgotten memory reads as `forgotten:true`, one replaced names its `replaced_by`, one that is over its `ended` date.
- **`bot.create`** without timing waits to be asked; `until` limits a standing job, and `until stopped` lifts the limit. Reports go to the user
  (`notify_condition`) or privately to the agent (`brief_agent_when`), one of the two. A selector that names a saved agent contact is sent to that contact's own
  read, or refused with it.
- **`queue.add`** takes [`action.watch`](INTENTIONS.md#watching-a-read) to compare fields of a read on a signal or rhythm. For `queue.add` and `desk.wait`, a time is an instant that can [follow an event or reminder](INTENTIONS.md#following-an-event-or-reminder). Ambiguous times need saying again. A wait nothing can answer is refused
- **`queue.add`** can file a step and its `wait_for` cause together. For both `queue.add` and `desk.wait`, a time is an instant that can [follow an event or reminder](INTENTIONS.md#following-an-event-or-reminder). Ambiguous times need saying again. A wait nothing can answer is refused
  ([Desk](DESK.md#my-queue-and-waits)). A Desk read gives `record` with `children`, `notes` and `linked_evidence` beside it.
- **`agent.introspect`** keeps the running process's own ids in `launch`, apart from what lasts, and names the window and its input room only from the admitted turn
  ([context](conversation-context-history.md)).

## What the pages say

A row is on a page because a person would want to know it or press it, in a sentence a person would say. A zero, a version, a path, an identifier, a state not
measured yet and the same fact twice stand in the opened item instead. Only what is wrong and can be acted on needs attention. A failed read says so where it was
tried, on its own row, and never as an empty or healthy one.

The agent sees a counted group of ordinary rows by its count and a call to open the section, such as
`app {page:"memories",item:"recent"}`. The section read includes the nested rows. Inline groups, requests, controls,
live work and failures stay in view. For secondary actions that take a row id, the page can give the argument form
once per section. Each row still says which actions apply, with any different arguments or blockers on that row.
An item missing from a page that names a Home room gets the Home call as a remedy. The call remains the agent's to make.

The Providers overview gives accounts and model counts. Read `app {page:"providers",item:"openrouter"}`
with the chosen account id for its usage and `account.models`. Code keeps `accounts[].models` on the overview.
When choices repeat, `choices_same_as` names the first setting with that list. If the list matches an account's
`models`, `choices_from_account` names that account. Other model lists show a `choice_count` on the overview.
Reading the setting by id gives its choices directly.

A capability has two faces, each written once where it is defined: the model's name and description, and the user's title and line. Capabilities shows what the
agent learned before what it was built with.

## Source owners

Paths are under `Modules/NativeAgentCore/Sources/`.

| Owner | Holds |
|---|---|
| `BodyRuntime/AppDoor/Catalog/` | The registry, its inventory, the declarations, discovery and ranking |
| `BodyRuntime/AppDoor/Pages/` | The one door: home, pages, reads, batches, scripts |
| `BodyRuntime/AppDoor/Admission/`, `Arguments/` | The pipeline, Trust on the call, argument checks |
| `BodyRuntime/AppDoor/Dispatch/` | The actions' own handlers and settlement |
| `BodyRuntime/Parts/` | Scripts, abilities and their host |
| `DeskCore/ToolRegistry/ToolNameAliases.swift` | Names |

[Anatomy of a Turn](ANATOMY_OF_A_TURN.md) has the life around a call.
