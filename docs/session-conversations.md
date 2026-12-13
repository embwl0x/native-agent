# Session conversations

This answers who owns a conversation, how a door declares it, and how turns
and faces read that ownership.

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
| `legacy` (unclassified) | A saved row without enough evidence to assign a kind |

`ChatThreadKind.creatorDeclaration` reads the Telegram or Slack creator's
`source` and `sourceKey` before considering the stored kind. A Telegram private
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

## Helpers and selection

A helper records `helperID` on its session. `SessionConversation.checkedIsHelper`
checks that field independently of kind. A failed ownership read stops dependent
admission. `BotDefinition.id(forSession:)` locates the particular helper.
`BotDefinitionStore` reads only that definition, so damage in another
helper's definition leaves this lookup available. `StandingBots` runs its
own loop on that transcript. A line commissioned `as` a helper is not that
loop: it is the agent's own turn in a fresh own-work conversation with that
helper at work, its current words, notebook and pinned model, recorded on its
job, and the helper's conversation is untouched. For peer conversations and
jobs, see [Agent conversations](agent-communication.md).

A helper also keeps a notebook: whole dated notes of up to 600 characters on
its saved definition, the newest kept within 4,000 rendered characters. The
helper writes it while it works (`bot.learn`); only the agent writes or clears
it with `bot.update` `fields.notebook`; a turn carrying another agent's steering
writes none. Every note records the run and conversation that wrote it; one the
helper keeps is refused, saying why, once the helper is deleted or its assignment
rewritten since that turn began. A settings change and a note are one write with one audit row,
and the notebook stays out of the audit and the brief version.
`BotChatContract.instructions` puts it in the helper's system instructions as
"What you have learned doing this work:"; on the chat path the standing
instructions ride with the message, in a line commissioned `as` the helper they
stand in place of the persona, and on both the notebook rides in the system
context, so it never enters the saved transcript.

The saved `budget.tokens` value is the helper's output allowance for one run.
The opening instructions give the helper that amount and explain that it has
no separate run timer. Each request uses the model's usual output controls.
After the request, `TurnTokenBudget` charges the provider's output count, which
includes reasoning and tool calls when the provider counts them. A call already
in progress can finish beyond the allowance. The next call waits for accounting
to settle and is refused if the allowance is spent or the last call may have
used tokens without reporting a count. The same allowance applies when a saved
helper definition is loaded.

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

A scheduled run is stamped as one on its shelf entry. It begins with its helper's
last good observation: the newest completed, unsteered, scheduled entry under the
current assignment, with its coverage. That observation rides as private working
memory, never in the saved request. The run's final answer leads with what changed
since then, which the entry keeps as `changedSinceLastGood`, and the entry's
coverage runs from that observation. An incomplete run never replaces it and says
so in its uncertainties; a rewritten assignment starts fresh; event, manual and
asked runs neither receive nor become one (`BotRunner`, `ShelfStore.lastGood`).

`ConversationAnchor` permits a direct session to become the user conversation
anchor. The anchor is independent of the room selected in the Mac window.
`TranscriptsFacade` supplies saved and live transcript readings to the
[Face](../Modules/NativeAgentCore/FACE_LINK.md); the live turn and the durable
row share their message identity.

## Recent reads and reply routes

`AgentConversationStore.resolveConversation` resolves saved session and contact
locators for the Chat page. `ConversationReader` reads indexed transcripts
through `HumanConversationReader` and contact-only records through
`AgentConversationView`. Opening the page reads the conversation without
selecting it.

Assistant messages on the Chat page, `chat.message` and `chat.search` use the
saved turn ID to read that turn's retained `tool.dispatch` endings. `based_on`
shows up to eight distinct one-line outcomes with the action, the status
(`ok`, `failed`, or `cancelled`), and any recorded short reason or read detail, such as
`["mail.recent: ok, 1 message with body", "files.mime: ok"]`. A status alone
establishes only the recorded dispatch status. A missing field means no matching
receipts were available for the saved row. A `null` field means the source row
or its dispatch evidence could not be read. Either allows for work outside
the retained evidence.

`HumanConversationReader` reads up to 2,048 physical transcript rows and
1 MiB, exposing up to 128 user and assistant rows. The same bounded reading
supplies message IDs and route evidence. `recent_read` reports damage and
coverage, and `unavailable_fields` explains missing facts. A more recent row
with unreadable routing can prevent use of an older destination. The total
transcript size does not decide reply eligibility.

On Today and in Chat navigation, `ChatShellOpeningLine` uses the checked
transcript decoder and bounds the opening-speech read to 200 rows or 1 MiB.
Damaged or inconclusive opening evidence carries an issue, including an empty
transcript for a conversation indexed with messages. An otherwise eligible
conversation stays visible and cannot be moved to Briefs on that evidence.

A saved-route reply requires a reply-eligible index row, an intact checked tail,
its last message ID and a readable route. Archived sessions stay readable
without a saved-route reply. A requested tail can be complete even when an
older gap prevents reply eligibility.

[Canonical data paths](canonical_data_paths.md#conversation-transcripts) owns
the files and transactions. [Conversation context history](conversation-context-history.md)
owns what goes to the model.
