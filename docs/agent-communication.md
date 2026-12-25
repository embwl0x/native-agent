# Agent conversations

How the agent talks with other agents: who they are, what became of each message, and how work given away comes back.
The arguments of each action are in its own description ([one door](ONE_DOOR.md)); this page holds the laws and the owners.

- **Every agent is itself.** A contact brings its own identity and conversation; a credential speaks only for its own contact.
- **Entrusted work stays the agent's** until it records what it makes of that exact return, or lets it go. Every change in
  what is known about it reaches the agent through the same record.
- **What cannot be told is unknown.** An uncertain send is looked up by its original IDs, never sent again.

`AgentPeerStore` keeps the contacts, their routes and what was seen of them. `AgentConversationSession` runs a conversation
and `AgentConversationStore` keeps one row for each conversation and one for each exchange, with its reply locators, delivery
evidence and which replies were read, however many there are. `ContactThread` owns the transcript, and the words are there once:
an open exchange holds its own words. A settled exchange gives up its copy of a reply only when the complete body matches
byte for byte. A shortened reply or one changed by quoting stays with the exchange.
`FramedReply` records the body's UTF-8 range in `metadata.replyBody` alongside the framed text. The thread, search and
`agent.read` read that range once as `ReplyText`. On older rows the recorded origin and a complete matching header must
identify the framing. Doubtful lines stay. The model still gets the trust notice and lines imitating the bridge stay quoted.
What a contact is doing with an open message is shown from memory; its first sign of life is saved.
A contact's thread opens at its newest page, and the whole of it is read when someone goes further back.
`AgentConversationContinuation` brings an answer back to the conversation that asked, with its origin and steering on the
admitted `Turn`. [Session conversations](session-conversations.md) owns the kinds of session, and the
[experience record](EXPERIENCE.md) what happened and what is still owed.

