# Agent conversations

This answers how the agent connects to another agent, binds sends and replies
to an exchange, and brings a commissioned job back into the conversation.

When the agent entrusts work to another, the original commission remains theirs until they records what they makes of its exact return, or deliberately releases it. Every material change in what is known about that commission reaches their through the same record.

Whenever the agent looks at work, every responsibility they can presently see is read once from its owners, in the scope of this conversation, with who holds the next move, what changed since they saw it, and the evidence and uncertainty that make each claim true.

## Ongoing work

`app {page:"home", item:"desk"}` opens Ongoing work. It puts unjudged returns, decision
requests and risks first. The Desk and its sequencing, jobs including the
agent's own lines, and held exchanges keep their distinct identities. On an
explicit look, permitted local session lists and dated worklog reports add
evidence. An active job can point to its worker's exact session. Activity
alone proves neither ownership nor success. Each capped section with further
rows offers a scoped `app` call. It keeps the remaining identities in order
while seen marks change. Following it checks those owners again in the same
audience. Moved or missing rows are reported as gaps. Reopen Desk for a fresh
ordering or after a restart. Reading a page never judges or releases a return.
The room names the evidence it could not examine.
Each fixed catalog read checks the originating turn's scope. The room
applies the existing Trust check to the sources of the session and worklog
rows it shows. A catalog's rows cannot block another read in the same look.
Discarded diagnostics and pagination tokens contribute no peer text to the room.

The opening glance reserves space for a new or changed return, a decision
and a risk. It counts unchanged returns still awaiting judgment in this
scope without repeating their briefs. Opening Ongoing work shows individual
returns and their exact reads. A queued job starting counts as a change.
Ongoing work reports Desk items there. The rest of the glance skips Desk comparisons,
including old marks for items that have since closed. Opening Home still
compares its full set of marks. A verified peer gets only directly linked
work in its conversation. A restricted reading has its own seen marks.
Only rows delivered to the model can
advance the work marks. Home's Working rows use the same job facts,
including the words of the current continuation.

Delivery records that evidence reached the conversation. A return stays
**not yet judged** while the agent checks it. The act that decides what
happens next records the judgment against that exact ending.

- For the same commission, pass `continue` with the prior job ID on
  `agent.job`, `codex.queue` or `claude.send`. A follow-up to another
  agent requires the same contact and any supplied session must match.
  When the prior job has a Codex turn ID, `codex.queue` checks that it is
  still the latest turn before dispatch. A changed or missing head refuses
  the follow-up and leaves the prior ending unjudged.
  A confirmed follow-up records the prior ending as continued.
  Acceptance closes that ending. Omit `continue` on a separately requested
  new message to the same session.
- Closing the linked Desk item releases the return, including when
  the agent closes a MY QUEUE step with `queue.done` or `queue.drop`.
  Handing the decision to the user there records the handoff. These acts
  require a single eligible return already ended on that exact Desk handle.
- `agent.cancel {job}` releases an unjudged ending. To accept it, pass
  the exact `ending` from an eligible live return or `agent.read` to `agent.accept`.

