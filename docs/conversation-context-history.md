# Conversation context history

This answers what the model sees on the current turn, which earlier exchanges
stay in the request, and how the agent reaches evidence outside that replay.

## A moment's context is sent once

`ConversationPrefixSeeding` builds stable system material, held history and
the current user turn. Fresh context, when present, leads the current user
words. Consecutive user content can share a wire message.
On a route whose cache reuses only an earlier request's whole input
(`ChatGPTTransport.cachesOnlyWholeEarlierInputs`: the ChatGPT sign-in route),
fresh context ends the opening instructions, after the stable system text
(inner stream, private working memory, then the rest), and the current user
words go out exactly as history replays them on the next turn:
`Renderable.replayedUserText` renders both, from the same row and the same
`userText`, and a user message that follows a held user message joins its
text as replay joins it. Standing helpers render their own current row the
same way. Tool rounds extend the opening input. The next turn's input begins
with this turn's first input, except where it changes and the cache misses once:
after a history cut; on a turn with an image; where consecutive user rows join
into one replayed message; after fitting replaces an earlier tool result with a
pointer; when an authored `model.call` note on the opening effect, or an arrival
admitted before the first call, enters the first input; and when a renamed
contact or a changed time zone re-renders an older row saved without its
`replay` stamp and label. Prefix telemetry and the context snapshot record
the opening delivery as
`volatileDelivery: instructionsTail` (`userLeadingBlock` elsewhere); the
Context receipt then counts the stable text as system and persona and the
rest of the instructions as fed this turn, once.

On that route a request that carries tools is cached as tools, then input,
then instructions, so instructions behind a grown input are never read from
the cache (measured 2026-12-13). `ChatGPTTransport` therefore sends the stable
system text as the first input item in the `developer` role. The opening
request carries only the live tail as `instructions`. Once a tool result
follows the identified current user message, the adapter places the same
live tail in a second `developer` item immediately after that user message.
Only a fixed direction to follow the developer messages remains in
`instructions`. The first continuation pays for the tail again. Later
continuations can reuse it with the earlier input. This item exists only
on the wire and never enters replay. A request without tools keeps the
supplied system text in `instructions`.

Without tools the route still never reads `instructions` behind a changed
input, and reads input only up to where an earlier request ended. An
after-turn memory judgment whose rules are at least 8,192 UTF-8 bytes
(`MindMemoryJudgment.judgedText`) therefore sends its rules as the first
input item in the `developer` role, followed by a fixed line. When the
selected digest opens with the exact nonempty standing block rendered from
the supplied redacted memory lines, that block follows as user data.
The rest of the prompt follows in the next user message, including open
moments. Other layouts carry the whole prompt in one user message.
Concurrent judgments with the same prefix share a warm-up request ending
just before that final message. A positive cache read lets the next judgment
skip warm-up across launches. For each model, policy scope and set of rules,
the Mac keeps the latest confirmed SHA-256 fingerprint separately for each
layout. A change in standing bytes needs a new boundary. There is no expiry
interval. If a completed judgment reports zero cached tokens or lacks a cache
count, the next judgment establishes the boundary again. A failed warm-up
still lets the judgment proceed. Shorter rules, including ordinary promise
capture, go straight to judgment without a separate warm-up request.

On Responses routes (the request carries `instructions`), the `llm.call`
receipt's `component.stablePrefixSHA256` hashes the authored stable segment
and `component.responsesInstructionsSHA256`, present on those routes only,
hashes the transmitted instructions, including the short direction on
tool continuations. Anthropic's marked system blocks and Chat Completions'
first system message keep their own
wire hashes, which `PromptPrefixHealthCheck` reads.
`SentTurnContext` records the public block, route (`model` and `provider`)
and the exact model-facing `userText` in the user row's `metadata.sentTurnContext`,
with `replay`: the time stamp and origin label the row was first sent with.
Only a turn that appended its own user row saves `replay`; a regeneration keeps
the question's saved values, and a helper turn that inherited replacement
rows writes no sent context at all.
To save the sent context or record which recent-life lines reached the agent,
`ContactThread.editRow` searches backward to the last matching user row
and replaces just its JSON bytes. When clearing a queue marker it uses
the checked row's position and original contents. Surrounding bytes and line endings
survive unchanged. The locked save still publishes the full transcript
atomically. When the file can be cloned, the writer keeps the matching
prefix and writes the rest. Each edit keeps one row in place.
The count can come from the line count cache or the clean, decoded rows
already saved when consuming a queued message. It follows the edit only
when the cached file revision matches before and after reading and the
writer confirms the new revision. The next append checks the revision
again and recounts on a miss. The
`transcript.carriedLines` count in `turn.bookkeeping.summary` records a
successful transfer during the sent-context save.

