# Session conversations

Who owns a conversation, how a door declares it, how a helper keeps its own, and how turns and faces
read that ownership.

## The session declares its kind

`ChatSessionIndexFile` owns `chat/sessions.json`. The creator supplies
`threadKind`; `SessionConversation` reads it from a session row or looks up
an ID in the selected data root. Historical readers can include archived rows,
with the hot row taking precedence. An ID locates the row.

| Effective `ChatThreadKind` | Conversation |
|---|---|
| `direct` | The user's private conversation with the agent |
| `channel` | A room or thread with other users |
| `agent` | A peer or helper conversation |
| `builder` | The agent's own work, including the mind stream and own lines |
| `ephemeral` | Diagnostic traffic |
| `unclassified` | A saved row without enough evidence to assign a kind |

`ChatThreadKind.creatorDeclaration` reads the Telegram or Slack creator's
`source` and `sourceKey` first. A Telegram private
chat or a Slack DM is direct; a Telegram group/topic or another Slack room is
a channel. Without such a declaration, a recognized saved kind wins. Unclassified
rows may use unambiguous sources such as `app`, agent bridges or worker sources.
Telegram and Slack source names alone leave the row unclassified. Checked reads
distinguish a missing row from an unavailable index.

A Slack discussion is one conversation: `SlackSessionStore` keys it by workspace,
channel and thread root, and the message that opens a thread is that thread's root, so
two discussions in one channel never share a transcript. A reply handled before its
parent's binding resolves to the same conversation. A Slack DM's top-level messages stay one
continuing conversation; a thread opened inside a DM is its own. What one discussion learned reaches the others through the agent's one
record and recall, not through a shared transcript.

