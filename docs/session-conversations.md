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

`MindStream` and `OwnLineDoor` declare their sessions as `builder`. Own lines
use the Chat surface. The shared `ChatThreadKind` predicates answer whether a
conversation belongs to a user, a peer or the agent's own work. The
[turn's delivery](ANATOMY_OF_A_TURN.md#6-the-answer-settles-once) uses checked
ownership when deciding where a reply is owed.

## Helpers and selection

A helper records `helperID` on its session. `SessionConversation.checkedIsHelper`
checks that field independently of kind. A failed ownership read stops dependent
admission. `BotDefinition.id(forSession:)` locates the particular helper.
`BotDefinitionStore` reads only that definition, so damage in another
helper's definition leaves this lookup available. `StandingBots` runs its
own loop on that transcript. For peer conversations and
jobs, see [Agent conversations](agent-communication.md).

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
shows up to eight distinct one-line outcomes with the action, `ok` or `failed`
status and any recorded short reason or read detail, such as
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

On Today, `ChatShellOpeningLine` bounds the opening-speech read to 200 rows
or 1 MiB. An inconclusive bounded read carries an issue, and an otherwise
eligible conversation stays visible alongside it.

A saved-route reply requires a reply-eligible index row, an intact checked tail,
its last message ID and a readable route. Archived sessions stay readable
without a saved-route reply. A requested tail can be complete even when an
older gap prevents reply eligibility.

[Canonical data paths](canonical_data_paths.md#conversation-transcripts) owns
the files and transactions. [Conversation context history](conversation-context-history.md)
owns what goes to the model.