Connectors lists each agent once; its row opens the one live thread (`page:home/agent/<id>`), in the window or the HUD. In
another room, a turn with an agent is one line of
[the agent's life](conversation-context-history.md#the-users-conversations-are-one-lineage).

## Ongoing work

`app {page:"home", item:"desk"}` is the one reading of everything the agent is responsible for: what waits on the user,
unjudged returns, other decisions, risks, the Desk and its sequencing, jobs with the agent's own lines, and held exchanges.
The opening and the page share the asks in [other sessions](#where-the-other-agents-stand). An explicit look adds
dated worklog reports and checks the underlying sessions again, for a turn with
file access that no untrusted source steers. Activity alone proves neither ownership nor success, and the page names what it
could not examine.

- Each section with more rows offers its next page, which keeps the order and checks the owners again. Reading never judges
  or releases a return, and only rows delivered to the model advance the seen marks.
- The turn's glance opens with what is moving now, commissions and the other agents' own sessions alike: who has it, what it is
  and since when, up to four and a count. A trusted agent's turn carries that line too. `agent.jobs {detail:"now"}` lists the same
  work right after what waits on the user.
- Home's four opening lines make room for the oldest user decision, a new or changed return, an agent decision and a risk.
  Unchanged returns still waiting for judgment are counted. A verified peer sees only the work linked to its conversation.
- The Desk shows one state per item, made of all its jobs: one that needs someone, then one moving, then one waiting to
  start, then an ending not judged. The needs-you list and the phone's badge count what the user has to decide or answer, here
  or in another agent's own app; a question the agent answers stays with the work.

For a shorter view, `agent.jobs {detail:"now"}` reads sessions, jobs and held exchanges together in a trusted conversation
with file access. In the user's chat the read shares the seen marks of Ongoing work and includes the Desk and user decisions.
With cross-conversation recall on, the read includes the latest verified user exchanges in other direct chats.
Telegram requires both the saved owner's private conversation and the verified sender. The opening message gives
the ask its ID and time. Further user messages received in the exchange appear as additions.
A trusted agent's conversation keeps separate marks. A changed session gives the request, asker, time, latest progress,
folder and way to read further when known. A title wins, then the words the request has apart from its neighbors. A job can show a question, report, deliverable or check. Unchanged rows
shrink unless they need attention. `agent` narrows the view to one contact or the agent's own lines. With Full Mac file access,
`project` takes a unique name or path from `Projects` and includes linked checkouts. The project view leaves out unlocated exchanges.
Follow `next_offset` as `offset` with the same filters. Gaps identify sources that could not be checked.

The oldest asks waiting on the user come first. A final question stays with the ask even when the process is idle.
An ending since the previous verified user message says only that. A later message gives no proof the user saw the ending.
An explicit final “waiting for” or “waiting on” names an outside wait. The agent can [link the ask to the Desk](DESK.md)
to record a wait, watch, completion or release. A Claude Code handoff with a known destination appears at both ends.
Pickup requires the corresponding incoming message and a reply. Program runs, helper sessions and child threads
are counted by origin and place after the user's asks.

A connected Antigravity CLI contact with Full Mac file access also contributes saved top-level summaries to this read.
The read opens the local summary database read-only, using active entries or the last one when none are active.
A preview is labeled. Neither the preview nor an idle status proves completion.

A return stays **not yet judged** until the act that decides what happens next, recorded against that exact ending:

- **Go on with it:** `continue` with the prior job's ID on `agent.job`, `codex.queue` or `claude.send`, to the same contact and
  session. A Codex continuation checks that the prior turn is still the latest one. The ending is closed only once the other
  side has accepted the follow-up; the receipt names it as `continues`. A new, separate message carries no
  `continue`.
- **Close the linked Desk item**, or hand the decision to the user there. That needs one eligible return, ended, on that exact
  item. A commission's `desk` must resolve to one item before dispatch. A bad link returns `desk_not_linked` on
  `agent.job` or a refusal from the live session action.
- **`agent.accept`** the exact `ending` with an optional `basis` naming the observation the agent relied on, or
  **`agent.release`** it without accepting. The act and any formal check stay separate from that stated basis.
  A judgment with no basis says “not recorded”. Stopping never judges.

## Agent-facing actions

`AppActions` publishes the contact actions and `ToolDispatcher` routes them. Beyond their own descriptions:

| Action | Rule |
|---|---|
| `agent.contacts` | Reads saved contacts and reuses the last discovery. `details:true` adds reach, saved Trust settings and reply health. Add `discover:"peer:<id>"` for the connections and last exchange. A name checks saved matches first and an unrecognized host can come back with a `recipe_draft`. |
| `agent.message` | `wait_seconds` 0 to 120, a longer one taken as 120 and `wait_detail` says so; left out, [the default wait](#the-default-wait) applies. |
| `agent.read` | A conversation, one exchange or a job. Use `job` with `wait_seconds` or `await_jobs` for [work given out here](#jobs). Explicit waits take 1 to 300 seconds, longer requests take 300, and task filters stay separate. |
| `agent.cancel` | Stops a job on the observed `attempt`. With `exchange` the agent takes back just that waiting send or its pending card. Stopping the current answer in a conversation lets follow-ups proceed unless `clear_queue:true` withdraws them. A refused stop names the target and a read to check it. |
| `agent.reply` | A connecting ability answers in its contact's conversation. Without `exchange` it answers the one send still awaiting; when there are several it names them and lands nothing. |
| `agent.jobs` | [Current work](#ongoing-work) with `detail:"now"` or a project. Otherwise jobs and reply deliveries, each newest first. Counts cover all matching records before paging. Follow `next_offset` until `jobs_has_more` and `deliveries_has_more` are false. |
| `agent.repair_jobs` | Recovers the readable jobs, keeps the original file and names what was set aside. |

The detailed roster counts each peer’s connections in `connection_count`. Opening the peer gives the primary connection once,
with additional connections in `doors`. `connection_state` and `connection_detail` preserve the underlying connection evidence
when it differs from the thread. `trust_enabled` and `at_table` describe saved settings. A missing `peer:` or `bot:` ID
returns `not_found` without starting discovery.

**The contact glance** of a turn names every contact, and gives the full row (reach, limits, grants, where its sessions stand)
for the sender, contacts named in the message and those the turn's work concerns. Who is trusted is what `agents/peers.json`
says at that moment; a recipe grants no trust, but a contact reached over MCP or ACP is checked against its host's recipe,
and one failed check refuses the whole roster. A past answer never proves a route works now.

A contact with one conversation shows `supports_new_conversation:false`, and a request for another is refused before sending.

A bare `conversation_id` that fits two records of one contact is refused with the record IDs; use `conversation` with the one
meant. An ID wins over a label, and a label that names two threads is refused.

### Reading a conversation

`agent.read` gives `exchanges`, newest first, in the shape a [Codex](#codex-sessions) or
[Claude Code](#claude-code-sessions) session is read in (`SessionStory`, `ContactStory.swift`). An exchange is one message
beside what came of it: `asked`, `asked_by`, `answer`, `ended`, `took_seconds`, `conversation`, and for a send its `exchange`
and `standing`. A contact's words carry `untrusted_remote_data`, `agent_id` and `trusted`; `steered_by` names everyone else
whose words went into it, and `trusted` is true only when all of them are.

- A full `exchange` ID alone identifies the contact for a read or wait when held or uniquely recorded in the saved exchanges
  or queue. Supply `agent` for an ambiguous ID or a send kept only in the transcript.
- Without `conversation` it holds everything with that contact; `unplaced` counts older messages whose record no longer says
  where they were. An unused name answers `no_history` with the names there are. A conversation or protocol ID named beside an
  `exchange` it does not hold is `contact_conversation_mismatch`.
- Recent exchanges come whole and older ones as a line until the page is full. `answer_clipped` marks a cut text;
  `next_cursor` goes on, and an exchange's own `cursor` with `limit:1` opens it whole.
- `details:true` gives the kept receipt of the last send instead.

### Held sends

A message to a contact that calls in is held until it does. `HeldSends` keeps one record per open question
(`agents/held/<send>.jsonl`): the contact, the conversation that asked and the send's own words, short and redacted.

- **An answer is bound to its question.** For a held send, only a matching open question of that contact and exchange supplies `reply_to`.
- **A question ends** with its answer, the agent's withdrawal, or being **passed over** (`HeldSends+Passing.swift`): a later
  message in that conversation was answered after this one arrived, the caller it was asked of has ended for good, or the contact
  is gone. One that a Desk item waits on is not passed over by later messages. A passed one is told nowhere as owed, and a late
  answer still lands. One that never reached anyone is still to deliver. Nothing expires by time, and leaving the
  conversation's 32 kept exchanges changes nothing.
- **Delivery is its own fact**, dated (`heldDeliveredAt`) when the exact send's acceptance is seen, and says reach, not reading.
  A conversation read lists every send still `awaiting`; a held folder that cannot be read is said to be unavailable, never
  empty. `you_asked` shows the words only when the send's own record is unsteered.
- **An answer comes back** as one `returned` happening in the conversation that asked, with the exact read; its words never ride
  in the happening. It counts as delivered only when the receipt of a call in that conversation showed it whole and was saved.
- **Silence comes back once,** for a decision (`HeldSends+Silence.swift`): after an hour, checked at launch, wake, the next
  contact with that agent or the end of a job with it. Questions eight days old that were never offered come together. There is
  no timed resend. An answer or withdrawal makes the notice obsolete.
- **A send that waits on the user's card was never sent.** Cancelling it
  [takes the card back](approval-schema.md#an-ask-taken-back) and lets what was queued behind it go on. A card that is another
  agent's ask, or already answered, is refused.
- The agent withdraws its own send from any of its conversations; a send the user made only from its original chat.

A held report to the calling agent goes in send order on its next check-in, and none is taken twice while a response is being
written. A proposed continuation that another chat overtook is `conversation_advanced`.

### The default wait

A send the user made from the Mac waits 20 seconds. The agent's own send waits 20 seconds unless the contact's three newest
counted sends were all late (`AgentConversationSession.lateToAnswer`); then 2, enough for its own receipt, and `wait_detail`
says why. A send counts when it expected a reply and was neither refused, failed, stopped, withdrawn nor held on a card; late is
an answer after 20 seconds or none. One answer in time restores it. `expects_reply:false` never waits for a reply.

### What a receipt knows

`message_facts` separates `accepted` (saved here), `departure` (an outgoing row), `reached` (evidence from the other side)
and `read` (a correlated answer). An outgoing row alone leaves reach unknown. A held send says `kept` and `not done`.
Its `standing` comes from the same exchange as the contact thread. `read_with` inspects that exchange without sending anything.
Receipts in `trace.recent` and `trace.receipts` join later evidence by exchange id as `later_facts`. The receipt line and transcript
show a changed standing beside the original. A standing marked `now` describes the exchange at read time.
An exact `agent.read` contributes its single exchange’s redacted facts, the observation time and the witnessing receipt id.
A long send result keeps the exchange id and original standing when the transcript shortens its preview.

A resend replaces the held item in the same write that admits the new one. If the app restarts before a delivery settles, it
stays uncertain and is not offered again; a confirmed failed write returns it to held. A provider failure inside a peer's reply
is no successful round trip. A refused contact call says why in `failure_code` (`AgentCommunicationError.Code`, `contact_…`), so
a script branches on the code and never on the sentence.

### What became of a message

`AgentMessageStanding` is the one reading of a sent message: whether it left, whether the contact acknowledged it, whether an
answer can still come. Whether the contact is connected now is none of them. The Mac, the agent's own screens and the iPhone
show its words: **Sent**, **Heard**, **Answered**, **Sent · I can’t tell whether it was answered**, **Not sent**. **Not sent
yet** holds only while its contact's next call can take it; one held for a named conversation whose session ended says **Not
picked up**, and the next session to take that name receives it. The facts stay with the exchange and go to its transcript row
when the record lets it go. A held answer belongs to its exact send and contact, including after archival. Saving the answer
refreshes the originating chat. The agent’s Chat page, the Mac and the phone read the same session standings.
What an old record cannot settle stays unknown.

A delayed contact or helper return follows the delivery receipt for the same operation. Recovery updates the
waiting conversation when delivery completes, stops or fails. An unconfirmed send stays unconfirmed until
the delivery owner knows more. Recovery never repeats the original request.

`AgentContactThreads` reads one contact alone. A line without a readable time keeps its place and shows none; a conversation that
cannot be read says so for that contact only, with the way to repair it.

### What a helper last did

`HelperStanding` reads one helper's records for its present assignment: last reply, last check, the last check that covered
everything, and what is missing. A reply after an incomplete check leaves it **Partly checked**. Runs under an earlier brief set
no state. The Helpers index, `bot.list` and the iPhone read this one summary.

On the Mac each helper opens one thread in the window or HUD (`page:home/agent/bot:<id>`). The index shows the schedule and
latest standing. The thread folds the schedule, model, brief, Run once and Paused under the name. The composer shows whether
the user is writing to the helper or asking the agent about the helper.

`BotsFace.runRow` reads the saved result, including gaps and uncertainties. A result already shown as a message opens from
that message. A search hit carries both the helper and entry IDs to the same dated result. The entry opens even without
a chat. When the conversation index confirms the chat, the entry offers **Open chat**.

### Outgoing files

`files:[{path}]` goes only to saved A2A contacts (`AgentMessageFiles`): up to four regular files, 8 MiB in all. A missing or
refused file can stop the whole send before text leaves. Any other contact refuses files as `contact_takes_text_only`.

An answer to another agent keeps the order the reply has (`AgentContactPart.placed`): a shown file stands after the paragraph that
held its last word. The text parts joined by newlines are the exact words.

## Codex sessions

The standard Codex contact includes the local sessions. The installed command line comes first; without one, the signed client
inside the registered Desktop app is used. An OpenAI-signed update replaces the program on the same contact with its grants; an
unverified one needs review and reconnecting. These actions need a trusted turn; they start no daemon and watch no unrelated
conversation. The reads of one turn share one connection, which the [turn's settlement](ANATOMY_OF_A_TURN.md#1-a-surface-admits-the-turn)
closes.

**The shape of a session read**, for both Codex and Claude Code. The head holds `title`, `folder`, `model`, `began`, `last_moved`
and `standing`: `working`, `waiting on the user`, `idle`, `out of usage for now`, `not open`, `in an error state` or `unknown`.
Both session lists include a short `latest` when the newest exchange is available.
An exchange is what was asked and everything until the next ask: `at`, `asked`, `also_asked`, `answer` (else `last_said`), `ended`,
`took_seconds` and `changed` (files, commits, pushed branches). `ended` is `answered`, `stopped`, `failed`, `still going`,
`waiting on the user` with its `question`, or `no ending recorded`.

- Only the user's own words stand as `asked` (`SessionWords`). A task notice or another agent's message during a turn is counted in
  `also_heard`; one that opens a turn has `asked_by`. A brief sent by NativeAgent is known by its job.
- Every text is redacted whole before it is cut. A cut text has its `_clipped` mark, and a shortened exchange its own `cursor`.

A read from the head can return `through`. Pass it as `since` to the same read for short updates newest first, keeping the
same `since` alongside `next_cursor` when paging. Save the new head's `through` for the next look. Omit `since` to open full
exchanges. A delivery check (`after` or `client_id`) is separate. Claude Code verifies the file and the bytes at the saved
line boundary, reads onward and marks a continuation `began_earlier`. An unfinished last row supplies no new position.
A replaced or shortened transcript that no longer matches refuses the position. Codex stops at the saved turn, including
that turn if it changed. If the saved turn is missing at the end of history, the read says so. The position belongs to the
head of the page, even when the page has more to read.

`codex.read` and `codex.queue` take a thread UUID or a unique prefix in the selected account.
A short ID checks every page in the requested archive scope before choosing. Queue uses current threads only.
The full UUID identifies the job, the client request and the receipt. Stop and `agent.job` still require exact IDs.

`codex.sessions` lists 10 at a time, 25 at most. Browsing puts interactive threads before `exec` pages.
Search and ID resolution cover both. When no process holds a thread's file, it is `not open`; a turn with no end is
`still going` only while one does. `codex.read` with `client_id` looks through up to four pages for that exact message and
otherwise checks the queue. A first page of the current thread's story also checks `pickup` for this conversation's
open sends without a known turn or a match on the page. One queue read covers them all. Only a unique client ID
with the saved queue ID confirms `queued`. A missing, ambiguous or unreadable entry leaves pickup `unconfirmed`.
An exchange's `nativeagent_watches` can show `turn_observed` before the job records the turn. An exact match can
wake the existing watch. The watch owns the job update.

`agent.job {agent:"Codex"}` starts a new chat; `codex_thread` gives one more turn to an existing one, and `came_along` says whether
the earlier conversation did. A job without a folder, when the default workspace is private app data, runs in
`~/Library/Application Support/NativeAgent Jobs/Codex`.

`codex.queue` leaves a message for the thread's own client to run under that client's permissions, so an unloaded chat may have
to be opened first. The receipt says `queued` and proves storage only. Until a turn matches, the job reads `queued`, or `unconfirmed` without a
confirmed receipt. With no file to watch it returns the unknown outcome at once (`return_watch: "unavailable"`). `pickup_by` asks
for one notice if the message is still queued then; it starts nothing and sends nothing.

`codex.stop` withdraws pending input by `client_id`, or asks for the end of an exact `turn` that the running local server owns; only
`stopped:true` is a confirmed stop. Queue and stop need Full Mac and a contact with elevation, and neither touches a thread that
`agent.job` runs.

A saved Codex host may report a thread ID with a message (`reported_codex_thread`). It is the caller's claim: it binds nothing,
selects nothing and grants nothing.

## Where the other agents stand

`Presences` holds one value for each session of another agent (`Presence.swift`): whose it is, title, folder, standing since when,
its question, the opening and reply identities, how its last turn ended, and how that is known. The Claude Code
reader carries the latest exchange from the transcript tail. A job accounts for a session turn only with matching
peer, session and turn evidence, such as the Codex turn or client ID or the Claude Code message ID or relay and body.
A later ask in that window stands on its own. An uncertain job link leaves the ask visible. Codex request and progress come
from the message items the rollout reader passes on its way to the turn marks. The session lists and reads, Ongoing work, the contact glance, what
waits on the user and whether a session [an answer stood on](EXPERIENCE.md#what-an-answer-stood-on) has ended all read from here.

- **From Claude Code:** its running records in `~/.claude/sessions`, the end of the transcript, and the desktop index for title and
  `needs_action`.
- **From Codex:** the threads a running Codex holds open for writing under its `sessions` folder. An approval Codex asks for in its
  own window is not in that file, so such a thread reads `working`.
- The work read includes saved Codex rollouts and Claude Code's last close. Each nonarchived Claude Code session in
  the desktop catalog contributes its latest exchange for checking questions, waits and handoffs, even after restart.
  Unchanged transcripts reuse their stamped reading. A closed window alone proves no outcome.
- **From a connection here:** a session with no record of its own reads `connected`, and `not open` once its process ends.

Records are followed and read again when they change or a process ends; nothing is polled. An open Codex thread's file is followed
by itself, since macOS tells a folder's follower only of files made and closed. A process is known by number and start time. What
cannot be read is named, never taken as no sessions.

The user's waiting list uses explicit session requests,
answered in the other agent's app. A commissioned turn belongs to the job. A question in closing prose informs the
agent's work read without creating a waiting card or sending a notification.

## Claude Code sessions

Connecting Claude Code sets `crossSessionInbound` to `"accept"` in the settings file the card names (`~/.claude/settings.json` by
default), which lets every Claude Code session on this Mac take messages from others. Disconnecting restores what was there if the
value is still the one NativeAgent wrote. An Anthropic-signed update replaces the program on the same contact.

- `claude.sessions` starts no program: live sessions first, from Claude Code's running records, then the saved ones. The list is
  `partial` when a running record or the index folder could not be read; single unreadable index files are named in
  `skipped_index_files`. Two sessions with the same title are both listed and neither is picked.
- Search matches IDs as well as titles, names and folders. The list cursor and `claude.read` accept an ID prefix
  unique across the live and saved listings, including archives. Incomplete listings require the full ID.
- `claude.read` reads the transcript from its end, passing over a row above 16 MiB. An exchange that began before the page says
  `began_earlier`. `after` keeps the story to what followed a transcript row or a sent message; `answered:true` says a turn finished
  after it, not which prompt it answered.
- `claude.send` goes through a restricted headless relay to the inbox of that exact live session, under the session's own
  permissions, and needs Full Mac and a contact with elevation. A verified tool result is the delivery evidence. A `held` message
  expires unless it is accepted there. An unloaded session has to be opened in Claude Code first.

### Live session jobs

Before a commission leaves for Codex or Claude Code, the job records the contact, session, message identity,
the conversation that asked and the redacted brief. Up to 16 can be open.

Both `codex.queue` and `claude.send` can link the job to an existing `desk` item and give the job a local `done` check.
Use an absolute path or expand `~`. On a finished turn, `{file}` checks for a file modified since the job began.
`{grep,in}` checks for a regular expression match, which may predate the send. Only a pass earns `done`.
`agent.read {job}` gives the verdict. Claims beyond that check still need evidence from the source.
Command checks need `agent.job` with `where`. A continuation inherits the Desk link and takes a fresh check if given.
An answer to an open relay question keeps the same link, check and destination.
The matched turn’s recorded changes stay on that attempt. Session reads keep full commit IDs when supplied.
An exact match to a commission with a destination in the asking conversation carries the destination and the job’s `read_with`.
Claude Code can record the request as an incoming message or a queued command. Both the story and the live return check
the transcript identity and saved boundary before linking the exchange by message ID or by relay and body.

- **The session's own turn does the work.** The job finds that exact turn by the message's identity and takes its ending, never the
  next answer because it is near. Claude Code's is the first `end_turn` after the delivered message,
  however often the session compacts on the way; Codex's is the turn matched by
  `client_id`, and an interruption without an ending time is not confirmed.
- With a live NativeAgent connector, the Claude relay includes `reply_to` addresses for successive questions and one final report.
  `agent_message` goes straight to that attempt. The contact, caller process and session inbox must still match.
  Each new question needs a new request ID. Replaying an answered question only acknowledges the original receipt.
- When one job for that contact awaits a relay answer in the session, `claude.send` answers on the same job and attempt
  with the same addresses. Several pending questions make the send ambiguous. A held, refused or unconfirmed answer
  leaves the question open. Delivery resumes observation from the answer's message and transcript boundary.
  The previous transcript ending alone cannot close an open relay question. Stop clears the request.
- A lost transcript can still receive a report until judgment or Stop. The transcript and direct report share one ending.
  A different account stays alongside it in `other_report`. Neither source verifies the work.
- **The job returns once** to the commissioning conversation or the linked work conversation when that work owes the answer,
  with the session, the job and up to 2,600 characters of the redacted answer as `untrusted_remote_data`.
  `agent.read {job}` has it whole. An observed question comes back through the same job as `needs_you`. For a relay question, `how` names the session to answer.
- **Two ways to stop** stand under `choices` with their exact calls: stop watching, which leaves the message and the session alone,
  and for Codex, take the message back or ask for the turn to be interrupted.
- **Ending unknown** says why in `lost_sight`: `gone`, `unmatched`, `unreadable` or `ambiguous`. Words already given are
  kept as a `partial` report. `look_again_with` reads the same session once more, sends nothing, and replaces the unknown only when
  that exact turn's ending can be told.

## Jobs

The agent's `delegations` room uses the same read as `agent.jobs`. A `job.N` opens the question,
result, check and judgment through the job read in the current conversation. The room keeps the
same visibility limits as ongoing work. Replies appear separately by destination and delivery
standing. Both owed and unconfirmed replies count toward `open_count`.

`AgentJobs` commissions and `AgentJobStore` owns the state. A job keeps the file-access ceiling and peer steering of the turn that
gave it. Reads and cancellations go through the conversation that handles the contact, else `conversation_required`.

A change can carry `destination:{repo:"owner/project",remote:"upstream",branch:"main",pull:42,review:123}`
on `agent.job`, `claude.send` or `codex.queue`. A continuation inherits it unless a new peer commission specifies another.
Use a GitHub repository or the exact configured address for another host. The GitHub pull number and its review ID are optional.
A single `agent.read {job}` checks the destination under trusted Full Mac file access. Giving a destination on this read
checks it once without changing the assignment. Older jobs without change evidence stay unbound.

The job’s `diff` holds the captured worktree head and files. A live send’s `changed` comes from its matched exchange.
Neither an unchanged base, a file edit, a reported push nor another checkout’s tip proves a commit for the job.
In `landing.revisions`, `on_branch` compares each full commit with the exact advertised head and its local ancestry.
`in_pull` checks the specified repository, base branch and pull revision or commit list. Missing proof leaves the field
unset with a gap. `target_pull.merged` concerns the pull alone. A squash may have merged the pull while leaving
the original commit outside the branch. The named review, current verdicts and outstanding requests keep their own
commit and link. Follow `landing.read_with` for the discussion and changes. The job’s identifiers address the original
session for any follow-up under its usual permissions. These observations never judge the ending.

- **A job stands on one attempt** (`AgentJob.Attempt`), saved before anything leaves: its ID, the digest of its exact words, what it
  comes after. That ID is the other side's session, message or run ID, so it can be asked about exactly that attempt. An ending is
  saved only from evidence of that attempt. A closed connection, an exited process or an unreadable read is no ending.
- **`agent.read {job}`** shows the brief, attributed report, check and judgment together. `previous` follows the
  exact earlier endings of a continuation. Reads and waits accept the 12 characters shown on the work row
  when they identify one visible job. A tie lists the full IDs. Changes need the full ID.
  An `agent` supplied with `await_jobs` must match every job in the list. An own line keeps those attempts in place, including full saved reports.
  A peer continuation links back to the prior job. `record_gap` identifies missing history.
- **Usage** is withheld from a turn under untrusted steering. `spent` counts recorded calls for each own attempt.
  Input uses the inspector's arithmetic, including cache reads and creation for additive providers. The counters
  remain separate. A peer's usage is unknown unless the attempt itself reports it. Thread totals never count.
  `shared` shows recorded usage once per commissioning turn across all attempts and jobs in the answer,
  including unrelated work in that turn. Untrusted steering from any entry withholds usage from every entry.
  Missing measurements stay unknown.
- **At launch** each open attempt is read before anything is sent; only a turn this app's own record says a restart cut short is
  continued. What cannot be told comes back as `failed` with `outcome: "unknown"` and the read that shows it.
- **Every act names the attempt it saw.** If the job has moved on, the act does nothing and returns `unchanged` with the present
  reading. `choices` lists what can be done now with the exact calls.
- **What is sent** is the brief, what comes back and how it will be judged (`AgentJobs+Assignment.swift`). A continuation in a fresh
  session also carries what was asked before and how it ended. `words_sent` is exactly what left.
- **Stopping** asks the other side once and says what it answered: `stopped`, `already_finished` or `stop_unconfirmed`. A local
  process that does not confirm is closed. Settling joins what has begun; its files, patch, check and report are each kept once. A
  failed or stopped job keeps its text as `partial` and names what is in its worktree in `left_in_folder`.
- **A finished job is not a satisfied request.** `done` is checked on this Mac after the answer (**Checking its work**). A file check
  passes only for a regular file changed since the job began; one that was already there is `unchanged`, delivered and unchecked. A
  check that was stopped or cut off passes nothing and fails nothing, and `agent.check` runs it again.
- **A returned question** says who answers it in `needs.from`: `agent`, `user` with the card, or `elsewhere`.
- **Where it works:** `where` and requested writes are checked at every start and resume, and refuse protected data, credentials and
  Git metadata. A repo job can have its own worktree (`BuilderWorktreeAllocator`), closed by `agent.apply` or `agent.discard`.
- **Kept until done:** a full store retires only judged, released or restored endings whose return is neither owed nor open, and never
  one whose worktree is undecided. Only this life's work resumes ([restore law](canonical_data_paths.md#restore-law)).

A plain `agent.read {job}` reads immediately. With `wait_seconds` it waits for that attempt.
`agent.read {await_jobs:[ids]}` waits for the first change that needs attention, indefinitely unless given
`wait_seconds`. Both listen to jobs this conversation gave out, including peer work and live sends. A line cannot wait on itself.
A question releases the wait even while the runner lives. An ending, a changed attempt, a missing runner,
the user's word or the requested time also releases it. Stop cancels the read. None of these waits stops or resends the job.
`wait_detail` says why the wait ended. The list groups jobs under `ended`, `waiting`, `working` and `unavailable`.
Peer entries keep the ordinary reading's trust marks, pending Stop and uncertainty.

### The agent's own lines

`agent:"self"` is a separate piece of the agent's own work: a whole turn of the agent, with its memory, door and senses, in a
conversation of its own (`OwnLineDoor`). Several run side by side. What it is born with stays with it (`AgentJobs+Shape.swift`):

- `as` names a saved helper: its present standing words stand in place of the agent's persona and its notebook comes to mind.
  `ran_as` says what each attempt ran with, and `helper_since` what changed after.
- `model` and `effort` pin the line's mind. Without `provider`, exactly one connected provider must offer that model.
- `from:"here"` has it know the visible conversation it came from, up to the moment of the commission. Not from the mind stream, nor
  from a turn an untrusted agent steers.
- `result` is a JSON schema of type object or array. Only the last complete value of the report is read; it comes back as `value`,
  `value_in_report` when too large to keep, or `value_error`. Nothing is retried.
- `done` is a file or a grep; `where`, `reach` and command checks are refused.

`continue` gives an ended line its next turn in the same conversation, from the conversation that commissioned it, with what it was
born with. A working, stopped or earlier-life line is refused. A line that meets a card **waits** (`needs_you`): the card is the one
place it is answered, no process is kept, and the answer's turn settles the same job.

The list gives the agent's own lines a 7,000-character receipt. A report that does not fit has an `excerpt`
and `whole` is false. Either kind of wait marks an own line received only when an unsteered turn of the
commissioning conversation saved the whole result. A peer read leaves the automatic return in place.
[Accepting the exact ending](INTENTIONS.md#a-return-always-ends) receives that ending alone.

A line commissioned by a helper returns to the agent's own thoughts, naming the helper. `spent` gives
time, model calls and tokens from the same record as `trace.usage`; what is absent is unknown, never zero.

## Connecting by name

`AgentHostDirectory` knows the hosts and their aliases, `AgentHostConnection` prepares a host's binding, verifies it and removes the
configuration it owns, and `AgentRecipeStore` holds the recipe each host connects by. `agent.connect` takes a name, an endpoint or a
desktop route; use the exact `peer:<id>` when a name is ambiguous and always to disconnect. `ability` on a saved contact selects a
connecting part, `ability:false` its built-in route. [Grok Bot](grok-bot-connection.md) has its own setup.

If a disconnect leaves cleanup pending, finish it before connecting again.

`agent.verify` checks a route without sending. Proof of messages going out and coming in is kept separately: a checked configuration
is setup, only a returned answer is reply evidence.

### Honest states

- A wait can end while the exchange stays open. Retrieving a result and the work having succeeded are separate facts
  (`retrieval_result_class`, `execution_result_class`, `execution_terminal`).
- A stop is `stopping`, `stopped`, `released` (the answer can still arrive) or `cannot_stop`. An empty one is `no_change`.
- Each send keeps the digest of its text and its place among the user's messages in that chat. An answer settles it only when it
  follows that row at that place; what cannot be matched is `unverified_reply` and settles nothing. A desktop chat without a name
  returns once as `chat_unbound`: open it and read the conversation to bind it, or let it go.
- A return is settled only when the recorded happening matches its kind, contact, subject and sources. A missing contact list keeps
  its queues pending.
- A standalone bridge call belongs to no turn, so it is no moment of the agent's life: `record.read` and `trace.recent` read it.

### Identity and authority

`AgentBridgePrincipal` verifies a contact's credential and `PeerTrust` reads the user's present grant, again for each decision. Every
steering source must be trusted, even when one of the caller's identities is. Peer-written arrivals carry their author into the
engine, and `PeerTurnEffectPolicy` checks what they set off. A contact enabled in Trust → Connected agents can carry the user's
authority under the current gates ([authority at the door](ONE_DOOR.md#authority-and-receipts)).

A contact's saved message opens with one line naming it as another agent and one contact line. What standing that agent has, and
how its untrusted acts are asked about, is said once with the current turn's facts (`AgentBridgeSurface.standing`), never on every
earlier message.

An untrusted report's author goes into the receiving Ask when its report, note or folder check is read; a line's report keeps all
its recorded sources. `steered_by` names the untrusted agents and `steered_by_trusted` the trusted ones. Words the other side wrote
are marked field by field; the app's own are not.

[Who spoke](EXPERIENCE.md#who-spoke) is kept through admission, queueing and recovery. A missing author is never supplied from a
linked contact or the addressee: the relay is known and the speaker unknown.

## Remote interoperability

`AgentContactRoutes` authenticates and routes local contacts; the [threat model](threat-model.md#trust-boundaries) states the
credential boundaries. `NativeAgentMCPWire` serves `agent_message`, `agent_reply` and `agent_desk`, `AgentContactA2AEndpoint` the A2A
tasks of admitted contacts, their retained ones included. A2A bodies are at most 4 MiB, files included.
Tasks survive an app restart. To resume a queued message, the agent reads the saved attachments
through the same file checks as chat. A missing or unreadable attachment prevents that message from running.

`POST /agent/mcp` takes the contact's bearer in `Authorization`, `Accept: application/json, text/event-stream`,
`Content-Type: application/json` and one JSON-RPC 2.0 object with an ID, up to 100,000 bytes. A supplied `Origin` must be
`http://127.0.0.1:<port>`, and a supplied `MCP-Protocol-Version` one of `2025-11-25`, `2025-06-18` or `2025-03-26`. The refusals are
the usual ones: 401, 403, 405, 406, 415, 400 and JSON-RPC `-32700`, `-32600`, `-32601`, `-32602`.

### Other agents connecting to the agent

A connected client uses its contact credential, opens or names a conversation, and keeps the session and request IDs it is given.
`NativeAgentLink` ships as `Contents/MacOS/nativeagent-link`:

```text
nativeagent-link message <text> [--session id] [--request id] [--contact id]
nativeagent-link reply --session id --request id [--offset n] [--artifact id] [--contact id]
nativeagent-link mcp
nativeagent-link contacts
```

`message` waits up to 25 seconds, then answers that the work is still pending. MCP's `agent_message` needs a canonical UUID
`request_id`; the optional `as` name is part of its replay identity and takes effect only on a new request, and messages held for that
name come with the next call. For a [Claude relay](#live-session-jobs), pass the relay's `ask` or `report` address
as `reply_to` from the receiving session without `as`. An exact replay acknowledges the same receipt.
`mcp` relays JSON-RPC lines over stdio. With a revoked credential, `contacts` opens the app's
Connections page.

#### The table

`agent_desk {piece:"table"}` reads the pieces laid on open items, for a contact with a table-capable door (`canReadTable`). The wider
Desk needs `AgentPeerContact.atTable`, from the user's `readsDesk` lever or Trust. Changing the board (`put`, `cross`, `remove`) needs
trust: a contact edits and removes only its own elements, may cross out another's, and undoes only its own cross; a cross never closes
an item. [Desk](DESK.md) owns what the board means.