A judgment keeps its evidence with the job and leaves return delivery alone.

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
`ContactThread` owns the transcript bytes. ACP reads JSON lines up to 16 MiB
and collects up to 16 MiB of reply text across chunks. A longer answer reports
`reply_truncated`. For a complete saved answer, `reply_location` opens the
transcript message through `agent.read` with `history_exchange`. Each read
returns up to 256 KiB of text. Follow `next_call` with its UTF-8 byte `offset`
until the last page. Every page carries the message's attribution.
`AgentConversationContinuation` brings a returned answer to the asking
conversation, with recorded origin and steering on the admitted `Turn`.
The [experience record](EXPERIENCE.md) owns what happened and what remains
owed. The Face reads contact and transcript projections. Elsewhere follows
the [shared timeline's bounds and disclosure](EXPERIENCE.md#reading-the-agents-own-record).

## Agent-facing actions

Use the model's [one door](ONE_DOOR.md). `AppActions` publishes the contact
actions and `ToolDispatcher` routes them.

The turn's saved-contact glance shows each contact's name, disambiguates shared
names, and keeps its Trust and Table grants visible. It gives full rows for the
sender and contacts named in the message, displayed waking or due Desk work,
or selected resident-work evidence in the context packet. Contacts with
unavailable routes, delivery limits or current health problems also get full
rows. The Agents page offers `app {action:"agent.contacts", args:{details:true}}`
to read roster details in one action, including the last recorded Table
activity where available. A match on a linked door selects its primary contact.
The exchange summary, retained reply count and last answer date come from the
same merged thread. A past answer cannot establish current route availability.
The glance uses the same recipe snapshot for
roster validation, presence and check-in information. It still reads
credential availability and current health each time. Sends use the normal
route and authority checks.

A single-conversation contact shows `supports_new_conversation:false` in both
contact lists. A request for a separate thread is refused before sending. The
agent decides whether to continue the existing thread. Send receipts use the
admitted route to describe whether a reply can arrive inline. They do not need a
second roster read after the send.

| Action | Use |
|---|---|
| `agent.contacts` | `ToolDispatcher` reads saved contacts and reuses observations. `details:true` expands the reading with connection evidence and saved Table activity. When the user asks to find agents, `discover:true` refreshes discovery. `discover:"<name>"` checks saved matches first and discovers on a miss. `AgentDiscoverySession` can return a `recipe_draft` for an unrecognized host. |
| `agent.connect` | Connect or disconnect a named host or exact peer. See [Connecting by name](#connecting-by-name). |
| `agent.message` | Send `agent` and `text`, with a conversation label where supported. `wait_seconds` accepts 0–120 for a live lane; omitted, the contact's record sets it (see [The default wait](#the-default-wait)). `expects_reply:false` never waits for a reply. Async routes return their retained receipt. |
| `agent.read` | Read an existing exchange, exact reply or job. `exchange` reads one send for its whole life (see [Held sends](#held-sends)). `await_jobs` waits for the agent's own lines (see [Jobs](#jobs)). List tasks with filters in a separate read on an A2A contact. |
| `agent.accept` | Accept the exact current `ending` of an unjudged job. The receipt says status `recorded`, judgment `accepted`: the judgment is settled, not in progress. |
| `agent.cancel` | Release an unjudged ending or stop the named live job or contact work through its route. `exchange` withdraws one held send, however old, and `clear_queue:true` also withdraws queued follow-ups. |
| `agent.reply` | A contact's connecting ability answers in that contact's conversation. Without `exchange` it answers the one send to that contact still awaiting an answer (one that expected a reply, is not waiting on approval, and whose held record is neither answered nor withdrawn); when several are, it names them and lands nothing. `done:false` supplies progress. |
| `agent.jobs` | Read retained jobs and reply deliveries, newest first in each list. |
| `agent.repair_jobs` | Recover readable retained jobs, preserve the original job file and report records set aside. |

`agent.jobs` advances both lists with `next_offset`. Stop at `jobs_has_more:false`
for jobs or `deliveries_has_more:false` for deliveries. `jobs_total` and `jobs_open`
cover filtered jobs. `count` and `matched_count` refer to deliveries.

A contact wait takes `wait_seconds` from 1 to 300 and accepts the contact,
locator, `exchange` and details fields. Use a separate read for history or task filters.

### Held sends

A held note can be delivered without soliciting an answer. Only a matching,
open question for that contact and exchange can supply `reply_to`. Each send
keeps its own intent when the conversation moves on. A missing record for
an explicit question requires repair. Delivery remains pending until there is
evidence for that send, withdrawal, source retirement or a terminal outcome.

`HeldSends` keeps one record per held question (`agents/held/<send>.jsonl`): the
contact, the asking conversation and the send's own words, short and redacted.
Only its answer or the agent's withdrawal ends it; nothing expires by time, and
leaving the conversation's 32 retained exchanges changes nothing. An exact
`agent.read {agent, exchange}` reads the held record together with any retained
exchange. Both this read and explicit Ongoing work can confirm delivery from
the exact send's saved acceptance on its owning contact and conversation,
even outside the retained window. That receipt establishes reach only.
It supplies neither a read receipt nor a delivery time. The held record gives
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
makes: the held send's own conversation, on its saved route; a named
conversation that does not hold it is refused. The agent lets go of their own
send from any of their conversations; a send the user made is let go only in
its original chat. A withdrawn send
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

An unanswered held question comes back once for a decision. At launch, wake,
the next read or send to that contact, or the end of a job with that contact,
the app checks for an hour of silence or an original caller known to have
exited. At eight days the wait leaves the risk list and stops generating
silence notices. The exchange stays open under others in Ongoing work.
A disappearing contact or dropped conversation also brings the
question back when its open obligation is reconciled. These checks use
existing events. There is no timed wake or resend. The notice gives the
age, evidence of delivery or uncertainty, the same permitted question excerpt
as the exact read, and the calls to read or release that exchange. An answer
or withdrawal makes an undelivered silence notice obsolete. A later answer
has its own return even if the agent already considered the silence.

A new send from another chat can make a proposed continuation stale
(`conversation_advanced`). A report from the verified conversation of the
calling agent back to its own pull inbox still enters the ordinary queue or
held delivery path. A return turn's final answer already goes directly to
that inbox by delivery ID. Held reports go in send order on the caller's next
eligible check-in. While a response is being written, another check-in
cannot take later reports from that conversation.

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
A saved local exchange or queue entry establishes acceptance. A contact
room resend replaces the original held queue item in the same write that
admits the new exchange or queue entry, recording the original item on the
replacement. A refusal before local admission leaves the held item eligible.
If a resend is unconfirmed after local admission, the window can carry the
replacement's redacted `message_facts`. Recipient-side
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
send-time facts as they were. On an exact turn or receipt read the join can
follow the observed message IDs across turns up to the read's time boundary.
An ACP peer refusal settles the send as `failed` with
`sent: true` and `completed: false`, and retains any text from the peer.
An A2A reply or completed task carrying a typed provider failure keeps peer
text as evidence and records no successful round trip.

### Outgoing files

`AgentMessageFiles` admits `files:[{path}]` on saved A2A routes without an
ability override. `ToolDispatcher` reads the checked attachment bytes and
allows up to four regular files totaling 8 MiB. The A2A adapter sends inline
file parts. Missing, unreadable or refused attachments can block the whole
send before text leaves. The other contact send adapters accept text.

## Codex sessions

The standard Codex contact includes local sessions. Discovery and Connect
use the same host recipe and program selection. The installed command line
takes precedence. On a Mac without a standalone command, NativeAgent can use
the signed Codex client inside the registered Desktop app. The return route
is the existing NativeAgent MCP entry. Restart Codex when prompted to load it.
The contact shows its actions in `agent.contacts` and their use in `details:true`.

Messages, jobs and session actions check the selected installation at launch.
An updated OpenAI-signed Codex client can replace the previous program on
the same approved contact. The contact ID, credentials and Trust grants stay
in place. An unverified replacement requires review and reconnect. The
normal command and job paths share a checked working folder. Continuing an
older command chat from NativeAgent's former private bridge folder uses
the new checked folder, leaving private data outside the job.

The Agents page uses the approved local Codex contact and its app-server.
Choose a peer ID from `agent.contacts` when there is more than one. These
actions need a trusted turn and a Codex release with the relevant APIs.
They do not start a daemon, scan logs, watch unrelated conversations or
automatically continue work.

The first `codex.sessions` or `codex.read` in a dispatching turn opens its
read connection. Each call checks the contact and installation again and
queries Codex for the requested history. While the approved peer, executable
and launch environment match, later reads skip process startup,
initialization and teardown. A change of source releases the old connection.
If the connection fails, that read reports the failure without retrying.
The next read opens a new connection. Queueing, watching a send, withdrawal
and interruption use separate connections. [Turn settlement](ANATOMY_OF_A_TURN.md#1-a-surface-admits-the-turn)
closes the reader.

An existing live MCP conversation can also receive an `agent.message` addressed
to that conversation on its next contact call. A reply must carry the exact
`reply_to` from the held question. That exchange is separate from a queued
Desktop message, which only its own Codex client can run.

On an `agent_message` in the relay caller's own MCP conversation, a saved Codex
host without an ability override can report a canonical UUID in
`params._meta.threadId`. The contact line names it `reported_codex_thread` and
distinguishes a reply to this call from a separate request to continue work.
This is the caller's claim on one message. It cannot bind a conversation, select
a thread, grant permission, change the replay key or trigger a send. Different
threads can use one relay. A missing, malformed or inapplicable claim contributes
nothing. Check the intended thread with `codex.read` before a requested continuation.

- `codex.sessions {agent?,search?,archived?,limit?,cursor?}` lists the
  current account's local sessions across projects, newest first. Archived
  sessions are a separate read. Use the full thread UUID, never a title.
  Pages default to 10 sessions and allow 25. Pass `next_cursor` as `cursor`.
- `codex.read {thread,agent?,archived?,client_id?,limit?,cursor?}` returns
  recent saved user text and final answers, newest first. Pages default to
  three turns and allow ten. Clipped text is marked. A saved status cannot
  establish whether another Desktop window is working.
  For the commissioning conversation, `nativeagent_watches` on a saved turn
  lists open sends to that contact and thread matched by recorded turn ID
  or, before a match is recorded, by the exact client ID. Each has a scoped
  `agent.read` call. An interrupted turn without an end time still has an
  unconfirmed stop. Watches describe local work only. A completed turn
  with no integer ending time carries `completion: "unconfirmed"`. With an
  ending time, a unique exact client match in the owner’s read can wake
  the same active watch under its approved installation for a fresh summary.
  The watch alone verifies and settles the answer. The view never writes a job.
  With `client_id`, the read checks up to four pages for the exact turn.
  If it has no saved match or confirmed queue entry, the result remains
  unconfirmed, reports `checked_turns`, and includes an exact `next_call`
  when older pages remain.
- `agent.job {agent:"Codex",brief}` starts a new chat. Add `codex_thread`
  for one more turn in an existing chat. Each job has its own ID, approval
  envelope, return and cancellation. Without `where`, continuation checks the
  thread's folder and defaults to read-only. When the default workspace
  is inside the app's private data, Codex jobs without a specified folder
  launch from `~/Library/Application Support/NativeAgent Jobs/Codex`.
  This folder goes through the same checks as any other. Pending input or an unfinished
  turn can prevent opening it. Acceptance only registers a job. Use
  `agent.read {job}` for its `codex_thread`, `codex_turn` and report,
  and `agent.cancel {job}` to stop the job.
- `codex.queue {thread,text,agent?,pickup_by?}` leaves one message for the thread's
  own client to run with that client's permissions. A queue receipt confirms
  storage. The [live session job](#live-session-jobs) already exists at
  dispatch. Notifications on the shared local app-server or changes to
  the saved session file prompt an exact `client_id` lookup. The first
  lookup runs immediately. Further file writes share a bounded 120 ms window
  starting at the first write. A write during a read still schedules an observation.
  Live approval and completion events bypass that window.
  The watch follows older pages as far as the
  preceding observation when needed. Once it matches a running turn, an
  unchanged head needs only that turn's identity, status and ending time.
  An unconfirmed interruption stays under observation. A completed turn
  supplies any final answer. Outside the shared server a saved chat
  may need opening before its client runs the message. With no watchable
  file, the receipt gives `return_watch: "unavailable"` and the job returns
  the unknown outcome immediately. Use `read_with` to check that client ID.
  Never resend on uncertainty.

  The job saves the queue receipt. Until a turn matches, Work, job reads,
  the jobs list and Desk distinguish `queued` from movement. Without a
  confirmed receipt or match, pickup is `unconfirmed`. A saved interruption
  without an ending time is `stop_unconfirmed`. All three keep the job open.

  For a time-sensitive send in the commissioning conversation, `pickup_by`
  takes a future ISO 8601 timestamp with zone. The delegation scheduler
  requests one check at that deadline. Only the same pending queue entry
  can offer a notice, with elapsed wait, check time and the thread locator.
  The app keeps watching. The notice needs no repeat read. An unconfirmed
  check stays unconfirmed. A queue that cannot be read at the deadline ends the watch
  and reports it as lost, never as unconfirmed. Pickup, withdrawal and closure supersede the notice.
  The deadline neither starts a session nor sends another message. Without
  a deadline the queue receipt still explains when opening a thread may help.
- `codex.stop {thread,client_id,agent?}` withdraws matching pending input.
  With `turn` in place of `client_id` it can request interruption only if
  the running local Codex server owns that exact active turn. Only
  `stopped:true` confirms interruption on readback of that turn with
  `completedAt`. An unconfirmed request leaves the watch open.
  A separate Desktop process may
  be unreachable. Both queue and stop require Full Mac and an
  elevation-enabled contact. Confirmed withdrawal ends the matching watch.
  Neither action can take over a thread run by `agent.job`.

## Claude Code sessions

The Agents page uses the approved Claude Code contact that serves
`agent.job`. `claude.sessions` and `claude.read` share the Codex session
reads' trusted-turn and file-access checks. `claude.send` shares
`codex.queue`'s Full Mac, writable-turn and contact elevation checks.
The receiving session applies its own permissions.

When Claude Code is connected, on the Connect card or under Full Mac without
one, NativeAgent sets `crossSessionInbound` to `"accept"` in the settings file the card names
(`~/.claude/settings.json` by default). This lets every Claude Code session on
this Mac accept messages from other sessions, including across permission modes. If
NativeAgent changed the setting and it still has the value NativeAgent wrote,
disconnecting restores the previous value or removes the setting if it was
absent. If the setting cannot be saved, the connection still works for
messaging and reads, and the connect result reports the problem.

- `claude.sessions {search?,archived?,limit?,cursor?}` lists live sessions
  and joins the saved desktop index for titles, activity and `needs_action`.
  Saved sessions without a live process show `not loaded`. Only live rows
  have `reachable:true`. A live session waiting for input counts as busy.
  Live sessions come first. Each group is sorted by newest activity, using
  the start time for live sessions without index activity. Search matches
  title, name, folder and session ID.
  Pages default to 10 sessions and allow 25. Pass `next_cursor` as `cursor`
  with the same search and archive filters. A partial result counts skipped
  live rows, skipped index files and unavailable index folders. An index
  file whose `cliSessionId` is null names no current CLI session. An omitted
  ID also names no current session when the desktop `sessionId` matches the
  `local_<UUID>` filename stem, the folder is absolute and the archive flag
  is Boolean. Neither case counts as a skipped file. Other missing or invalid
  required fields on candidate sessions still make the list partial. Prior
  IDs never establish a current destination. The reader decodes the fields
  it needs directly, replacing the complete object tree for each file. When live
  discovery is incomplete, an unmatched saved session has unknown reachability.
- `claude.read {session,limit?,cursor?,after?}` reads a bounded transcript
  window, with user and assistant text in chronological order. Pages default
  to six messages and allow ten. Clipped text is marked. `after` takes a
  transcript row UUID, a message ID from a relay send, or `start` for a
  transcript that was empty before the send. `answered:true` records a
  finished assistant turn after the marker. It does not establish which
  prompt the assistant answered. If the marker is outside the checked
  window, `after_found:false` and `answered:null` report that uncertainty.
  A message ID from a relay is checked against the matching tool call and
  result. Unreadable relay evidence makes the read partial.
- `claude.send {session,text}` uses a restricted headless Claude Code relay
  to send to the inbox tied to the requested live session ID. NativeAgent
  rechecks the contact grant and the inbox before authorizing the exact
  tool call. The receipt carries `delivery`, the tool's `msg_id` when
  available, and the transcript boundary `after`. A verified tool result
  supplies delivery evidence. A `held` message expires unless accepted. The
  receipt explains the permission mode mismatch and points to reconnecting
  Claude Code in Agents to enable cross-session acceptance. A receiving
  session can refuse a message under its own permissions. Check an unconfirmed
  send with the original locator. The [live session job](#live-session-jobs)
  is saved before the relay runs. Transcript file events locate the
  incoming message by `msg_id` or, when absent, the unique relay name and
  exact body. A held message must be accepted first. The job takes the first
  assistant `end_turn` after that message. A new prompt, interruption,
  unreadable row or replaced transcript ends observation without attributing
  a later answer. The initial verified `relay_delivery` stays on the job.
  It records what the relay reported at send time, including an initial hold.
  A later observation failure does not erase that evidence. The receipt's
  `read_with` uses the pre-send boundary.
  The session can also answer through
  `agent_message` on its NativeAgent connection.

Jobs and session actions check the installed Claude Code program at launch.
An updated Anthropic-signed Claude Code program can replace the previous one
on the same approved contact, as an OpenAI-signed Codex client can. The
contact ID, credentials and Trust grants stay in place. An unverified
replacement requires review and reconnect.

Open an unloaded session in Claude Code before sending to it. These actions
address existing sessions.

### Live session jobs

The receiving session's turn does the work. Before dispatch the job saves
the contact, session, message identity, commissioning conversation and
redacted brief. A definite refusal before delivery withdraws the unused
job. Unconfirmed dispatch is an unknown outcome with a durable return,
including when an ordinary job fails while starting. Nothing repeats it.

The receipt names the job. The ending comes back once with the exact
session locator, job ID and up to 2,600 characters of the redacted answer
as `untrusted_remote_data`. A complete, unjudged live answer returned
directly to the commissioning conversation carries its exact `ending`
outside the peer text when the return fits and no check, worktree or
deliverables require inspection. Acceptance remains a separate judgment.
An unsteered brief returning directly to its
conversation contributes up to 800 characters, keeping both ends of a long
request. Helper returns and steered commissions keep the locator without
quoting the request. `agent.read {job}` reads the saved brief and report,
including a longer redacted answer saved separately. The return distinguishes
an answer, completion without a final answer, interruption and lost sight.
Claude reads the committed rows for the same assistant message together
because a thinking block can precede the text of the ending.

An observed wait for input or approval returns through the same job in
`needs_you`. Codex needs a matching client and turn plus a request or active
wait flag. Claude needs the incoming relay match and an outstanding question,
plan approval or waiting inbox with assistant activity. A resolved wait
becomes obsolete. The watch continues for the ending. This observation
never answers or authorizes a request. Each confirmation clears only the
return with that exact identity.

Up to 16 live sends can be open at once. `agent.cancel {job}` stops watching
and leaves the remote session alone. Quit releases the watch and leaves
an unfinished job open. Launch offers any owed return and checks the
original send without repeating the message.

- Claude Code jobs keep the transcript identity, offset and marker from
  before dispatch, the inbox identity and digests of the address and relay
  body. The same message match applies from that boundary even if the
  receiving process has exited.
- Codex jobs look for the saved `client_id` in the thread's turns, checking
  older pages when needed. An exact queue entry can still be waiting for
  its client. Once matched, a saved `interrupted` without an integer
  `completedAt` appears as unconfirmed in the job's working note. The same
  watch continues, including requests for a decision. A timestamped
  interruption or an interrupted `turn/completed` event for that exact
  thread and turn records a stop on observation. Silence never confirms it.

A confirmed ending returns with the available answer. A pending send or
running turn keeps its event watch when the source is still available.
If the evidence cannot establish an ending and observation cannot continue,
the job records a failed watch and says **sight was lost**. The remote
outcome remains unknown. This includes older Claude jobs without a saved
boundary. The return and ongoing work retain confirmed relay delivery or an
exact Codex turn match when available. Older jobs without a delivery record
make no inference from a message ID. After a matched Claude relay, compaction,
a turn-duration boundary or another prompt reports what ended observation
and whether intermediate assistant text appeared. Intermediate words are
neither quoted nor treated as a final answer.

## Jobs

Job reads and cancellations go through the conversation that handles the
contact. A call without a conversation or an explicit peer scope gets
`conversation_required` before any job is read or changed. `await_jobs`
requires the conversation that commissioned the lines.

`AgentJobs` accepts `agent.job {agent,brief,continue?,codex_thread?,instructions?,as?,provider?,model?,effort?,from?,result?,where?,reach?,done?,desk?}`.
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
live. One locked write checks those conditions, preserves the prior
judgment or records the continuation with the old report digest, sets the
line working, counts `continued`, saves the new words as `said`, starts it now,
narrows its file-access ceiling by the sender's, unions the sender's peer
sources and the replaced report's recorded sources into its peers, and clears
its ending, report, check, received mark, owed return and unregistered
deliverables; the replaced private report file is retired once that write
commits. The line's next turn runs in its own conversation with `said` as its
message, and a restart resumes it with `said`, never the original brief. Its
ending carries a new return identity: a return of an earlier ending is let go
as obsolete on the conversation and thought routes before delivery, a whole
read and return confirmation each apply only to their own ending, and
retention retires a job only when its ending is unchanged under the lock. The receipt is compact (`job`, status
`continued`, `state` `working`, `read_with`, `await_with`, `stop_with`), and
`continued` is an in-progress status as `accepted` is; `agent.job` and
`agent.read` name `continue_with` on an ended line that can continue.
`AgentJobStore` owns job state. When settlement owes a return, the store records
the obligation and the terminal state in one write. Launch offers current-life
owed returns to Attention, and the store clears each obligation after Attention
confirms the committed happening. When the store is full, retention retires
only a judged, released or restored ending whose return is neither owed nor still open in Attention. If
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
The job's return carries up to 2,600 characters of the redacted report as
`untrusted_remote_data` with the worker's provenance; the check verdict stays
the app's own. Use `agent.read` for the whole report, check result and retained deliverable,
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
  it still waiting to be consumed (`SessionHistoryReader.admittedPrefix`).
  The same pass that checks the rows records which messages were waiting.
  Each turn reuses checked rows with identical bytes through the saved
  boundary, checks UTF-8 across the file,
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
report retains the contact's authorship. A contact job and a live send
both include a `You asked` line only on a direct return to a non-helper
commissioning session with no peer sources or elevated inputs. The line
keeps up to 800 characters of the brief, eliding the middle of a longer
request. The commissioning conversation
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
under `working` with `await_with`. `wait_seconds` (1 to 300) beside it bounds
the wait: when it passes with no line ended, the read returns the lines still
working under `working` with `await_with`, and they keep running. Each ended line carries its answer and
evidence (`job`, `state`, `as`, `detail`, `report`, `value`, `value_error`,
`check`, `deliverables`, `read_with`). The brief, instructions and the rest of
the commission stay behind `agent.read`. The 7,000-character receipt reserves
the working and unavailable rows and each ending's `job`, `state` and
`read_with` before adding answers whole. An answer that does not fit stays
behind its pointer and its return still comes. If even the required rows
cannot fit, `receipt_too_large` requests smaller groups and records no
receipt of any answer. Spare room can carry `accept_with` with the exact
ending, an existing `judgment` or `continue_with`. A run that lands
without ending its line leaves the wait on the others and is reported under
`unavailable`. Stop ends the wait with nothing left registered and leaves the
lines running. The commissioning conversation gets `await_with` on an open
line and `continue_with` on a continuable ending. Read receipts only offer
acceptance to a caller who can judge the ending. Execution rechecks the
caller and the exact ending. Whole answers have priority over optional
judgment steps.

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

A direct bridge tool request records its origin once, after admission and
before dispatch. The verified session identifies the conversation when one
exists. A session named in the tool arguments cannot put an independent
call into that conversation. Standalone calls keep their steering, action
receipts and repairs without opening a chat or owing a chat reply. The
user's own eligible turns and private thoughts can see effect summaries.
For older calls with no recorded parent, only a matching standalone bridge
receipt proving a successful declared read or a refusal with no effects
can clear that missing link from the recent-life reading. Other missing
causes still hold the reading position.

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

`AgentConversationStore` saves the full conversation file atomically and keeps
the whole live view. Consecutive saves project changed rows and open messages.
A contact list change also rechecks eligibility. Delivery receipts follow new
acceptances and outstanding return repairs, including a failed publication.
Only the return's own evidence can close its repair. Launch, archived drops and
a gap since the last successfully projected revision reconcile the full set.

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
`PeerTrust` reads the user's current contact grant. A steering decision checks
the turn's current and carried sources and any required caller together.
Every steering source must be trusted, even when one of the caller's identities
is trusted. Each new decision reads the current grants again, including checks
on opposite sides of an asynchronous read. Peer-authored arrivals
carry agent provenance into the shared engine, and `PeerTurnEffectPolicy`
checks peer-steered effects. An authenticated contact enabled in Trust →
Connected agents can carry the user's authority under current Trust and
domain gates. For the difference between **Just this** and **For this task**,
see [authority at the door](ONE_DOOR.md#authority-and-receipts).
`AgentJobs` carries an untrusted report's author into the receiving Ask
when its report, note or job-folder check is read. An own-line report carries
its recorded sources.

A contact message keeps [who spoke](EXPERIENCE.md#who-spoke) across admission,
queueing and recovery. The relay records the door, protocol and any verified
conversation identity. A credential identifies only its own contact. Neither a
linked contact nor the original addressee supplies a missing author. An answer
uses its saved attribution or, when absent, the current receipt’s checked
respondent. Without either, the relay remains known and the speaker unknown.
The continuation keeps its `self` origin and peer steering. A delivery notice
belongs to the app.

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
