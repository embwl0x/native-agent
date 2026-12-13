# Agent conversations

This answers how the agent connects to another agent, binds sends and replies
to an exchange, and brings a commissioned job back into the conversation.

## Every agent is itself

`AgentPeerStore` keeps contact identities, route configuration and observed
proof. A contact brings its own service identity and conversation. A helper
uses its `StandingBots` loop. The agent's own line uses its held turn in an
own-work session. [Session conversations](session-conversations.md) owns
the session kinds.

`AgentConversationSession` coordinates the conversation, and
`AgentConversationStore` keeps its retained exchanges, reply locators and
delivery evidence. A conversation label helps select the room. Exact remote
IDs locate retained work. If a bare `conversation_id` matches one record's ID
and another record's transport ID for the same contact, ordinary retained
reads and sends refuse the selector and return the matching record IDs.
Replace `conversation_id` with `conversation` containing the intended record
ID. When records share only a transport ID, the newest record selectable by
label wins. An ID match takes precedence over a label. A label that names two
threads with one contact is refused with their record IDs. A timed `agent.read`
first looks for its watch target using transport locators and recency, then
calls the ordinary read for admission.
`ContactThread` owns the transcript bytes.
`AgentConversationContinuation` brings a returned answer to the asking
conversation, with recorded origin and steering on the admitted `Turn`.
The [experience record](EXPERIENCE.md) owns what happened and what remains
owed. The Face reads contact and transcript projections. Elsewhere follows
the [shared timeline's bounds and disclosure](EXPERIENCE.md#reading-the-agents-own-record).

## Agent-facing actions

Use the model's [one door](ONE_DOOR.md). `AppActions` publishes the contact
actions and `ToolDispatcher` routes them.

| Action | Use |
|---|---|
| `agent.contacts` | `ToolDispatcher` reads saved contacts and reuses observations. `details:true` expands the reading. When the user asks to find agents, `discover:true` refreshes discovery. `discover:"<name>"` checks saved matches first and discovers on a miss. `AgentDiscoverySession` can return a `recipe_draft` for an unrecognized host. |
| `agent.connect` | Connect or disconnect a named host or exact peer. See [Connecting by name](#connecting-by-name). |
| `agent.message` | Send `agent` and `text`, with a conversation label where supported. `wait_seconds` accepts 0–120 for a live lane; omitted, the contact's record sets it (see [The default wait](#the-default-wait)). `expects_reply:false` never waits for a reply. Async routes return their retained receipt. |
| `agent.read` | Read an existing exchange, exact reply or job. `exchange` reads one send for its whole life (see [Held sends](#held-sends)). `await_jobs` waits for the agent's own lines (see [Jobs](#jobs)). List tasks with filters in a separate read on an A2A contact. |
| `agent.cancel` | Stop the named job or contact work through its route. `exchange` withdraws one held send, however old, and `clear_queue:true` also withdraws queued follow-ups. |
| `agent.reply` | A contact's connecting ability answers in that contact's conversation. Without `exchange` it answers the one send to that contact still awaiting an answer (one that expected a reply, is not waiting on approval, and whose held record is neither answered nor withdrawn); when several are, it names them and lands nothing. `done:false` supplies progress. |
| `agent.jobs` | Read retained jobs and their return deliveries. |
| `agent.repair_jobs` | Recover readable retained jobs, preserve the original job file and report records set aside. |

A contact wait takes `wait_seconds` from 1 to 300 and accepts the contact,
locator, `exchange` and details fields. Use a separate read for history or task filters.

### Held sends

`HeldSends` keeps one record per held send (`agents/held/<send>.jsonl`): the
contact, the asking conversation and the send's own words, short and redacted.
Only its answer or the agent's withdrawal ends it; nothing expires by time, and
leaving the conversation's 32 retained exchanges changes nothing. An exact
`agent.read {agent, exchange}` reads the retained exchange and the held record
together, or the held record alone once the exchange has left the window:
`answer_state` (`awaited`, `answered` or `withdrawn`), the answer as untrusted
peer text, and `release_with` while it is awaited. A conversation read lists
every held send of that conversation still awaited under `awaiting`, each with
its exact read; a held folder that cannot be read is reported there as
unavailable, never as an empty list. `you_asked` (in both) shows the send's
words only when the send's own record is unsteered; otherwise the identifier
and the read call stand alone.

The same exact read with `wait_seconds` resolves that exchange first: a
conversation or protocol identifier that names another conversation is
refused, never dropped. The waiter holds the send in its invocation before it
parks, so the answer it receives starts no second return.

`agent.cancel {agent, exchange}` lets one go, after the same checks a stop
makes: the held send's own conversation, in its original chat, on its saved
route; a named conversation that does not hold it is refused. A withdrawn send
its contact never took ends as `cancelled` in its conversation, so it no
longer holds a place among the 32; one already taken keeps its delivery
evidence.

A held answer returns as one `returned` happening in the asking conversation,
naming the conversation it belongs to and, when the send's own record is
unsteered, the question it answers, with the exact `agent.read` call. The
answer's words never ride in the happening; they arrive by reading it, where
they are marked as the contact's own. The answer is marked delivered only when
this invocation's contact read returned it, in the conversation that asked,
and its receipt was kept whole with its checkpoint written; otherwise the
return still comes. A late answer returns to the scope and authorship its own
exchange recorded, not the conversation's current ones.

### The default wait

A given `wait_seconds` is honoured as asked, except that an
`expects_reply:false` send never waits for a reply: it holds at most 2 seconds,
for its own admission or approval receipt. Omitted, a send the user made from
the Mac waits 20 seconds; the agent's own send takes its default from the
contact's record (`AgentConversationSession.lateToAnswer`). Each exchange
records at admission whether it expects a reply; an older exchange without that
record counts only when it got an answer or left a held send. Each counted send
is measured by when its answer arrived against when it was sent: the held
send's answer for a held lane, otherwise the exchange's settled reply. Within
20 seconds is in time, whether or not anyone waited; later, or still unanswered
after 20 seconds, is late. Failed, refused, cancelled, stopped and withdrawn
sends, sends that waited on an approval card, and impossible or future dates
do not count. When the three newest counted sends were all late, the default
is 2 seconds: long enough for the send's own admission or approval receipt to
come back through the ordinary waited path, not long enough to hold the turn
for a reply. `wait_detail` then says the contact's last three counted sends got
no answer within 20 seconds, and the reply returns to the conversation as any
pending reply does. Otherwise, and for a contact with fewer than three counted
sends, the default is 20 seconds. One answer in time among the three restores
it.

Message receipts carry `message_facts` for the exact send. Each of `accepted`,
`reached`, and `read` reports its state, evidence boundary, and identity.
A saved local exchange or queue entry establishes acceptance. If a contact
resend accepts the replacement and fails to withdraw the held copy, the window's
failure receipt carries the replacement's redacted `message_facts`. Recipient-side
evidence establishes reach, including the written tool response that releases
a held send. If the app restarts before settlement, delivery stays uncertain
and the send stays out of later responses. A confirmed failed write returns
the message to held. A correlated saved answer establishes both reach and read.
Silence leaves the later facts unknown. Use `message_facts.read_with` when it is
present to inspect the same retained exchange through `agent.read`. This read
returns the exchange's `last_send_status`, leaves the reply available, and
makes no transport call. The compact dispatch trace keeps these states and
identities and the `message_facts.read_with` locator, its action and identity
arguments only ([One Door](ONE_DOOR.md#authority-and-receipts)).
A `trace.recent` read joins the later receipts in the window it scanned that
carry the same `message_facts.id` onto each send receipt it returns as
`later_facts`: for each fact, the latest observed state when it differs from the
send's, with its evidence id, `at` and the witnessing `receipt_id`. The join
stays inside the read's own scope, carries states and ids only and leaves the
send-time facts as they were. An ACP peer refusal settles the send as `failed` with
`sent: true` and `completed: false`, and retains any text from the peer.
An A2A reply or completed task carrying a typed provider failure keeps peer
text as evidence and records no successful round trip.

### Outgoing files

`AgentMessageFiles` admits `files:[{path}]` on saved A2A routes without an
ability override. `ToolDispatcher` reads the checked attachment bytes and
allows up to four regular files totaling 8 MiB. The A2A adapter sends inline
file parts. Missing, unreadable or refused attachments can block the whole
send before text leaves. The other contact send adapters accept text.

## Jobs

`AgentJobs` accepts `agent.job {agent,brief,continue?,instructions?,as?,provider?,model?,effort?,from?,result?,where?,reach?,done?,desk?}`.
It retains the commissioning turn's file-access ceiling and peer steering.
`agent.job {agent:"self", continue:"<job id>", brief:"<what to do next>"}`
continues an ended line of the agent's own through the same commission path,
Trust, approval and file-access eligibility as a new line. Its scope is the
same nonempty runtime-bound conversation `await_jobs` requires, and it must be
the conversation that commissioned the line. The line keeps what it was born
with: `instructions`, `as`, `provider`, `model`, `effort`, `from`, `result`,
`done` and `desk` are refused with `continue`. A line that is still working is
refused (wait for it with `await_with`, then continue it), as is one stopped by
`agent.cancel`, one from an earlier data-root life and one with a flight still
live. One locked write is the durable record: it checks those, then sets the
line working, counts `continued`, saves the new words as `said`, starts it now,
narrows its file-access ceiling by the sender's, unions the sender's peer
sources and the replaced report's recorded sources into its peers, and clears
its ending, report, check, received mark, owed return and unregistered
deliverables; the replaced private report file is retired once that write
commits. The line's next turn runs in its own conversation with `said` as its
message, and a restart resumes it with `said`, never the original brief. Its
ending carries a new return identity: a return of an earlier ending is let go
as obsolete on the conversation and thought routes before delivery, a whole
read marks only the ending it read, and retention retires a job only when its
ending is unchanged under the lock. The receipt is compact (`job`, status
`continued`, `state` `working`, `read_with`, `await_with`, `stop_with`), and
`continued` is an in-progress status as `accepted` is; `agent.job` and
`agent.read` name `continue_with` on an ended line that can continue.
`AgentJobStore` owns job state. When settlement owes a return, the store records
the obligation and the terminal state in one write. Launch offers current-life
owed returns to Attention, and the store clears each obligation after Attention
confirms the committed happening. When the store is full, retention retires
only an ended job whose return is neither owed nor still open in Attention; if
Attention cannot be read, nothing is retired and the commission is refused with
that cause. The job's route owns start, stop and
completion. Another agent's job can use Codex, Claude Code, ACP or A2A when
the contact supplies that door. A2A Stop selects the live run by local job ID
and uses the saved remote task ID to locate the task at that contact. A typed
provider failure in an A2A reply ends the job as failed before a deliverable
is recorded. A repo job can allocate a worktree through
`BuilderWorktreeAllocator`. `AgentJobs` checks `where`, and each local launch
door checks its actual working directory at start and resume, including a saved
contact default when `where` is omitted. The checks refuse protected data and
credential paths, Git metadata directories and indeterminate Git discovery.
`JobDoors` checks requested write paths relative to the actual working directory.
Use `agent.read` for the report, check result and retained deliverable,
`agent.apply` for the gated merge, or `agent.discard` for a settled worktree.
Settlement records the Make references of registered job artifacts, including
patches, even if Stop wins the terminal state. If the receipt write fails,
settlement records repair debt. A finished job is not a satisfied request: the
check judges what the job delivered. A file check passes only when its path is
a regular file modified during the job, at or after the job began (the same
mark `JobDoorArtifacts` uses for what a job changed); a repo job's path is read
in its worktree. A folder fails it. A file that was already there and has not
been modified since the job began records the check as `unchanged` and settles
the job as delivered, unchecked, never done. The check reports the modification
it observed, not who made it. A required check that could not run fails the
job. Reads display each job's saved state. A confirmed missing path fails a
required file or grep check.

`OwnLineDoor` admits `agent:"self"` with the brief as an arriving message
on the Chat surface. The line carries the commissioning limits and owns its
own-work session. `AgentJobs` accepts `instructions`, `as`, `provider`,
`model`, `effort`, `from` and `result` only for `agent:"self"`; another agent
refuses them. That line accepts `done:{file}` or `done:{grep,in}` and refuses
`where`, `reach` and command checks. Several can run side by side.

A line is shaped at birth (`AgentJobs+Shape.swift`), and each shape is kept on
the job, so a line continued after a restart keeps it:

- `as` names a saved helper (`bot.list` name or id). The line is that helper
  doing this job: a helper with a pinned model thinks with that provider,
  model, Think level and Fast; one that follows Chat routes as Chat does. It
  still runs the agent's whole turn (memory, door, senses) in a fresh
  conversation of its own, not the standing helper's loop, and several lines as
  one helper can run at once. Each of the line's turns reads the helper's
  current definition by the saved id: its standing words stand in place of the
  agent's persona, and the turn is that helper at work (`Turn.workingHelper`),
  so its notebook comes to mind once and `bot.learn` keeps a note in it. A
  helper deleted since the commission leaves the line its standing words as
  they were at the commission, with no helper at work. The job records the
  helper (`as` in `agent.read`, its name in the report's evidence, in the jobs
  list and in the return). An unknown or deleted helper is refused before
  anything starts; `as` with `instructions`, or with a model of its own, is
  refused as conflicting.
- `model` and `effort` pin the line's mind without a helper. With no
  `provider`, the line thinks on the one connected provider whose model list
  offers that model (`botModelChoices`, `botModelRefusal`); none, or more than
  one, is refused naming the providers that offer it, and `provider` then says
  which. The pin is checked by the same checks that pin a helper's model
  (`botModelRefusal`, `botChoiceRejection`); a pin without `model` and `effort`
  is refused.
- `from:"here"` bears the line knowing the conversation it was commissioned
  from. Only a conversation the session index holds may pass it, never the mind
  stream, and a turn another agent's words reach is refused. The commission
  records that conversation, its last visible message and the messages before
  it still waiting to be consumed (`SessionHistoryReader.admittedPrefix`). Each
  of the line's turns decodes that conversation only through that message,
  leaves out the messages that were not visible then, and puts the rest before
  its own history, fitted as any history is. A failure reading it is that
  conversation's: the turn fails naming it, and repair is owed on its
  transcript, not the line's. The line's peer steering is the commission's, as
  for every line.
- `result` is a JSON schema of type object or array for the answer; any other
  is refused. A read of the job shows it as `answer_shape`. Each of the line's turns ends its instructions with one sentence
  asking it to end its answer with one JSON value of that schema, added at
  context assembly, so it is in neither the line's transcript nor what it hears.
  Settlement parses only the last complete JSON object or array in the report,
  with nothing but whitespace after it, and validates it with
  `JSONValue.schemaProblem`. A valid value of at most 16,000 serialized
  characters is kept beside the text and read back as `value` by `agent.read`
  and `await_jobs`; an empty or missing value, the first problem the validator
  names, or a value too large to keep inline (the report holds it) is read back
  as `value_error`.
The report stays as it was; nothing retries. A line's return is the agent's
own speech with its recorded authorship and sources, and it carries the line's
conclusion: its valid `value` when one was asked for and it serializes within
600 characters, otherwise the last 600 characters of its whole report (and,
when a value was asked for and did not validate, only that it did not), with
the `agent.read` call that reads it whole. A return already recorded under its
identity is offered again exactly as it was recorded. An external job's
report retains the contact's authorship. The commissioning conversation
receives the return through its recorded route. When the session index records
that conversation as a helper's own, the return comes home to the agent's own
thoughts, as a return commissioned from them does, naming the helper that gave
the work; it settles there. A helper that wants the answer itself waits inline
with `await_jobs`. A restart that interrupts the
line's turn leaves the job open, and launch continues it in its own conversation.
`agent.read {job}` on a line also carries its `turn`, the latest turn admitted
in its conversation between the line's start and its end (now while it is open),
and `spent`: `elapsed_seconds` from start to end, and from the same recorded
model calls `trace.usage` totals for that conversation in that span
`model_calls` (recorded calls, retried attempts included; not model rounds),
`input_tokens`, `output_tokens` and `cached_input_tokens` (cache reads), with a
`trace.usage` `read_with` for the turn. An `await_jobs` read carries none of
them. Absent means
unknown, never zero: an ended line with no recorded end carries none of them, a
count not recorded on every call or read from an incomplete record is absent,
and a turn untrusted steering reaches, before or after the read, gets none of
them (`AgentJobs+Spend.swift`). `agent.jobs` rows do not carry them.
Only current-life work may
resume under the [restore law](canonical_data_paths.md#restore-law).

`agent.read {await_jobs:[ids]}` is how a turn waits for its lines without
sleeping. It names only the agent's own lines that the turn's conversation
started, never the turn's own line; another agent's job, a line from another
conversation, or `job`, a contact selector or a listing filter beside it is
refused before anything waits. The wait registers on each line's live run in
`AgentJobFlights`, then rereads the lines: one already ended returns at once.
Otherwise the read returns when a run lands with its line ended, the rest
under `working` with `await_with`. Each ended line carries its answer and
evidence (`job`, `state`, `as`, `detail`, `report`, `value`, `value_error`,
`check`, `deliverables`, `read_with`, `continue_with`); its brief, instructions
and the rest of its commission stay behind `agent.read`. Answers are added
whole while the whole serialized result stays within 7,000 characters, under
the transcript's 8,000; an answer that does not fit is named only by `job`,
`state` and `read_with`, is not noted, and its return still comes. A run that lands
without ending its line leaves the wait on the others and is reported under
`unavailable`. Stop ends the wait with nothing left registered and leaves the
lines running. An own line's commission receipt and an open line's read carry
`await_with`.

A line's return wakes the conversation when the line ends, unless the agent
already read it whole with `await_with` in an unsteered turn of that
conversation; a duplicate can still arrive. The read itself notes, on the
`Turn` (`AgentJobs.ReadWhole`, keyed by the call that ran it), each line it
returned under `ended` with its report whole; a read inside a script or batch
is noted under that outer call. Nothing else marks a line: result text is never
taken as evidence. When `persistToolReceipt` keeps that call's result, the
noted lines are marked received in that conversation (`receivedIn`) only if
the call succeeded, its transcript row and the turn's checkpoint were both
written, the saved result is whole (within the transcript's 8,000-character
limit), and the turn carries no peer steering. Otherwise nothing is marked:
after Stop, a failed read, a quit, a trimmed result or a steered turn, the
return arrives as it would without the wait. The line's `returned` happening is
still posted. When it is gathered for a turn or a thought, or reaches the head
of the conversation's line in a batch made only of received lines, it is
accepted with that conversation as its evidence, as a delivered return is, and
its owed repair settles the same way; no turn or thought opens. A batch with
anything else in it, passive delivery receipts included, a return already
running a turn or steered into the turn in progress, and any return whose
record could not be read or settled is delivered as before.

## Connecting by name

`AgentHostDirectory` reads known hosts and their aliases.
`AgentHostConnection` prepares a concrete host proposal, records the accepted
binding and verifies or removes its owned configuration. `AgentRecipeStore`
owns the connection recipe and checks that a new version can be read before
writing the edit or its backup. `agent.connect` selects a name, a supplied endpoint
or a declared desktop route through `ToolDispatcher`. Use the exact saved
`peer:<id>` when names are ambiguous or a contact is being disconnected
(`disconnect:true`). An `ability` ID on a saved contact selects a connecting
part; `ability:false` selects its built-in route. See [Grok Bot](grok-bot-connection.md)
for that contact's protected routine setup.

If Dot's disconnect leaves configuration cleanup pending, finish the disconnect
before connecting again. Reconnect cannot recreate that contact's messaging key.

`agent.verify` performs the route's explicit checks without sending a
message. `AgentPeerStore` records observed inbound and outbound proof
separately. A configuration check describes setup, and a returned answer
supplies reply evidence.

### Honest states

`AgentConversationSession` keeps the send, returned receipt and reply under
their retained identities. A wait can end while the same exchange remains
open. A checked conversation read can report `execution: executed` and
`effect: none`. `AgentContactRoutes` reports `retrieval_result_class`,
`execution_result_class` and `execution_terminal` separately. Retrieval can
succeed for a task whose execution failed or was cancelled. A saved bridge
tool result can be retrieved after dispatch returns while the execution
outcome remains open.
If a route lacks terminal evidence after dispatch, reopen the retained exchange
using the original IDs. Restart reconciliation reads the saved handle or
reports its cause without repeating an uncertain send.
Restart recovery keeps contact queues pending while the saved contact list is
missing and rechecks when the file returns. A validated list can confirm a
contact's removal. Skipped reply reads leave their repair open. A contact
return settles its repair only after the recorded happening matches the
return's kind, contact, subject, peer sources and elevated authority; a
mismatch stays owed. Where the recorded return went is the record's own fact:
a conversation that has since moved to another chat does not reopen it. If settlement fails, a delivered held answer
stays available for repair before archival.

`AgentConversationSession` distinguishes a stop still `stopping`, a reply
`stopped`, a wait `released` while the answer can still arrive, and
`cannot_stop`. The contact thread labels a refused stop **Cannot stop** while
the reply remains in progress. `AgentACPConnections` holds an ACP connection under its
real session from the moment that session opens, before the prompt is sent, so
a stop in the conversation's first turn reaches it; a session already held by
another connection is refused there. A stop that acts reports `status: ok` with
`effects: occurred`.
An empty stop reports `no_change`. The prior send's evidence stays under
`last_send_`; a read with `details` reports `status: read` and keeps that
send's status, exit code and detail under the same prefix. On a contact's conversation `limit` is how many recent messages come back (default 8).

`AgentConversationContinuation` reconciles retained answers and uses
`OneClock` for the next due read where the route needs one. The clock's
offer is accepted once the conversation's saved rows read back, since their
next read time is the reply reader's own durable record; every tick reads
those rows, launch included. It delivers against the original asking scope. `AgentContactHealth` distinguishes a
confirmed no-send from an unresolved possible delivery. Use the failing
route's remedy when evidence remains unavailable.

### Identity and authority

`AgentBridgePrincipal` verifies a saved contact's credentials.
`PeerTrust` reads the user's current contact grant. Peer-authored arrivals
carry agent provenance into the shared engine, and `PeerTurnEffectPolicy`
checks peer-steered effects. An authenticated contact enabled in Trust →
Connected agents can carry the user's authority under current Trust and
domain gates. For the difference between **Just this** and **For this task**,
see [authority at the door](ONE_DOOR.md#authority-and-receipts).
`AgentJobs` carries an untrusted report's author into the receiving Ask
when its report, note or job-folder check is read. An own-line report carries
its recorded sources.

## Remote interoperability

`AgentContactRoutes` authenticates and routes local contacts.
`NativeAgentMCPWire` exposes the contact conversation methods, including
`agent_message`, `agent_reply` and `agent_desk`.
`AgentContactA2AEndpoint` serves A2A tasks for admitted contacts on A2A routes.
`ListTasks` includes the authenticated contact's retained tasks across app
restarts and shows current progress for active tasks. An unfinished task from
before a backup restore appears as canceled, as it does in `GetTask`. The
retained receipt index selects metadata for the authenticated contact and
loads full receipts for the requested page. Page tokens are scoped to the
authenticated contact and the request filters.
Both A2A HTTP bindings cap the received body at 4 MiB. REST also applies that
limit to the synthesized request envelope, including path and query parameters.
Inline base64 file bytes share the request budget with the envelope and the other parts.
A verified request's session and request identities select retained results
for that caller. These contact routes share the agent's turn admission and
preserve peer authorship. See the [threat model](threat-model.md#trust-boundaries)
for operator and contact credential boundaries.

`AgentContactRoutes` serves `POST /agent/mcp` with the scoped contact bearer
in `Authorization`, `Accept: application/json, text/event-stream` and
`Content-Type: application/json`. It rejects missing contact authority with
HTTP 401, a foreign `Origin` with 403, other methods with 405, missing Accept
types with 406, and missing or non-JSON Content-Type with 415. If supplied,
`Origin` must match `http://127.0.0.1:<port>`. An optional
`MCP-Protocol-Version` outside `2025-11-25`, `2025-06-18` and `2025-03-26`
returns 400. `NativeAgentMCPWire` accepts one JSON-RPC 2.0 object up to
100,000 bytes. Requests need an ID. Its protocol errors include `-32700`
for an unreadable or oversized request, `-32600` for an invalid envelope,
`-32601` for an unsupported method and `-32602` for invalid parameters.

### Other agents connecting to the agent

`ClaudeBridgeRuntime` publishes local discovery. A connected client uses
its contact credential, opens or names a conversation and keeps the returned
session and request IDs. `NativeAgentLink` ships as `Contents/MacOS/nativeagent-link`
in the installed app. Use the generated connection environment with these forms.

```text
nativeagent-link message <text> [--session id] [--request id] [--contact id]
nativeagent-link reply --session id --request id [--offset n] [--artifact id] [--contact id]
nativeagent-link mcp
nativeagent-link contacts
```

The CLI `message` generates an omitted request ID and waits up to 25 seconds
before returning an enqueue acknowledgment for work still pending.
`NativeAgentMCPWire` requires the MCP `agent_message` caller to supply a
canonical UUID `request_id`. The optional `as` name is part of replay identity
and takes effect only on a newly admitted request. Messages held for a name
the caller has just taken become eligible on the next valid call. Use
`agent_reply` to recover older named requests by their original IDs. `mcp` relays
newline-delimited JSON-RPC over stdio. If the credential is revoked, `contacts` opens the installed app's
Connections page. When the existing connection can be repaired, recover the
original request using both returned IDs.

#### The table

`AgentContactRoutes` admits `agent_desk {piece:"table"}` for a saved contact
with a table-capable door (`canReadTable`). The wider Desk reading requires
`AgentPeerContact.atTable`, derived from the user's `readsDesk` lever or
Trust. A piece read is scoped to a piece laid on an open item. The read
checks the current grant before returning its words and records the
contact's last act.

To change the standing board, the contact must be trusted. Its `do` can be
`put`, `cross` or `remove`. `AgentPeerStore` checks the contact under its
write lock. `ToolDispatcher` signs marks with the contact's stable
identity, restricts edits and removal to its own elements, and allows a
trusted contact to cross an element placed by another hand. A cross on an
item card marks the card without closing the item. The contact can undo
only its own cross on an item card. A committed edit returns its board version
even if contact bookkeeping fails. The bookkeeping failure is recorded as repair
owed. [Desk](DESK.md) owns the board and item meanings.
