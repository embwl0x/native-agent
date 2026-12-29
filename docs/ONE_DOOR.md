# One door: the contract

The agent calls one tool, `app`. It can read a page, act on what it read, find an unfamiliar action or write a program
over the same calls. Native actions and the agent's own abilities meet the same checks. Nothing needs loading.

Read this before changing how the door works. For one action's arguments and answer, ask `app {find:"web.search"}`. To
change it, [follow that same name in source](#where-actions-come-from). [Capabilities](CAPABILITIES.md) maps the
domains. [AGENTS.md](../AGENTS.md#where-things-are) says who decides changes to the agent's powers and the user's
controls.

## One door, every action

| Call | What it does |
|---|---|
| `app {}` | Opens Home, with the pages, their `pages_version` and actions available on every page. |
| `app {page:"chat"}` | Reads a page. Add `item` for a section or record, or `item:"actions"` for signatures and guides. |
| `app {item:"today"}` | Opens a Home name. **A Home command can act immediately.** |
| `app {find:"search the web"}` | Finds callable actions, pages and item reads. A suggestion grants no authority. |
| `app {action:"web.search",args:{query:"tides"}}` | Calls one action. |
| `app {actions:[…]}` | Makes [known calls in order](#a-list-of-calls). |
| `app {script:"return app.find('tides')"}` | Runs [JavaScript](#scripts) when a later choice depends on an answer. |

`step` names the call for the user, on one line shortened to 80 characters. Without it the call supplies its own name.
[`say`](#say) offers closing words. Put them beside `args`. With flat arguments, an action that declares a field of
the same name gets that field. Use the user's language for words meant for them, including later delivery.

Home and the turn's glance share [ongoing work](agent-communication.md#ongoing-work). Seeing a return leaves its
judgment open. A change counts as seen only as far as it was shown. Rows beyond the displayed group stay unread, and
an older reading cannot replace a newer one.

**Home Today** opens with what waits on the user. On a verified user turn with Remember across conversations on, it
covers results, trouble, reported endings and the agent's work since the previous verified user message across
devices. Without that time it starts at local midnight. Earlier activity today stands apart. Preview and a limited
audience do not get this account. Reading leaves the user's news, decisions and returned work untouched.

The [hand](#finding-and-the-hand) keeps familiar calls close across turns. Use `find` for the rest, including the
agent's own programs.

## Where actions come from

Run `script/show web.search` from the checkout. Follow these three stops under
`Modules/NativeAgentCore/Sources/BodyRuntime/AppDoor/`.

1. `Dispatch/Browser/BrowserActions.swift` declares the `ActionDescriptor` for `web_search`. It takes `WebSearchArgs`,
   answers `WebFindings` and declares a read that brings back other people's words.
2. `Catalog/AppActions+FilesGroup.swift` places it on the web page with `.fold("web_search", "web", read: true)`. The
   group name need not match the page. `ToolNameAliases.foldedTools` maps executor names to public IDs using
   `foldedEntries` and the Chrome verbs. Here `web_search` becomes `web.search`. `doorArgNames` translates argument
   names where necessary. `canonical` only trims whitespace.
3. `Dispatch/Browser/ToolDispatcher+WebSearch.swift` runs `dispatchWebSearch`. It chooses the
   [route](#extending-the-agents-reach). `WebSearchRoutes` shapes the answer.

Keep the argument and answer declarations beside the handler. The action's line should lead with what happens, in
words that can stand alone on a card. Discovery, validation, redaction and the hand use the same declaration. Give the
user a title and a plain description of the capability.

`AppActions` also takes verbs from a part's `answers` and exposes runnable abilities as `authored.<id>`. A native
declaration wins a name collision. An empty entry for a native verb can supply [a hand](HABITS.md#a-hand). A part
receives the verb with its arguments and remains subject to its declared reach, effect class and integration switch.
Revising a shipped part cannot downgrade a send to a read. The [manifest](skill_manifest_spec.md) owns admission and
updates.

`ActionCatalogue` reuses a settled base for the data root. Each lookup selects the agent's or another caller's
inventory and resolves verbs served by current views for that turn. Overlap with authored names can require rebuilding
the combined inventory. Never cache one turn's view as everyone's.

## Finding, and the hand

An exact ID gets the action's `args_schema`, `example` and `returns`. An exact item address gives a page call
under `read_next`. Action lines show up to 160 characters of the answer form, with `?` for
optional fields. An exact find gives up to 2,000. For the full form open the action's guide, for example
`app {page:"chat",item:"guide:pane.show:returns"}`.

`AppActions.ranked` weighs pages and readable items alongside checked actions, including active abilities and
live senses. Explicit IDs lead, followed by the preferred destination for a note request. The first five matches
and explicit IDs get space. Named contacts, helpers and pages bring their actions forward.
The first action gets an example and, for code, its full description. A nearest suggestion with
`reason:"no_match"` counts as zero matches. Index, model and schema failures are gaps in discovery. The call still
checks availability and permission when it runs.

In direct chat, a question about remaining usage on a named account can bring back the dated
[Providers reading](SETTINGS.md#mac--control--providers) and its gaps. A mixed question keeps discovery alongside that
reading.

**Finding a passage has a different standard of proof.** In web paragraphs and file lines, the words decide a hit.
Each must be present in the normalized text, or the source must cover the query's significant word forms. On a miss,
`MeaningSearch` can rank nearby passages by meaning and offer up to three in `nearest`. They count as zero hits.
Unread places remain unknown.

**The hand** is the stable list of call forms in the `app` schema. It includes `AppActions.bornKnowing` and actions
the agent has completed on at least three different days in the retained record. Direct calls inside batches and
scripts count. Previews, automatic reads, uncertain endings and a part's internal calls do not. Up to 24 frequently
used actions show answer forms too.

The model keeps its schema for the turn. Once drawn, the hand stays fixed for the process. Changes and newly familiar
actions travel in the catalogue appendix. The live inventory still decides what can run. A launch can reuse
`chat/hand.json` if its use stamp is at most 3,660 seconds old, the data root and life match and rebuilding with the
selected answer forms gives the same digest. The dispatcher must still confirm the offered set. The stamp records use
at the start of a round, never provider acceptance. A gap in the hand is traced as `app.hand` and leaves discovery
available. A round whose record could not be read offers what the agent is born knowing, and the next round draws the hand. The [working set](ANATOMY_OF_A_TURN.md#3-nativeagent-prepares-the-working-set-in-parallel) can suggest
relevant pages and actions outside the hand.

## How a call is read

Native tool calls and text markers carry the same request. Duplicate parameters in a text call prevent execution. A
malformed call gets one format correction. Another violation in the next round ends the turn with a provider failure.
`ToolNameAliases.doorCall` normalizes the call for admission. The host strips caller-supplied `__` fields before
adding its own.

**Resolve the name before assuming anything about its effect.** Argument preflight can refuse an unregistered action
before routing. If an unresolved name reaches `doorRouteAction` outside a script, Home gets a chance before
suggestions. When `AgentScreen` recognizes a read **or a command**, the router tries it as an item. For example, a
live `desk.N.done` item can complete work through the ordinary gates. Use `item` to request it explicitly. A misplaced
page name can open a Home read. A command there needs an explicit item call.

Home items accept neither `preview:true` nor `expected_version`. Use the named action for those checks. If resolution
fails, `unknown_action` can offer `try_instead` suggestions with reads first. Check each suggestion's `effects`. There
may be no read among them.

**Bind once.** `AppActions.boundArguments` reports a declared meaning or unique type match. Irreversible actions
require a declared meaning. Ambiguity fails. An undeclared `why` drops out. Arguments beside `args` fail, as does
`item` beside an action (`beside_action`).

A refusal with no effects can name one argument or indexed entry and keep the rest. Give that part next on the
same action or null to drop just that part. `DoorCorrection` repeats admission for the whole call. This covers reads and
the agent's own writes. Sends, deletions, anything irreversible, the user's levers and secrets never carry over.

Preflight, the card and execution use the same decoded arguments for the exact call. Secret arguments are masked
before recording or display. An approval that needs their values can keep them only in memory. A contract that cannot
be read cannot authorize a call.

**Pass the thing the agent saw.** An action can accept a returned record where it takes that record's ID. The record
carries context such as the conversation of a saved message, a piece's version or the start of one occurrence of an
event. A conflicting explicit version and link are refused. A checked record can reveal a change that a bare ID would
let through.

Conversation arguments and the Chat page prefer exact IDs, even archived ones. Otherwise a unique active title
matches `chat.list` or the stored spelling, ignoring case. Give the ID for ties. Arguments try a unique ID prefix last.

**Preview** checks proposed changes without making them. Eligible reads
[run live](skill_manifest_spec.md#preview-read-decisions). A program preview covers only the path reached. A Desk step or wait is read
whole in a preview, so one the act would refuse is refused there. Where a
page version applies, pass the returned `version` as `expected_version`. A mismatch on the opened page refuses the change.
Each window of the Make shelf or Tools list shares its whole list’s version. Internal checks and reopenings
cannot replace the version the agent saw in a successful answer.

A refusal before work starts explains how to correct the request. Look for `remedy` and the resolved action's
`argument_form`. After dispatch, preserve the owner's outcome and any effects. A failed readback after a write calls
for another read. Never repeat an effect for proof.

### A list of calls

Each entry of `actions` has its own admission and receipt. Eligible reads and folded actions can run once per value
of a scalar argument. Each failure keeps its explanation, including among `files.read` paths. A shared preview applies to every step. A shared
version check applies to its page. The returned page version carries forward on that page.

A refusal or approval filed without running leaves later steps eligible. After a failure, unconfirmed execution or a
wait in place for the user, later changes are skipped and eligible reads continue. A new message can hand the batch
back before the next step (`person_arrival`). What already ran keeps its receipts. A batch that fits one approval is
checked as a whole before asking.

A batch cannot borrow a previous result. The door refuses retired references with `retired_batch_keys` before
starting. Use a script for dependencies.

## What a call answers

The receipt separates what ran from what it achieved. `did` says `looked`, `kept`, `ran`, `sent` or `changed`. `came`
says `done`, `not done` or `not known`, with the owner's explanation. The owner's own state, such as `queued`, can
remain in `status`. A send held locally can be `kept` and `not done` until evidence arrives for
[that exchange](agent-communication.md#what-a-receipt-knows).

`TurnEngine.modelReceipt` shortens settled answers for the model. A clean script can show `returned`, `log`, `changed`
and `reads`, grouping repeated changes with `times`. Keep failures, waits, cuts, unknown effects and source marks
visible. The transcript and trace keep evidence subject to redaction and
[retention](runtime-storage-limits.md#results-pictures-and-files).

**Coverage belongs to the source.** A step can finish, even change something, and still have gaps. A batch reports
such gaps with `partial`. A complete page may have a continuation. Neither proves a complete search.

`AppToolExecutor.doorReadsOn` checks the whole result for gaps first, including missing coverage, `shown` below
`count`, a cut retained body or a continuing source. Then it checks each list's own markers and the enclosing answer.
A continuation counts even beside `has_more:false`. A total can establish completeness only for its own collection.
Return the offset and a total or explicit continuation status for a bounded list. Filling the limit alone proves
nothing. A projection cannot strengthen that evidence.

**Follow a determined read.** When a remedy supplies one eligible read in `next_call`, the body can make it under the
turn's gates and record it. It never follows a change, user decision, preview or ordinary page continuation this way.
`TurnEngine.followDeterminedRead` can reuse a successful read when intervening receipts establish no effects.

Reads run in full. With a complete answer still in context this turn, the model can see only changes.
Match the same call, or a Chrome page by tab, document, address and scope across actions. Cuts and changed coverage
get a full reading. Scripts and the record keep the answer. See [repeating reads](INTENTIONS.md#repeating-reads).

### Numbered steps

`ReceiptSteps` matches each step to its receipt by number for history and the window. The request can identify a
target. Only the receipt can establish a change. Keep failures, partial effects, later reads and steps never started
distinct. Missing or conflicting evidence leaves the outcome unknown.

Scripts and batches keep redacted operations in `receiptEvidence.ops` before clipping a long result. Older rows prove
only what they kept. For a reversible change keep the step's receipt ID and the evidence needed to check both ends.
`undo` takes that ID or looks for the last change here. Only a removal can be named from another conversation, and
untrusted steering prevents that lookup. An alternative name after a collision needs its own confirmation. A
successful undo requires a matching readback. Trust switch and preset receipts distinguish saved fields from
the displayed value. Undo needs matching fields and an exact inverse.

### Whose words an answer holds

An action declares whose words it returns. Undeclared sources are treated as other people's words. `whose` identifies
sources such as a page, a file or command output. Scripts, batches, abilities and helpers retain the sources their
calls read. `sight` flags text such as an address or command fragment found in someone else's words this turn and
absent from the user's request.

These are evidence for judgment. Peer steering has its own marks, including `peer_sources` and
`untrusted_remote_data`. Quoting a person does not give the speaker that person's authority.

### Say

`say` beside a call offers words in advance. A script’s returned `{say:"…"}` takes precedence. For an exact
whole-number question it can return one answer with a quantity the user can slide.

```js
return {say: {varying:"people", from:45, through:65, at:50, step:1, tests:[
  {name:"cover costs", unit:"USD", each:12, eachLabel:"ticket", fixed:[["room",-420],["band",-240]]},
  {name:"fit", unit:"seats", each:-1, eachLabel:"guest", fixed:[["capacity",60]]}
]}}
```

Each test passes when `sum(fixed) + each × x ≥ 0` in its own unit. Name the aim as a verb phrase. Give
the actual terms, never an estimate, rounded fee or rule fitted to samples. The positive step defaults to
one and must land on `at` and `through` from `from`. `AnswerEdge` checks both ends, finds each change
and writes the starting result, common interval (or “None fits”) and working. Invalid forms return the reason.

`TurnEngine.judgingSay` checks that the work landed, without a preview, Stop, open decision, partial or unknown
outcome, irreversible step or waiting arrival. The words must be nonblank, fit one result page and pass secret
redaction unchanged. **Advance words** also require a whole answer and a confirmed change. A pure read or a read after
the change requires answering from the result.

`said.stands` comes with `words` or a reason in `because`. Only when every call in the round has standing words can
the turn end in those words without another model call. When the user cuts in on a reading and
the turn offers to resume, one script can return `{say:"…", readOn:true}`. Only that exact answer
closing the same question alone can resume the reading. Omit `readOn` to leave it there.

## Scripts

`AppScriptRunner` gives `OwnedProgramRunner` a fresh JavaScript function body, up to 512 KiB. Call
`app.web.search(args)`, `app.call(id,args)` or `app({action,args})`. Use `app.read(page,item)`, `app.find(words)` and
`app.log(text)`. Calls answer synchronously. No direct filesystem, process, network or timer API is available to the
script. The progress clock excludes time waiting on the host. Pass secrets and `chat.working_memory` only in a single
action outside recorded code.

- Before execution, a detectable reference to a missing top-level answer field can refuse the script with the line and
  available fields. Nested fields are outside this check. [Abilities](skill_manifest_spec.md#repairing-callers) also
  undergo this check.
- Only a live top-level script can use `app.read("home",name)` to bind a concrete Home record to its ordinary read
  action. It records that action. This does not open commands, rooms or unknown names and requires the explicit page.
  Preview and saved parts do not get this route.
- Each call passes its own gates. An ordinary failure can throw `AppError` with its receipt. A pending approval or
  interaction stops progress at that call. Catching an error cannot authorize a blocked action. Earlier changes stand.
  [Stop](STOP.md) cancels work and waits for settlement. A journal replay uses the saved answer of a completed call.
- Object answers carry a nonserialized `form`. `form.value` gives the primary value. `form.complete` is true, false or
  null when evidence is absent. Read `form.why` and use `r.more()` when `r.form.next` is set.

### Three limits on a read

| Where | What fits |
|---|---|
| A list returned to running code | `Reach` allows **8 MiB less 256 KiB** by default for a script. A part gets **half its remaining ledger**. The first row can exceed the allowance when nothing has been spent. |
| Observations held by this turn | `ScriptObservations` holds up to **256 reads and 8 MiB** in total. `dropped` and `not_held` explain losses. |
| A retained result on disk | `ChatToolDispatchTracer` gives `ProviderToolResultRecoveryStore` **256 KiB** for a read marked `reader:"code"`, otherwise **4 MiB**. A cut is recorded. |

Code can ask for a whole list up to its own `limit`. Ranked reads retain their usual default count and externally
paged sources still page. None of these budgets establishes that the program saw the whole source.

A later live script can use `reads[name]` for a masked observation from this turn. Take the name from `in_script`,
`checked` before any `#`, or the observation's `result_handle`. Authority, audience, steering and file access must
still match. Calling the source again gets a fresh answer. A held value proves no current version and grants no right
to write.

If the JavaScript itself throws without effects, clean held values can come back newest first within the 48,000-byte
inline answer. A Stop, timeout, unreadable return or helper fault does not trigger this.

### Returned text and saved calls

After execution, `Resources/Senses/part-kit.js` can expand a quotation cut mid-sentence. After trimming whitespace and
edge ellipses the fragment must contain whitespace and at least 40 UTF-16 code units, and occur once in one distinct
source string. It skips repeated or ambiguous matches and top-level `say`. Up to 4,000 extra units are shared across
the call. `more` marks a remaining cut. `found` can point to a misplaced field and `error.holding` can describe the
answer's shape.

`trace.calls` gives reusable arguments for landed calls. `app.past(id)` gets the newest and `again(changes)` makes a
new call through the gates. Redacted calls, secret arguments, credential writes and arguments over 16 KiB are
excluded. Untrusted steering bars access. A missing entry proves nothing about execution. Saved script text that could
be secret is hidden. Calling the masked copy is refused with `script_text_hidden`.

`result.page` opens the retained answer by `result_handle`. A receipt stem that identifies several visible versions
requires a choice of full handle. Use the returned `next_call` to continue, even across a relaunch while the result is
retained. Paging, searching and selecting operate only on the kept answer. To check the source again, call its reader.

## Authority and receipts

Every call carries the turn it serves. `DoorPipeline.dispatch` checks the request's file ceiling, binds the call,
accounts for who steers the turn and applies Trust to that exact operation. Admission is single-use and never passes
to a nested call. A script’s effects come from the calls it reaches. The desktop courier spends admission before
scoping the target. Its `go` checks the screen inside that operation and rechecks before sending.

An action declares class (`read`, `write`, `send` or `destructive`), owner, capabilities and argument policy. Judge actual
paths, recipients and controls. Resolve a [project address](CAPABILITIES.md#files-and-shell) to one folder. Check every
`ShellWords` command for deletion, exempting scratch cleanup from irreversible changes.

### What Full Mac does, and what still asks

`PermissionLaw` distinguishes reads and the agent's own work from changes that reach the user. For those changes Safe
blocks, Work asks and Full Mac runs, including destructive actions. An explicit block, an
[integration switch](CAPABILITIES.md#connected-apps), a macOS grant or a connector sign-in still applies. Missing
policy gets fresh defaults. Unreadable policy refuses with its cause.

- **The user's own acts** include supplying a secret or sign-in code, answering a macOS prompt or approval, speaking
  as the user, pairing by code and resetting identity. Only the user can lift a block they placed on an ability. Full
  Mac covers controls a card can delegate.
- **Below Full Mac**, a qualifying request in a turn the user opened can decide an eligible control, Trust increase or
  user-owned setting as the user's act, with their message recorded. Otherwise the change needs a card where asking is
  allowed. A Mac Ask, Query Memory or Remember intent waits for its own turn.
- For other settings that require a request, `because` quotes at least three words from the user or a trusted agent
  when there is no opening user ask. Restoring an earlier change requires matching evidence. The agent can lower
  Trust. [Inner life and unasked notifications](SETTINGS.md#my-inner-life) can be raised only in a user-opened turn,
  even under Full Mac.
- **Untrusted steering** limits Full Mac to Work. Reading a peer's words requires no approval. Effects under that
  steering need the user's decision. A channel or group allowlist admits messages without authenticating senders.
  Saved `senderSigned` records the signature check and grants no authority. A remote effect with an unverified
  sender or required signature can still need a card.
- **Pause everything** holds the agent's work. The exact act the user decided can pass. An interrupted effect stays
  unconfirmed. Unattended work also requires Autonomy or Full Mac.

A request's **file access ceiling** follows nested calls, replay and resume. Approval cannot widen it. `workspace`
limits Full Mac to Work. `none` blocks an explicit path on the file reader, without disabling every file operation.
`read_only` blocks non-reads except actions declared as the agent's voice (`chat.post` and `reply.attach`). The voice
exception also applies to peer effect approval. [Delivery and attachment checks](#the-agents-calls-land) still apply.
Only a new request changes its ceiling. The Mac's own Chat file setting is checked live.

### A card, and what a yes holds for

A card covers the exact call and ability body it names. On a peer effect card **Just this** covers one call. **For
this task** covers the named agents for the asking task, its resumed run and the follow-up to the decision. A later
round asks again. Trust and domain checks still apply.

`inbox.approve` and `inbox.deny` can carry the user's own opening message under the
[approval rules](approval-schema.md#resolution-and-execution). Some decisions require a tap. A verdict records the
reason and what it overruled. Approval alone proves no execution.

A remedy calling `permissions.request` or a connector `card.request` can file or reuse a matching card.
`permission_card` reports the result. Filing grants nothing. Allow starts the Mac's permission flow. Reviewed choices
survive quitting. Only an open step begun on this run can advance on return, otherwise the user chooses **Continue**.
Setup can finish with some grants off. The blocked call still needs all its grants.

### What a receipt proves

The owner reports `effects`. Nested results combine in descending order of precedence, `unknown`, `partial`,
`occurred`, `none`. Preserve what happened even if later work failed. Acceptance, queuing and starting each prove only
that stage. A program's public call ledger keeps identity and outcome. The program chooses what to return from its
private answers.

Where the owner checked the result in the world, `world` is `observed`, `mismatch` or `unknown` with evidence. A
missing observation proves nothing. For `app.install` and `app.restart` the receipt can remain `settling` until the
replacement launch updates it. For example, `page.show` checks the mounted destination and window or HUD visibility.
Chat checks the selected conversation and a detail checks its item. A successful request to open something alone
cannot establish sight. [Desk](DESK.md#my-queue-and-waits) owns evidence for its writes.

### The agent's calls land

`reply.attach` selects a file, picture or Make version for this draft. Select again if the return is withdrawn.
`chat.post` can carry one too. A refused attachment blocks the post. Under untrusted steering only an image ID
shown this turn qualifies. Keep the allowed bytes and check them at send. A destination can receive a smaller
copy or report a missing file.

Keep selection, commitment (`message_facts.accepted`), notification, delivery and reading separate.
A route failure stops the post. If words crossed, the call returns them and skips the post. Call again to send.
Identical posts share one message per turn and chat. Reconcile interruptions at the recorded destination.

[Unasked news](SETTINGS.md#look-shortcuts-and-this-app) can go to Inbox without posting. A scheduled notice keeps the
request that scheduled it. A notice from the user's conversation opens that conversation. One from an agent thread or
the agent's own work opens its Inbox note.

## Extending the agent's reach

`web.search` uses the configured SearXNG service. Without one, on a Mac with Chrome it uses the user's search engine
in a background tab of its own. `BrowserConnectionMirror.usesChrome` includes installed but disconnected Chrome. Only
a link still down after attach calls for **Reconnect Chrome**. An unreadable configuration or failed search never switches routes.
With neither service nor Chrome, `no_search_route` leaves the query unsent and points to a separate Mac window read.
The agent can use `mac.look` and `mac.act` in the Mac's browser. An empty result with gaps cannot establish absence.

`web.read` starts a fresh HTTP fetch for a URL in an ephemeral session. Redirects from public addresses to private
ones are refused. The connection is not pinned to the checked address, so DNS rebinding remains a risk. A failed fetch
stays failed. A successful thin or script-gated page can require
[a rendered read through Chrome](../Extensions/NativeAgentChrome/README.md#webread-through-chrome), which may be
signed in. Without Chrome the HTTP answer remains partial. With Chrome but no connection the door attempts Chrome and
keeps the failure with the HTTP evidence. Reusing the HTTP `source_id` in the same turn searches that edition without
opening a tab. A Chrome snapshot is separate. A
[page only the user can answer](../Extensions/NativeAgentChrome/README.md#a-page-only-the-user-can-answer) can wait on
a card.

## A press on a page

Chrome click, fill, select and keypress take a row or whole name in `node_id`. Narrow a name with `role` and `near`,
as in `chrome.click{node_id:"Mute",role:"button",near:"Call bar"}`. One live control must match the read.
Presses, including double clicks, drags and submissions, go directly under Full Mac. Untrusted steering requires approval.

Where sending would ask, a click or key can go directly when the
[page structure](../Extensions/NativeAgentChrome/protocol/PROTOCOL.md#acts) proves it stays inside. Otherwise the app
reads the page and judges the control in context. `SetsOffJudge` distinguishes no outside effect, sending, buying,
deleting, signing in and uncertainty. Only the first goes directly. `only_inside:true` refuses anything else with
`sets_off`. `mac.carry` uses that restriction for page clicks and keys. Acknowledgment alone stays `not_known`.

**Approval binds both ends.** `PagePress` records the terms. The caller cannot supply them. The site, control, form
and any observed total travel with the effect to Trust. Work asks and Safe refuses. After approval a fresh read must
establish the same address including query, element identity, role, label and terms. Both ends of a drag must match
their document and form, including nearby text for repeated labels. The destination must still accept a drop.
Missing identity or changed terms stop the press. A new press needs a new decision.

A [field batch](../Extensions/NativeAgentChrome/protocol/PROTOCOL.md#a-held-form) stays on the site, document and form
it read. After approval, numeric field or submit references are refused if the original snapshot is gone. Stop at the
first field that failed to hold its value. Earlier effects stand.

A changed target stops the press (`dispatched:false`). The readback can supply `page` and `current_rows` with
choices by name, place and `node_id`. Missing while loading is `unseen`. A failed read gives its cause.
Nothing repeats automatically. While an uncertain press is remembered, the next attempt shows the page first.
Check it before pressing again.

## What the pages say

Following a link returns the opened page’s name, version, actions and guides. `resolved` identifies a changed
destination. The actions item groups blocked IDs by the same reasons as `find`.
A failed read belongs where it failed, with its cause. Never represent it as a healthy state or an empty list.

Ordinary groups can collapse to a count and the call to open them. Keep controls, live work, requests and failures in
view. Rows can share argument forms within a section, with individual targets and blockers on the rows. Use
`page_actions` to reach the page's declarations. For settings that share choices, `choices_same_as` points to the
first list. Providers can point to an account with `choices_from_account` or show `choice_count`. Open the setting to
read its choices.

A page read leaves the user's selection alone. Outside Full Mac, moving the user's screen to show a page or pane
requires a turn the user started. A request to show something must report what actually came into view. A failed
refresh must leave the receipt for a committed change intact.

### Reads with a law of their own

- `chat.search` matches saved messages and titles separately. A hit carries its speaker and route. `preview_is_text`
  distinguishes a whole message from an excerpt. Pass the hit to `chat.message` for the
  [saved exchange and its evidence](session-conversations.md). In `mode:"quotes"` a saved draft or quotation proves
  only what was written. Publication needs its own receipt.
- `context.expand` resolves a pointer through its owner's gates. A message joined to a running turn belongs to the
  receiving turn. Do not attribute work that started earlier to the later message.
- `record.read` distinguishes the live turn notebook from
  [committed history](EXPERIENCE.md#reading-the-agents-own-record). An ID opens its row. Desk numbers and handles
  show changes before looks. Lists give refusal reasons. Open one for the receipt. Untrusted steering excludes the global notebook
  and limits history to the serving conversation. See the [helper’s notebook](session-conversations.md#the-notebook)
  for its separate rules.
- With several IDs, `trace.receipts` gives each missing one its own line. An act whose card settled later has two rows
  under one receipt, the call and the settlement. A selected field can be absent, and a missing row in a partial read
  proves nothing. Under untrusted steering, receipt reads stay in this conversation and `trace.usage` is unavailable.
  Usage covers only reported values. An unreported count is unknown. For a commission,
  [the job](agent-communication.md#jobs) keeps dispatch, delivery, the work's ending and judgment separate.

### One made thing

Make holds one piece across devices. Parts keep their IDs. A split paragraph keeps its ID on the first
part and gives new IDs to the rest. `piece.put`,
`piece.cross` and `piece.remove` operate on one element. Omitting `ref` targets the
[standing board](DESK.md#table-and-pieces). A later hand edit protects the piece from an earlier reading
(`changed_by_hand`). An unreadable piece leaves its neighbors available and the listing qualified.

`make.add` takes ordered `checked` keys from direct, batched or scripted reads this turn. They pin text or message
windows and indexed receipt or evidence rows. Masked, unheld or unauthorized selections stop the add. Different
checks can version identical bytes. `make.read {evidence:"ref@n"}` reopens windows through this turn’s gates,
comparing coverage and content. Only confirmed absence counts as gone. Reading receipts cannot repeat actions.

Keep the version chosen by the work distinct from the newest. Sending or exporting without an explicit version uses
the conversation's choice, otherwise the newest. Conflicting choices require `which_version`. A question about a
marked movie moment stays with that cut even when a newer version exists. Export and attachment report omissions in
`left_out`.

### Files and pictures

[Files and shell](CAPABILITIES.md#files-and-shell) owns paths, searches, positions and media reads. A version and the
coverage of a read travel together. A preview proves no text coverage. A redacted page stays out of previews. A
comparison sheet holds original paths and revisions for the turn. Opening, attaching or resuming a deferred crop
rechecks access and identity.

A picture competes for space in the fitted model request. A script, OCR or a file reference can return useful facts
without showing pixels. With `image_pixels:false` the read gives no evidence of visual inspection.

### Views

`pane.show` can draw a subject directly or project a face from data. The projection has no actions, notebook or model.
Up to eight named reads beside the subject run through the showing turn's gates. They leave its seen state alone.
Later reads run with page authority only while the view or its line is in sight. A failed refresh qualifies the last
good value.

Admit each source when publishing it. Files use the attachment checks, addresses must be able to open without a card,
and pieces bind to a version. A refused source shows its cause. A dry drawing shows nothing to the user. An invalid
face reports the offending paths so the agent can repair it before showing it. A live show reads afresh and reports
presentation. A version the user selected takes precedence. See living views for the design
and `guide:pane.show` for the call.

### A view rests as its line

The HUD watch shows one line. A needed read’s failure or staleness replaces its value. A
turn to `attention` or `failed` is news. Only the **whole current result** visible on the card or at the top of the
open view earns a reading for that showing. A quick close leaves it unread. After a reading, the same tone can be news
again once the user has seen it calm. Sending it back holds it quiet until opened.

A [Desk question](INTENTIONS.md#watching-a-read) in `until` beside `sections` makes the line `done` on yes or no.
Partial reads display but prove nothing. Cards wait for a reading. Views can stay until closed or a deadline.
`turn.record` follows the showing turn through its end.

### A view's one place

A live pane belongs to one showing in its conversation, on the card or out on the desktop or in the Work pane. Save
its still before replacing another showing. A save failure leaves the previous showing in place. Ending stops reads
and controls. The conversation and phone can still show the drawing without secret fields, calls or file grants.

Respect the user's position, size and control values. A new design keeps surviving settings by ID unless reset. Send,
Keep, Take out and Close are bound to the showing the user saw. A tap on an ask can start a turn in that conversation
with the control values and ordinary message authority. Pointing at a mark or selecting words supplies context alone.
Keep makes a piece in Make. A restored pane must admit its sources again.

### Native windows

`mac.look` leaves the user's windows in place. `mac.act` yields to the user's hand. A window's menu command must
still reach the window the agent read or its own sheet, with the same document. Unreadable focus refuses the press.
Report separately whether input went out and what the target confirmed. A save needs evidence of a change to the
destination file. See Mac control and [Senses](SENSES.md) for identity and readback.
