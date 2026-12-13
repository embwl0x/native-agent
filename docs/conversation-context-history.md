# Conversation context history

This answers what the model sees on the current turn, which earlier exchanges
stay in the request, and how the agent reaches evidence outside that replay.

## A moment's context is sent once

`ConversationPrefixSeeding` builds stable system material, held history and
the current user turn. Fresh context, when present, leads the current user
words. Consecutive user content can share a wire message.
On a route whose cache reuses only an earlier request's whole input
(`ChatGPTTransport.cachesOnlyWholeEarlierInputs`: the ChatGPT sign-in route),
fresh context ends the instructions instead, after the stable system text
(inner stream, private working memory, then the rest), and the current user
words go out exactly as history replays them on the next turn:
`Renderable.replayedUserText` renders both, from the same row and the same
`userText`, and a user message that follows a held user message joins its
text as replay joins it. Standing helpers render their own current row the
same way. Tool rounds only append, so the next turn's input begins with this
turn's first input, except where that input changes and the cache misses once:
after a history cut; on a turn with an image; where consecutive user rows join
into one replayed message; after fitting replaces an earlier tool result with a
pointer; when an authored `model.call` note on the opening effect, or an arrival
admitted before the first call, enters the first input; and when a renamed
contact or a changed time zone re-renders an older row saved without its
`replay` stamp and label. Prefix telemetry and the context snapshot record
this delivery as
`volatileDelivery: instructionsTail` (`userLeadingBlock` elsewhere); the
Context receipt then counts the stable text as system and persona and the
rest of the instructions as fed this turn, once.
On that route a request that carries tools is cached as tools, then input,
then instructions, so instructions behind a grown input are never read from
the cache (measured 2026-12-13). `ChatGPTTransport` therefore sends the stable
system text as the first input item, in the `developer` role, and only the
live tail as `instructions`; a request without tools keeps the whole system
text in `instructions`.
Without tools the route still never reads `instructions` behind a changed
input, and reads input only up to where an earlier request ended. An
after-turn memory judgment whose rules are 8 KB or more
(`MindMemoryJudgment.judgedText`) therefore sends its rules as the first
input item in the `developer` role, then one fixed line, then the evidence as
the next message; when the same rules were not asked alone within 200 seconds
it first sends the rules and that line alone, so the judgment reads the rules
from the cache (measured 2026-12-13: an entry read at 3.5 and at 7 minutes).
On Responses routes (the request carries `instructions`), the `llm.call`
receipt's `component.stablePrefixSHA256` hashes the authored stable segment
and `component.responsesInstructionsSHA256`, present on those routes only,
hashes the transmitted instructions: the live tail alone where the stable
text went out as the first input item, otherwise the whole system text. Anthropic's
marked system blocks and Chat Completions' first system message keep their own
wire hashes, which `PromptPrefixHealthCheck` reads.
`SentTurnContext` records the public block, route (`model` and `provider`)
and the exact model-facing `userText` in the user row's `metadata.sentTurnContext`,
with `replay`: the time stamp and origin label the row was first sent with.
Only a turn that appended its own user row saves `replay`; a regeneration keeps
the question's saved values, and a helper turn that inherited replacement
rows writes no sent context at all.
The transcript's `content` remains the user's speech. Private working-memory
text stays outside that metadata; the public block is evidence for that moment
and is omitted from later replay. Saved-plan sizing reads the saved block,
checks the route and holds the receipt's boundary as fitting does.

On resident turns, `TurnEngine` owns the metadata write beside the
provider call. The write is joined at the dispatch boundary, including when
the turn ends early. Helpers persist through `StandingBotSession`. When
metadata cannot be saved, `SentTurnContext` reports the failure, dispatch uses
the in-memory seed, and later replay can use the transcript's speech.

## The exchange and its time

`SessionHistoryMessages` admits the selected transcript when history is enabled.
Positive history limits enable admission of all replayable rows; nonpositive
limits disable it. Regeneration selects history before the original question
when its row ID is supplied and can exclude the replaced run.
Full reads, prompt replay and bounded transcript reads share the same row
boundaries. LF and CRLF both terminate a saved row.

`SessionHistoryPromptRenderer` projects each row. A user row uses saved
`userText` when present; other rows use the stored words or their receipt
projection. The renderer applies redaction, strips protocol debris from
assistant prose, and includes recorded speaker and attachment markers.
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

## The conversation is held

`ContextBudgetPolicy` sets the input budget to the lesser of 200,000 tokens
and the physical input limit, which is the model window minus the response
allowance, floored at zero. `agent.introspect` reports it as the context window's
`effective_tokens`, beside the native window. Neither inactivity nor the age of a transcript
row drives selection.

A half-budget cut holds. Each fit (`SessionRequestFit.held`, applied before
the opening request is seeded) starts where the conversation's last request on
this route began its history: the `historyContextWindow` in the session's usage
receipt, or the boundary this turn already holds, whichever is later, moved
forward to a whole-turn boundary. A boundary at the question being regenerated
means all history before it was released. A regeneration of a persisted
question publishes its receipt like any turn. A changed provider or model, or a
boundary row no longer in the selected replay, voids it and the fit starts from
the whole transcript. History that fits stays at that boundary; earlier history
is not restored. A full release is different: it holds for the rest of that
turn's rounds only, its window is empty (`0:`), and the next turn fits fresh
from the whole transcript, so a passing oversized result never leaves a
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
skips checkpoints whose retained row bodies cannot fit beside the non-history
request, then measures eligible suffixes, ending at empty history if no
suffix fits. That boundary then holds through the turn's later rounds and,
unless it released everything, later turns. A turn's rows stay together even when another user row arrives during its
run. The cut belongs to the request; the transcript keeps its rows.

`SessionContextMeasurement` checks the physical limit for refusal.
`TurnToolResultPointers` can replace eligible results with durable pointers
to fit that limit. See [Turn resilience](TURN_RESILIENCE.md) for failure and
receipt behavior and [canonical data paths](canonical_data_paths.md#conversation-transcripts)
for persistence.

## Older words are reached: leads

`ConversationPrefixSeeding` recomputes receipts and leads for each measured
suffix. `ChatTranscriptEvidenceRendering` considers the newest eight
invocation receipts, excludes replayed rows and bounds the strip to 5,000
characters of receipt entries, with up to 1,200 per entry. A history cut can
make a previously replayed receipt eligible for the strip.
`SessionHistoryPromptRenderer` offers up to four earlier leads, excluding
replayed rows and receipt-strip rows. Each lead carries a `context.expand`
locator with an excerpt capped at 400 source characters.

## What the turn has read is held

Within a turn, what already reached the agent is held: the opening packet, what
came to mind during the work, an association expanded whole, and the memory it
deliberately read (a `memory.recall` hit or an exact-id page delivered whole). Mid-turn recollection
never presents any of that again in the same turn, and a deliberate read spends
none of its allowance; a standing agreement the work's findings meet comes to
mind first. [Recall into a turn](MEMORY_SYSTEM_MAP.md#recall-into-a-turn) owns
the rule.