`MindStream` and `OwnLineDoor` declare their sessions as `builder`. Own lines
use the Chat surface. A line born `from:"here"` reads the commissioning
conversation, which the session index must hold, only through the message it
was commissioned at and without the messages not yet visible then, then its own
transcript; nothing is copied between them
([Jobs](agent-communication.md#jobs)). The shared `ChatThreadKind` predicates answer whether a
conversation belongs to a user, a peer or the agent's own work. Who spoke is the
turn's own record, never the conversation's kind: words the user types into the
agent's own stream are the user's turn, remembered and answered as in a direct
conversation. The
[turn's delivery](ANATOMY_OF_A_TURN.md#6-the-answer-settles-once) uses checked
ownership when deciding where a reply is owed.

## Helpers

A helper records `helperID` on its session. `SessionConversation.checkedIsHelper`
checks that field independently of kind. A failed ownership read stops dependent
admission. `BotDefinition.id(forSession:)` locates the particular helper.
`BotDefinitionStore` reads only that definition, so damage in another
helper's definition leaves this lookup available. The list of helpers leaves out a
definition that does not read and names its ID, every other helper is listed and runs,
and the damaged one keeps its file, its next time and its waiting run until it reads. `StandingBots` runs its
own loop on that transcript. A line commissioned `as` a helper is not that
loop: it is the agent's own turn in a fresh own-work conversation with that
helper at work, its current words, notebook and pinned model, recorded on its
job, and the helper's conversation is untouched. For peer conversations and
jobs, see [Agent conversations](agent-communication.md).

### The notebook

A helper also keeps a notebook: whole dated notes, each asked to stay within 600 characters (a longer one is kept and its answer says so), on
its saved definition, the newest kept within 4,000 rendered characters. The
helper writes it while it works (`bot.learn`); only the agent writes or clears
it with `bot.update` `fields.notebook`; a turn an untrusted agent steers
writes none. Every note records the run and conversation that wrote it; one the
helper keeps is refused, saying why, once the helper is deleted or its assignment
rewritten since that turn began. A settings change and a note are one write with one audit row,
and the notebook stays out of the audit and the brief version.
The helper sees its notebook access at admission. A run an untrusted agent steers sees
read-only guidance. The action checks the current steering again before
writing. `BotChatContract.instructions` puts it in the helper's system instructions as
"What you have learned doing this work:"; on the chat path the standing
instructions ride with the message, in a line commissioned `as` the helper they
stand in place of the persona, and on both the notebook rides in the system
context, so it never enters the saved transcript.

### Its budget and its runs

The saved `budget.tokens` value is the helper's output allowance for one run, and
the opening instructions name it. After each request, `TurnTokenBudget` charges the
provider's output count, which includes reasoning and tool calls when the provider
counts them. A call already in progress can finish beyond the allowance. The next call
waits for accounting to settle and is refused if the allowance is spent or the last call
may have used tokens without reporting a count.

The daily ceiling controls admission for runs started by the helper runner.
Each run reserves its full allowance before starting, and the daily ledger adds
any reported overage before releasing the run's claim. An admitted call can
finish beyond the daily ceiling. That spend reduces what later runs can reserve.
The run card records measured output tokens when the provider counts are complete.

A helper has at most one waiting run. While an event run waits, further events
from the same sender, with the same steering and file access, join it, up to 20,
each kept by its event id beside its words; a repeated id is held once and takes
no room, and the run takes them together and once. Past 20, the event is recorded
as not held and the run is told how many were not. An event from a different
sender, or one arriving behind a waiting run no event started, is refused and
recorded as not held, in plain words. Before an event joins, an abandoned claim
for the helper is reconciled, so a stale request cannot take it (`BotRunQueue`).
The helper's event record keeps its latest event only.

### What a check covered

A scheduled run is stamped as one on its shelf entry. It begins with its helper's
last good observation: the newest completed, unsteered, scheduled entry under the
current assignment with explicitly complete coverage. That observation rides
as private working memory. A later run reports the change separately in
`changed`, saved as `changedSinceLastGood`, so the answer can keep its assigned
format. Coverage runs from that observation. Incomplete checks and older runs
without an explicit coverage decision stay on the shelf and cannot advance it.
The shelf entry also keeps `coverageGap`: when the present run of incomplete
checks of this assignment began and how many there have been, whether or not a
complete one came before them. The first complete check after a gap keeps
`coverageRestoredFrom`. When earlier checks cannot be read, the check keeps its
own reason and date and says that whether earlier ones were incomplete is
unknown. A rewritten assignment starts fresh. Event, manual and asked runs neither
receive nor become an observation (`BotRunner`, `ShelfStore.lastGood`).
A run continued after an approval keeps what it was: its schedule stamp, its
report format and verdict, and its private brief to the agent. A check due
before a schedule's end but delivered after it is recorded as missed.

When executing a recurring, event or conditional job, the helper supplies
`coverage_gap` in its existing result turn. A short reason means coverage is
partial. Explicit null means the helper reports complete coverage. If the
report is incomplete, the app retains the valid answer and fields and
requests just the missing information once within the same token budget.
No action can execute on this correction. A still incomplete report fails
and any retained answer remains partial. A gap keeps the answer and the reason,
including when the notification verdict is negative. Private briefings carry
the gap to the agent. A requested check's return, a scheduled private report,
`bot.replies`, `bot.reply` and Helpers all say it in the same words, such as
“coverage incomplete, 4 checks running since 2026-12-20”, and give the reason
unless another agent's words steered that check. Execution stays `completed`.
Ordinary chat and plain on-demand jobs keep free text.
When a run completes with partial coverage, Helpers labels it “Partly checked ·
coverage incomplete” and shows the saved uncertainties. Its `bot.replies`
row carries `run_health: "partial"` alongside the runtime `run_status`.
`bot.reply` keeps the exact run status, coverage dates and uncertainties.
Without a run ID it opens the helper's latest indexed entry in append order.
When a helper name is missing or ambiguous, `bot.list` and `bot.replies` give the available names and IDs in `accepted`.
`bot.list` counts saved checks of the current assignment, including one-off runs and
excluding direct chat replies; `checks.under_earlier_briefs` counts the rest.
`checks.completed_with_incomplete_coverage`, when
present, counts a subset of `checks.completed`. The latest check by run time
has separate `last_status`, `last_health` and `last_coverage`. A completed check
can be partial. Unreported coverage is distinct from complete coverage.

A timed or event assignment can have a fixed end. The app resolves relative
durations once at the edit, with days, weeks and months on the Mac's local
Gregorian calendar. A pause does not move that end. The existing scheduler
and event admission check it before automatic work, including after waiting
for a provider. At or after the end no new automatic run starts. The helper
and its history stay available on demand. Changing a brief or reopening
the app does not renew the assignment.

### Reporting to the agent

A helper can report privately with `brief_agent_when`. A scheduled or event run
uses the same structured verdict as a user notification. The literal `always`
sends every report without requesting a verdict. A negative on a completed
check with full coverage stays quiet. A match, uncertain verdict or failed run goes to the agent's thoughts
as soon as the scheduler has the saved result. The scheduler and the
result reader use the same delivery keyed by the saved run. The reader
can recover a pending report after interruption. The shelf retains its
audience, peer sources and file limits. Attention accepts the redacted
report with its `bot.reply` address before delivery is acknowledged.
Acknowledgement checks just the named entries and leaves the agent’s
own read cursor independent. The run identifies automatic reporting
separately from the history of direct messages. A missed scheduled
check has its own occurrence key while unattended work is allowed. An edit that keeps the
same cadence leaves the next check in place. Direct questions and Run once
keep their existing return addresses.

A requested check can finish while its asking turn is still working. When
that turn has queued the run, received its whole text through an exact
`bot.reply` read and saved a completed reply, its conversation records the
result as shown inline. A waiting return checks the exact conversation,
operation, helper and run again at admission. Only a batch fully accounted
for can close without another model turn. The shelf unread flag stays
independent. A list, incomplete answer, failed check, artifact, outstanding
approval or different conversation cannot establish this receipt. A watched
shelf and its conversation share one workspace arrival for the same finished
check.

## Which conversation is the user's

`ConversationAnchor` permits a direct session to become the user conversation
anchor. The anchor is independent of the room selected in the Mac window.
At launch the body makes the selection, and from then on the window owns where the
user is. An existing choice this launch takes precedence. Otherwise the body looks among active
person conversations for the anchor, the remembered conversation, a main
app conversation and then the first available conversation, in that order.
It creates a chat if none qualify. The window asks for the opening rows
only after it has the selected identity.
`TranscriptsFacade` supplies saved and live transcript readings to the
[Face](../Modules/NativeAgentCore/FACE_LINK.md); the live turn and the durable
row share their message identity.

## Recent reads and reply routes

`AgentConversationStore.resolveConversation` resolves saved session and contact
locators for the Chat page. `ConversationReader` reads indexed transcripts
through `HumanConversationReader` and contact-only records through
`AgentConversationView`. Opening the page reads the conversation without
selecting it.

The [message reference](ONE_DOOR.md) in a read can name the incoming message by its heard turn id.
A reply resolves an exact reference within the supplied conversation before comparing it with the last row and binding delivery to that row.

Assistant messages on the Chat page, `chat.message` and `chat.search` use the
saved turn ID to read that turn's retained `tool.dispatch` endings. `chat.message` and `chat.search` with `full:true`
also give that `turn_id` when recorded, even if the dispatch details have expired. `based_on`
shows up to eight distinct one-line outcomes with the action, the status
(`ok`, `failed`, or `cancelled`), and any recorded short reason or read detail, such as
`["mail.recent: ok, 1 message with body", "files.mime: ok"]`. A status alone
establishes only the recorded dispatch status. A missing field means no matching
receipts were available for the saved row. `based_on_unread` (a `null` `based_on` on the
Chat page) means the source row or its dispatch evidence could not be read. Either allows for work outside
the retained evidence.

When a script's search already read a complete transcript for that evidence,
the same invocation can use its exact hit rows for `chat.message` while the
file revision, access and session still match. The rows carry the original
message positions and coverage. The message read still resolves current files,
other copies, disclosure and attribution. The invocation holds no transcript
after it ends.

`HumanConversationReader` reads up to 2,048 physical transcript rows and
1 MiB, exposing up to 128 user and assistant rows. The same bounded reading
supplies message IDs and route evidence. `recent_read` reports damage and
coverage, and `unavailable_fields` explains missing facts. A more recent row
with unreadable routing can prevent use of an older destination. The total
transcript size does not decide reply eligibility.

On Today and in Chat navigation, `ChatShellOpeningLine` uses the checked
transcript decoder and bounds the opening-speech read to 200 rows or 1 MiB.
A missing transcript, a read that fails or reaches its bound, and a conversation indexed
with messages whose transcript shows none carry an issue; a damaged row is passed over. An otherwise eligible
conversation stays visible and cannot be moved to Briefs on that evidence.

A saved-route reply requires a reply-eligible index row, an intact checked tail,
its last message ID and a readable route. Archived sessions stay readable
without a saved-route reply. A requested tail can be complete even when an
older gap prevents reply eligibility.

## What a conversation is called

A new conversation is called by its opening words. From then on its title is what it is about now: the
[after-turn judgment](COGNITION_WIRING.md#shared-after-turn-interpretation), which already reads the latest
exchanges, is shown the title and says a new one only when they are about something else (`ConversationSubject`).
No model is called for it. A title someone gave stays: a rename marks the row (`titleFollows: false`), and a row
without that mark follows its subject only while its title is still its opening words or a stand-in such as
"New Chat". Conversations with agents, helpers and bots keep the names they were given.

[Canonical data paths](canonical_data_paths.md#conversation-transcripts) owns
the files and transactions. [Conversation context history](conversation-context-history.md)
owns what goes to the model.
