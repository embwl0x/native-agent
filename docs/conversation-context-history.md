# Conversation context history

This answers what the model sees on the current turn, which earlier exchanges
stay in the request, and how the agent reaches evidence outside that replay.

## A moment's context is sent once

`ConversationPrefixSeeding` builds stable system material, held history and
the current user turn. Fresh context, when present, leads the current user
words. Consecutive user content can share a wire message.
`SentTurnContext` records the public block, route (`model` and `provider`)
and the exact model-facing `userText` in the user row's `metadata.sentTurnContext`.
The transcript's `content` remains the user's speech. Private working-memory
text stays outside that metadata; the public block is evidence for that moment
and is omitted from later replay. Saved-plan sizing reads the saved block
and checks the route.

On resident turns, `SwiftNativeTurnEngine` owns the metadata write beside the
provider call. The write is joined at the dispatch boundary, including when
the turn ends early. Helpers persist through `StandingBotSession`. When
metadata cannot be saved, `SentTurnContext` reports the failure, dispatch uses
the in-memory seed, and later replay can use the transcript's speech.

## The exchange and its time

`SessionHistoryMessages` admits the selected transcript when history is enabled.
Positive history limits enable admission of all replayable rows; nonpositive
limits disable it. Regeneration selects history before the original question
when its row ID is supplied and can exclude the replaced run.

`SessionHistoryPromptRenderer` projects each row. A user row uses saved
`userText` when present; other rows use the stored words or their receipt
projection. The renderer applies redaction, strips protocol debris from
assistant prose, and includes recorded speaker and attachment markers.
Replay uses attachment words and markers. Image pixels belong to the live
input. User rows carry their recorded time
when readable. Consecutive rows with the same role form one text block.
`ConversationPrefixSeeding` gives providers this sequence; provider cache
reuse depends on the provider and the resulting request.

## The conversation is held

`ContextBudgetPolicy` sets the input budget to the lesser of 200,000 tokens
and the physical input limit, which is the model window minus the response
allowance, floored at zero. Neither inactivity nor the age of a transcript
row drives selection.

`SessionHistoryTail` computes whole-turn boundaries and half-budget checkpoints
from cumulative projected row sizes. `SessionContextMeasurement` uses the
matching provider receipt's characters-per-input-token ratio when available
and labels the uncalibrated 2.5-characters-per-token reading as an estimate.
`SwiftNativeChatOrchestrationClient` skips checkpoints whose retained row
bodies cannot fit beside the non-history request, then measures eligible
suffixes. It can try the remaining whole-turn boundaries after the last
half-budget checkpoint, including empty history if no suffix fits.
A turn's rows stay together even when another user row arrives during its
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
