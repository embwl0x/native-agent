# Memory system map

This map answers where a fact is kept, how its provenance and corrections survive,
and how the fact reaches a turn, a page or the phone.

## Writing memories

| Entry | Owner and result |
|---|---|
| `memory.commit` | `AppActions` exposes `CommitMemoryArgs`. `SwiftToolDispatcher` sends the checked statement, scope and evidence to `SwiftNativeMemoryV2`. A `correction` or `instruction` can save without a target and return `possible_matches`. Replacing an existing row through this action requires explicit `corrects` or `supersedes` IDs. |
| `memory.rewrite` | `AppToolExecutor` resolves the door action and calls `MemoryCuration`, which owns the saved-row rewrite, including pin and roots. |
| Ordinary conversation | `AdaptiveMemoryPromoter` records the exchange and applies the verified decisions from [one interpretation](COGNITION_WIRING.md#shared-after-turn-interpretation). |
| Pending proposals | `SwiftNativeMemoryV2` stages facts waiting for the user's review before they go into memory. `SwiftToolDispatcher` reads them through `memory.proposals` and applies a decision through `memory.review`. |

Use the [memory writing standard](memory-quality.md) for the statement itself.
`MemoryStorage` keeps the statement, lifecycle, time and source fields together.
`MemoryStorage` can save a replacement pending vector admission. It keeps
the reviewed target ID, content fingerprint and own-past restatement flag
for the Trust check at admission. A conflicting or stale review refuses the
replacement. When admission succeeds, the same transaction merges the
target's current roots into the replacement, carries its pin and closes the
old interval.
`MemoryRecordDisclosurePolicy` classifies rows by state, lifecycle, expiry,
persona and allowed surfaces. `MemoryStorage` checks the valid-from bound on
current reads. `MemoryDisplayText` supplies the attribution on a rendered line.

### The memory-manager lane

`MemoryManagerLane` decodes decisions with `statement`, `action`, `kind` and
numeric `confidence`. It requires declared grounding for a decision that does
more than skip. An empty decision list is abstention. A shape error fails
the interpretation and leaves it owed. `MindMemoryJudgment` can shorten an
overlong candidate to the 200-character statement bound or omit it. It
drops a decoded update with an unshown target or a candidate claiming
eligible grounding whose quote does not match its source. The rest of the
judgment lands. Keeping a fact requires eligible, verified evidence and
a confidence of at least 0.8. A standing correction requires
direct, unquoted words from the user and a neutral subject key.
`AdaptiveMemoryPromoter` uses the recorded meaning and operation identity when
retrying application. Untrusted peer evidence goes through review.

`MindMemoryJudgment` decides whether two statements mean the same thing or
whether an update replaces a shown fact. The `MemoryStorage` near-verbatim
vector check uses a cosine floor of 0.96 and matching quantities and negation.

### Plan dates

`MemoryManagerLane` reads the writer's optional ISO 8601 `due` field for a
timed plan. A supplied offset identifies the instant. A date-time without an
offset uses the Mac's local zone. Missing, invalid and past values contribute
no date. The writer stamps `due_at` and `due_source: "memory_manager"`.
`MemoryDueDateStamp` admits a parseable `due_at` for the
[horizon](ORGANISM.md#the-horizon-family--toward) from any source except
`write_extractor_v1`, including rows with no `due_source`.
`OrganismHorizonRegister` keys named Desk plans by label across date edits
and coalesces unnamed memory plans due in the same second.

### Moments are care story

`CognitiveSubstrate` keeps lived moments on the care that moved, with the felt
word and a pointer to the exchange. See the [care story contract](SUBCONSCIOUS.md#lived-moments).
`MemoryMoments` resolves recall origins for eligible retained moment rows, including
lesson origins.

### The user's eye

`UserEye` holds the original reply and the user's revision by conversation and
revision ID. `SwiftNativeTurnEngine` puts one pending pair in the request for
the user’s turn, with excerpts centered on the change. It acknowledges the
delivered ID on provider acceptance. An unreadable pair owes repair.

## Embeddings

`SwiftNativeMemoryV2` supplies the embedding runtime for memory and Context Flow. An
embedding epoch identifies the vector space. `MemoryStorage` tracks row vectors
against that epoch. `EmbeddingModelDownload` owns installing the optional model
distribution, and `NativeContextFlowRuntime` reads the active epoch for query and
source preparation. Compare only compatible vectors. When semantic evidence is
unavailable, follow the [turn's recall-unavailability contract](ANATOMY_OF_A_TURN.md#recall-unavailability).

## Knowledge graph and USER

Call `graph.search` without arguments for entity kinds and counts, plus the
most-mentioned entities the calling surface can read.

`SwiftNativeKnowledgeGraphIndexer` indexes entities and typed relationships
under the [memory writing standard](memory-quality.md). `KnowledgeGraphStore`
holds the graph. Its checked rebuild derives the memory view from the
canonical rows. `UserMDGenerator` derives the bounded pinned USER picture from
eligible identity kinds. It keeps the human preamble between
`UserMDAutogenMarkers` and refuses to overwrite a document with damaged
preamble markers. It skips a pin that exceeds the remaining byte budget
and considers later pins. Unpinned facts and pinned facts beyond that bound can
compete in ordinary recall. The [turn request](ANATOMY_OF_A_TURN.md#4-the-provider-request-is-assembled)
owns where the resulting words appear.

## Recall into a turn

`SwiftNativeTurnEngine` uses the selected Context Flow packet when that path
is active. When Context Flow is off, it can request automatic recall directly
from `SwiftNativeMemoryV2`. `ContextSelector` owns memory admission in the packet. It
compares eligible evidence with the turn's query readings and applies semantic
floors, relevance and rest. `ContextSelectionConfiguration` sets a two-deviation
standout floor for ordinary memory and three for ambient memory when relative
ranking applies. Recently served rows face a higher hurdle. Unavailable required
semantic readings withhold semantic recall with a stated cause.

`MemoryContext` checks selected memory against canonical scope
and roots under current Trust. `MemoryRecordDisclosurePolicy` is shared with the
explicit reader and the surface projections. `NativeAgentEngine` gives `native-memories` separate Mac and iOS packets. The
phone packet is filtered for its surface before the part draws it.
Use [personality evidence and controls](personality-ablation.md) to inspect the
turn's `mind.why` decision and change its presentation settings.

### Spotlight

`MemoryStorage` builds the Spotlight snapshot from canonically eligible
rows. `SwiftNativeMemoryIndexer` records completion only when the canonical
fingerprint still matches the generation it indexed. `SystemSpotlightIndexClient`
passes `valid_to` as native expiration so it applies while the app is quit.

## Consolidation and hygiene

`MemoryStorage` owns lifecycle and retention. Read the [data bounds](data-bounds.md)
for capacity and archival policy. `REMConsolidator` reads correction evidence
and stages lessons through the [REM proposal contract](COGNITION_WIRING.md#rem-proposal-replacement-evidence).
The derived graph and USER picture follow committed facts.