The existing decoded transcript can also follow that edit. The original
revision, row position and value must match a clean read. The app decodes
the replacement bytes and updates only that entry at the confirmed revision.
`transcript.updatedDecodedRow` records whether this succeeded during the
sent-context save. Appends decode the added records for reuse only when a
matching cache entry ends at a newline. Other readers still check the
current revision before using any saved rows.

When a new user message arrives, `OutcomeFeedbackStore` checks the last
exchange under the transcript lock. It reuses decoded rows only at the
current file revision and checks identity, provenance, role and content
across the entire record. A cache miss requires a strict read. The reaction
must still be last, immediately after the answer, with the original request
behind any tool rows from that run.

The [phone history reader](mobile_companion.md#chat-history-pages) takes
one reading under the transcript lock. It uses the current decoded JSONL
rows or the checked contact log. The reader remembers row positions from
the initial cache revision. On the next request it checks only new rows.
Sent-context and queue-marker edits leave positions, grouping and message
identity intact. The page takes message values from the current rows.
Replacing the transcript starts a new reading. Writers keep no phone
byte offsets or edit history.

The transcript's `content` remains the user's speech. Private working-memory
text stays outside that metadata; the public block is evidence for that moment
and is omitted from later replay.

The composer ring reports the last observed provider input for the selected
conversation, provider and model against that model's verified window.
It follows the route, helper selection and usage receipt. A transcript edit
alone cannot change the observation. Missing or mismatched usage leaves the
ring unavailable. A malformed receipt reports an error.

The recorder marks eligible measured conversation requests directly.
It keeps the observed token counts, actual request size and history boundary.
The saved reconstruction plan, transcript count and projected character
count have left the meter. Existing receipts can still supply their observed
values. The ring no longer inspects saved user rows. Transcript integrity
belongs to replay and Doctor, and the live request still passes through
`SessionContextMeasurement` before dispatch.

The Context card reads the accepted turn's trace for its request total.
It shares the composer's checked provider and model selection for the window
size, including helper conversations. Opening or refreshing the card leaves
the composer alone. It does no transcript sizing or model menu preparation.
The totals can differ when the latest turn has no eligible provider receipt.

On resident turns, `TurnEngine` owns the metadata write beside the
provider call. For a hidden input, the locked queue read can establish that
no user row matches the run in a clean, unchanged transcript. The turn carries
that result for this file revision only. Dispatch skips the search only if
the run, transcript path and revision still match and there is no current
user or replacement target. The bookkeeping summary then reports
`transcript.skippedHiddenSave`. Queued and ordinary sends, replacements,
resumed turns and uncertain reads retain the existing save path.
The first history fit uses the in-memory request. A boundary change replaces
the pending seed before the save starts. Saving the fitted seed overlaps
final request measurement and provider work. The context snapshot, usage
receipt and delivered recent-life record wait for that save. If the turn
ends before fitting finishes, it saves the seed already prepared. Success,
failure and Stop all join the outstanding work before settlement ends.
Helpers persist through `StandingBotSession`. When
metadata cannot be saved, `SentTurnContext` reports the failure, dispatch uses
the in-memory seed, and later replay can use the transcript's speech.

## The exchange and its time

`SessionHistoryMessages` admits the selected history when history is enabled: the
conversation's transcript, or on a turn with the user the user's lineage (below).
Positive history limits enable admission of all replayable rows; nonpositive
limits disable it. Regeneration selects history before the original question
when its row ID is supplied and can exclude the replaced run.
Full reads, prompt replay and bounded transcript reads share the same row
boundaries. LF and CRLF both terminate a saved row. An exact row match
reuses its checked timestamp and contact classification. Lineage and
rendering share the row's role, tool and run information on first use.
The current reader still resolves contact names and checks ownership
and steering for each exchange.

The original question's saved row also anchors memory delivery feedback on
regeneration. [Recall into a turn](MEMORY_SYSTEM_MAP.md#recall-into-a-turn)
defines the delivery key and how it is matched against prior exchanges.

`SessionHistoryPromptRenderer` projects each row. A user row uses saved
`userText` when present; other rows use the stored words or their receipt
projection. The renderer applies redaction, strips protocol debris from
assistant prose, and includes recorded speaker and attachment markers. A user row spoken at one of
the user's own doors is labeled with that door (`[origin: Mac chat]`,
`iPhone`, `Telegram`), so a lineage that crosses doors reads as one.
Replay uses attachment words and markers. Image pixels belong to the live
input. User rows carry their recorded time
when readable. A row renders its time stamp and origin label once, in the
Mac's present time zone and with present contact names, and `SentTurnContext`
keeps them, so its replay stays the same when the zone or a name changes. A row
saved without them renders them from the present zone and names.
Consecutive rows with the same role form one text block.
`ConversationPrefixSeeding` gives providers this sequence; provider cache
reuse depends on the provider and the resulting request: Anthropic's
previous-history cache point sits on the last sealed exchange before the
current user message (`SessionHistoryMessages.sealedCount`: a last held
assistant message stays open when the turn has no user row of its own to
follow it, since the turn's rows will join it), and the ChatGPT sign-in route's input is kept a
whole-input continuation of the turn before.

## The user's conversations are one lineage

The agent has one life. A conversation is an address, not a memory. On a turn
with the user, the history the model is handed is the user's whole lineage with
the agent, across doors and chats, in the order it settled (`SessionStrand`).

A turn reads the lineage when the turn holds person continuity
(`TurnEngine.personContinuityAllowed`), remembering across conversations is on
(`MemoryPolicyGate.crossSessionRecallEnabled`) and its own conversation is a
person conversation at one of the user's own doors: Mac chat, the paired phone
or the private Telegram chat with the saved owner; not a helper. The agent's own
thought in the mind stream holds person continuity and reads no lineage: it
replays nothing (`prior = []`), and the
[recent-life reading](EXPERIENCE.md#reading-the-agents-own-record) carries the
user's exchanges to it. The lineage's
members are the user's other conversations at those same doors, by the same
test; not archived. Slack stays its own conversation, read and replayed alone. The turn's own conversation replays whole.
Another conversation gives one run at a time: an exchange (the user's question
and every row carrying the same run id, through that run's answer) or what the
agent said there unasked (a run with no question, through its last words to the
user: a notice it posted, what it said on waking, its word after a card). A run
is taken only on positive evidence: at most one question, spoken by the user at
the user's own door and steered by no one untrusted, and the agent's words in
the same run steered by no one untrusted; nothing else of that conversation
enters, and the same run is taken once, the turn's own conversation first.
The agent's mind stream gives its thoughts the same way, one run at a time: a
thought the agent opened itself, whose settled record names no one who steered
it, that ended in words of the agent's that replay, from what woke it through
those words; a thought that ended without words, or whose record of who steered
it is missing, gives nothing. A night that dreamed ends in such a thought: it
opens on the night's dreams alone and asks what stays, so the dream enters the
lineage in the agent's own words. A dream is made only of exchanges no one
untrusted steered (`ConversationHistory.unsteered`, the same rule that keeps
a steered run out of the lineage; an exchange's steering is read from every
row, a reply with no text included). A thought's opening is the agent's own, never the
user's: the recall query and a referential follow-up's search of the earlier
conversation read the user's last exchange (`usersLastExchange`: the user's last
words, then the latest words of the agent's the user could see after them in the
user's own conversation, the answer or a later unasked message there; a row with no
session id belongs to the turn's own conversation), so no row of the mind stream,
neither a thought nor the agent's answer to it, takes the user's place, and an
earlier one found by search is labelled `[thought]`. The mind stream is read for its thoughts only: it is not
one of the conversations whose last request holds the history window, and its
readings do not move the recent-life boundary of a turn with the user. A
question passes `ConversationHistory.continuityBinding` as the local operator or
as the saved Telegram owner in the private chat; tool rows enter only as rows of
a taken run, and a card, whose run holds no words of the agent's, never enters.
A run is named by a nonblank run id, and a run holding a row whose role is none
of user, assistant, tool or runtime is not taken. A unit ends at the agent's
last words in its run. The stamp is evidence only on a row written by the turn
that produced its words: a row that mirrors an answer produced in another
conversation (`answerFor`) carries its deliverer's stamp, so its run is not
taken, and a scheduled `say` is posted under the steering of the step that set
it. The lineage shows verbatim only words exchanged at the
user's own doors and the agent's own unsteered thoughts, to the user's turn; it
widens no one's view.

Members are read newest first through the same reader as the conversation's own
transcript, until the lineage already read after a member's last message reaches
`SessionStrand.reach` (1,000,000 projected characters). Each conversation's
settled exchanges are counted from the newest end only as another member
comes into reach. Counting stops at the limit and leaves every exchange whole.
One instant is taken
before the first member is read; an exchange answered after it waits for the
next request. Exchanges merge by the recorded time of their answer (then
conversation, then row order), and the current run's rows stay last. Because an
exchange joins the lineage only once it is answered, and every new one is
answered after those already there, the lineage only grows at its end: the
provider's cached prefix of one conversation's request is the prefix of the
next, in whichever chat the user speaks. Regeneration selects the conversation's
own history before the original question and takes from other members only
exchanges answered before that question's recorded time. Each row keeps its own
`id` and `sessionId`. A member transcript that cannot be read, a member the
conversation list says has messages whose transcript is missing, an answer with
no readable recorded time, or a regenerated question with none, fails the turn
exactly as the conversation's own unreadable transcript does
(`transcript_unavailable`, a repair owed naming that transcript). A turn that
becomes steered partway keeps the lineage it already holds, as it keeps its own
conversation's history; its later rounds stop adding recent-life words, as
today. `history.strandConversations` in `context.history.summary` and
`context.history.fit` counts the user's conversations that gave at least one
replayed row; the mind stream is not counted.

What the lineage carries is what reached the model, not what was woven. The
history is held at the route's boundary as it is assembled, before anything
reads it. The request finds the saved whole-turn boundary on the original
rows before joining messages. It keeps those rows available for
earlier leads. The replay shares the held identities with receipts and leads.
Only a request that needs a further cut measures each row for the half-budget
checkpoints, still from the beginning of the transcript. Each later fit that
moves the boundary carries that forward. An
exchange the lineage took counts as carried (`SessionStrand.Lineage.units`) only
while a row of its run is in the request, as a retained row, in the receipt
strip or as an earlier lead; carrying is tracked by run, never by a row's
message identity, which another conversation can share. Recent life and recent acts leave out only what is
carried, so an exchange or thought the fit released is theirs to show again
under their own limits and boundaries; it never brings released rows back into
the history. A budget cut in a turn's own rounds narrows what later rounds'
recent-life words leave out; the opening's were read before it.

For a lineage-reading turn the held boundary reads the usage receipt of the
turn's conversation and of every contributing conversation and keeps the one
written last for the route; each conversation still writes its own. The chat
call is built once per round with the lineage's key as its cache scope, so the
request's measurement and its send, the provider cache scope and the
whole-request replay all use it, and the cache follows the user across chats.
Admission, steering, the checkpoint, the reply route, the Face's transcript and
chat list, `chat.search`, the session directive, the user eye and private
working memory stay per conversation. A preview of an opening (`turn.assembly`)
decides person continuity on the calling turn before it takes another door's
surface.

## The conversation is held

`ContextBudgetPolicy` sets the input budget to the lesser of 200,000 tokens
and the physical input limit, which is the model window minus the response
allowance, floored at zero. `agent.introspect` reports it as the context window's
`effective_tokens`, beside the native window. Neither inactivity nor the age of a transcript
row drives selection.

A half-budget cut holds. A turn that will call the model resolves its boundary
once, as the history is assembled and before anything reads what it carries,
and every fit of that turn (`SessionRequestFit.held`) starts from that same
resolution: where the conversation's last request on this route began its
history, the `historyContextWindow` in the session's usage receipt (for a
lineage, the one written last among its conversations), or the boundary this
turn already holds, whichever is later, moved forward to a whole-turn boundary.
A receipt another conversation publishes later in the turn does not move it, so
nothing recent life already left out is released before the send. An unreadable
receipt fails the turn when it prepares its first model call; a turn that never
calls the model, and a launch rehearsal, never read it. A boundary at the question being regenerated
means all history before it was released. A regeneration of a persisted
question publishes its receipt like any turn. A changed provider or model, or a
boundary row no longer in the selected replay, voids it and the fit starts from
the whole selected history. History that fits stays at that boundary; earlier history
is not restored. A full release is different: it holds for the rest of that
turn's rounds only, its window is empty (`0:`), and the next turn fits fresh
from the whole selected history, so a passing oversized result never leaves a
conversation without verbatim history. Standing helpers refresh their prefix
record when a round moves the boundary, so the receipt names what was sent.

`SessionHistoryTail` computes whole-turn boundaries and checkpoints from
cumulative projected row sizes past that boundary: one at each half budget
crossed, then one releasing the whole residual replay, never a slide of a few
turns. For a saved usage receipt matching the
selected provider and model, `LLMCallTraceRecorder` checks its schema and
session before `SessionContextMeasurement` uses its characters-per-input-token
ratio. It labels the uncalibrated 2.5-characters-per-token reading as an estimate.
Only when the request exceeds the input budget does `TurnRunner` advance: it
uses the history size from that request measurement to skip checkpoints
whose retained row bodies cannot fit beside the non-history
request, then measures eligible suffixes, ending at empty history if no
suffix fits. That boundary then holds through the turn's later rounds and,
unless it released everything, later turns. A run's rows, including tool calls
and their results, stay together even when another user row arrives during the
run. A standalone `inline_interaction` tool row without a tool invocation ID
stays in its original exchange. Its saved run ID links it to the continuation.
The replay boundary uses the continuation's own rows to locate that run. This
also applies to previously saved cards. Fitting resolves the saved boundary
against the current rows, so a cut already saved at a later row still holds.
The cut belongs to the request; the transcript keeps its rows.

`SessionContextMeasurement` checks the physical limit for refusal.
`TurnToolResultPointers` can replace eligible results with durable pointers
to fit that limit. See [Turn resilience](TURN_RESILIENCE.md) for failure and
receipt behavior and [canonical data paths](canonical_data_paths.md#conversation-transcripts)
for persistence.

## Older words are reached: leads

`ConversationPrefixSeeding` recomputes receipts for each measured suffix.
`ChatTranscriptEvidenceRendering` considers the newest eight
invocation receipts, excludes replayed rows and bounds the strip to 5,000
characters of receipt entries, with up to 1,200 per entry. A history cut can
make a previously replayed receipt eligible for the strip.
`SessionHistoryPromptRenderer` offers up to four earlier leads, excluding
replayed rows and receipt-strip rows. Each lead carries a `context.expand`
locator with an excerpt capped at 400 source characters.

On first use, a rendered row keeps its search token count and term
frequencies. Replays that reuse that row share the counts. A newly rendered
row starts without counts. Each new selection applies the current exclusions
and query terms and ranks the remaining rows again with BM25.

`SessionReplaySpec.EarlierLeads` keeps one selection for the checked rows,
query, history limit and budget captured together. Reading what the request
carries, preparing it and sizing it share it only while the exact union of replayed and receipt-strip
identities matches the last selection. A changed union replaces it, even
when the row count is unchanged. A new replay starts empty. Each
`context.history.fit` reports cumulative `history.leadRenders`,
`history.leadReuses` and render time in microseconds (`history.leadRenderUs`)
when the replay selects leads. These totals include empty results.

## What the turn has read is held

Within a turn, what already reached the agent is held: the opening packet, what
came to mind during the work, an association whose complete expansion reached the
model, and the memory it deliberately read (a `memory.recall` hit or an exact-id
page delivered whole). Mid-turn recollection
never presents any of that again in the same turn, and a deliberate read spends
none of its allowance. A standing agreement comes first when it meets the
occasion and clears the same rest requirement as other memories. Repetition
without pursuit and a statement already in the delivered stable instructions
raise that requirement mid-task. [Recall into a turn](MEMORY_SYSTEM_MAP.md#recall-into-a-turn)
owns the rule.
