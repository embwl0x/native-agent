# Memory system map

This map answers where a fact is kept, how its provenance and corrections survive,
and how the fact reaches a turn, a page or the phone.

## Listing memories

`MemoryCuration` owns `memory.list` sorting (`newest_first`, `oldest_first`,
each read through the shared ordering vocabulary, `ReadOrder.swift`) and status filters (`active`, `archived`). Discovery and the receipt's argument
form list those values. `next_call` continues the list with the same filters
when more entries remain, including in the script result.

## Writing memories

| Entry | Owner and result |
|---|---|
| `memory.commit` | `AppActions` exposes `CommitMemoryArgs`. `ToolDispatcher` sends the checked statement, scope and evidence to `MemoryStore`. A `correction` or `instruction` can save without a target and return `possible_matches`. A preference, instruction or correction names in `context_topics` when it applies. The receipt returns the topics this save supplied as `comes_to_mind_for`; a save that supplied none gets `scope_note`: it comes to mind when a message comes close to its own words, and naming when it applies in `context_topics` on the save gives it its occasion. Topics saved on the same words merge with the kept record's, distinct and at most eight. Saving the same words as a correction, instruction or preference gives an unpinned row that kind; a pinned row keeps its kind and `kind_note` says so. Replacing an existing row through this action requires explicit `corrects` or `supersedes` IDs. |
| `memory.rewrite` | `AppToolExecutor` resolves the door action and calls `MemoryCuration`, which owns the saved-row rewrite, including pin and roots. |
| `memory.forget` | `MemoryStorage` removes stored copies that differ only in case or whitespace and hides matching proposals of any status. Pending proposals also stay hidden when their text matches an ordinary rejection tombstone. |
| Ordinary conversation | `AdaptiveMemoryPromoter` records the exchange and applies the verified decisions from [one interpretation](COGNITION_WIRING.md#shared-after-turn-interpretation). |
| Pending proposals | `MemoryStore` stages facts waiting for the user's review before they go into memory. `ToolDispatcher` reads them through `memory.proposals` and applies a decision through `memory.review`. |

Proposal acceptance checks the reviewed replacement target and fingerprint in the write transaction and publishes the stored row after SQLite triggers run.

Backup Restore preserves forgotten IDs and anti-relearning tombstones through `MemoryStorage` and removes covered memories from the restored image.
Restoring an individual memory without replacement text checks the reviewed row before embedding and again in the write transaction.
If the row has changed, the restore asks for a fresh review.

Kind backfill validates every row proposal before applying the approval. An absent, empty or invalid row list returns a refusal with no writes.
Each write checks the staged content hash against the current row.

Use the [memory writing standard](memory-quality.md) for the statement itself.
`MemoryStorage` keeps the statement, lifecycle, time and source fields together.
`MemoryStorage` can save a replacement pending vector admission. It keeps
the reviewed target ID, content fingerprint and own-past restatement flag
for the Trust check at admission. A conflicting or stale review refuses the
replacement. When admission succeeds, the same transaction merges the
target's current roots into the replacement, carries its pin, carries its
`due_at` when the replacement names none, and closes the old interval. A replacing
correction, instruction or preference that names no `context_topics` takes the
distinct topics of every target with the same disclosure scope, at most eight.
Bringing memories back from an old store carries their `context_topics` and
`due_at`; an exact duplicate of the same words merges those topics and takes the
date when it has none. At vector landing, the own-past steering check refuses a
restatement when its merged roots name a teller who still steers. The
transaction discards tentative changes and archives the owed row with the
refusal reason. Duplicate-fold provenance errors leave the row owed.
`MemoryRecordDisclosurePolicy` classifies rows by state, lifecycle, expiry,
persona and allowed surfaces. `MemoryStorage` checks the valid-from bound on
current reads. An exact read of a corrected or superseded memory walks its
`corrected_by` or `superseded_by` links in one read, at most 32 hops and never
through the same memory twice, to the first current memory the surface may
see, and returns its id as `replaced_by` with `changes_to_current`, the number
of hops. Every hop passes `MemoryRecordDisclosurePolicy` for the surface, the
durable-content check and admission; a hop that is tombstoned, undisclosed, not
durable or pending admission ends the walk with no id and no count. The walk
changes no memory and leaves ranked recall's candidates as they are. `MemoryDisplayText` supplies the attribution on a rendered line.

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
direct, unquoted words from the user and a neutral subject key. A correction
or preference carries `context_topics`, the situation in which it makes a
difference as the exchange names it, checked like a commit's scope and saved
on the record; a correction repeated in the same words adds the occasion it is
repeated in to the kept record's topics. An update's reviewed target fingerprint is the SHA-256 of the
target's exact text, the same fingerprint acceptance compares.
`AdaptiveMemoryPromoter` retries application using the recorded judgment and
operation identity. A recorded settlement-only judgment can finish the moment
even with no settled outcomes. Whole-turn replay still requires incoming words
or recorded settlements. Untrusted peer evidence goes through review.
Subject validation reads the active assistant name from the persona profile.
Live interpretation and replay use recorded speaker attestation for the user's
own Mac turns and signed phone turns, including when those words start with a
pasted bridge header.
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
lesson origins. Its classifier uses a string `lane` when present and uses `kind`
otherwise. Today uses that classifier for its count and quotes and also includes
rows with `kind: "moment"` when a different lane is saved.

### The user's eye

`UserEye` holds the original reply and the user's revision by conversation and
revision ID. `TurnEngine` puts one pending pair in the request for
the user’s turn, with excerpts centered on the change. Provider acceptance stamps
the matching revision ID. If the send is refused or throws, release checks the same
ID. Both changes serialize with holds in that conversation. Read and release failures owe repair.

## Embeddings

`MemoryStore` supplies the embedding runtime for memory and Context Flow. An
embedding epoch identifies the vector space. `MemoryStorage` tracks row vectors
against that epoch. `EmbeddingModelDownload` owns installing the optional model
distribution, and `NativeContextFlowRuntime` reads the active epoch for query and
source preparation. Compare only compatible vectors. When semantic evidence is
unavailable, follow the [turn's recall-unavailability contract](ANATOMY_OF_A_TURN.md#recall-unavailability).

## Knowledge graph and USER

Call `graph.search` without arguments for entity kinds and counts, plus the
most-mentioned entities the calling surface can read.
Without a text query or entity ID, a filtered graph scan says
`results_has_more`, or returns `partial` with the matches it found when its
50,000-entity bound stops it before it can tell whether more match.
Graph search ordering, recency and `since` use checked `last_seen` values no later
than the query time. Graph views display valid dates and omit malformed values.
A standalone date means midnight UTC.

`KnowledgeGraphIndexer` indexes entities and typed relationships
under the [memory writing standard](memory-quality.md). `KnowledgeGraphStore`
holds the graph. Its checked rebuild derives the memory view from the
canonical rows. A missing graph store retains prior compiled Context relation sources for rebuild.
Compilation reports the read as unavailable, and turn-time verification withholds unverified relations.
`UserMDGenerator` derives the bounded pinned USER picture from
eligible identity kinds. It keeps the human preamble between
`UserMDAutogenMarkers` and refuses to overwrite a document with damaged
preamble markers. It skips a pin that exceeds the remaining byte budget
canonical rows. `UserMDGenerator` derives the bounded pinned USER picture from
eligible identity kinds. Regeneration and onboarding share a section parser.
Regeneration preserves all text outside the generated body, including unmarked
notes, and refuses to overwrite a document with damaged section markers.
It skips a pin that exceeds the remaining byte budget
and considers later pins. Unpinned facts and pinned facts beyond that bound can
compete in ordinary recall. The [turn request](ANATOMY_OF_A_TURN.md#4-the-provider-request-is-assembled)
owns where the resulting words appear.

## Recall into a turn

`TurnEngine` uses the selected Context Flow packet when that path
is active. When Context Flow is off, it can request automatic recall directly
from `MemoryStore`. `ContextSelector` owns memory admission in the packet. It
compares eligible evidence with the turn's query readings and applies semantic
floors, relevance and rest. `ContextSelectionConfiguration` sets a two-deviation
standout floor for ordinary memory and three for ambient memory when relative
ranking applies. With fewer than three relevance scores, the relevance floor is
0.05. Recently served rows still face the higher rest floor. `mind.why` reads
both applied thresholds from the selection receipt and reports recorded
winners, up to eight excluded candidates and the three nearest scored
candidates, with ranks when recorded and `more_withheld` counting additional
withheld candidates. Each named candidate carries its fate as decided:
`protected`, `ranked`, `association`, `withheld` (with its reason), `retold`, `lost_rank`,
`rested`, `not_distinctive` or `below_floor` (a measured cosine at or under the
model's floor). One memory takes one row: walking the ranked memories, one whose embedding
is at or over the model's retold mark (cosine 0.9 for `bge-large-en-v1.5`, measured on stored
pairs: at or over it they were the same rule reworded, under it related but different rules)
against a memory already chosen this turn, or one already held when a memory comes to mind
mid-task, is `retold`, held behind that memory (the receipt's `retoldMemory`), and its row
goes to the next. A rank is the relevance, raised to the standout floor (with fewer than
three scores, a missing or zero relevance counts as 0.05), times reachability;
usefulness has no part in it. Reachability (`ContextFeedbackReducer`) rises only
with pursuit, counted once a turn per item: a `context.expand` of an offered
item, or an exact-id memory read that returned content from a source this turn
may read, while live recall is allowed for the turn (the check ambient recall
uses), with that read's own `dispatch_receipt_id` as its evidence. Being
selected into a packet or coming to mind is exposure: it adds no use, and rest
reads it. A row whose record cannot be read here keeps its
fate with the record withheld; it does not hide the lane. Unavailable required
semantic readings withhold semantic recall with a stated cause.
The packet and follow-up nudge render memory ages using the prepared turn's
render clock and time zone.
Delivered recall records access recency in `last_used_at` for capacity retention.
`metadata.recall_count` measures merged evidence.

A standing agreement (a preference, an instruction or an explicit correction)
with `context_topics` is brought in when its situation recurs, without the
similarity contest, as protected context. Disclosure, validity, expiry and
post-selection verification still apply. A scoped correction is admitted
whenever its scope applies, including the personal-question reading and over a
suppression. A preference or instruction is admitted only when the message, or
the two recent turns a referential follow-up points back to, contains one of
its topics word for word, so a topic should be as specific as the situation;
the agent's and the user's own names are dropped as topics. It is not admitted
when suppressed or already carried in the USER picture. `ContextSelector`
admits at most eight, most recently updated first, within half the packet room
left after other protected context; one over that limit or allowance, or not
eligible this turn, is withheld for the whole turn (ranking, associations and
mid-turn recollection) and `mind.why` names the reason. It never fails a turn.
Outside its scope an agreement is not injected; an unscoped one competes like
any memory.

During the turn, what its acts found (the fresh lines of a round's successful
results, an action's own result whether the door returns it folded or wrapped)
can bring memory to mind: two a round, four a turn. A standing agreement the moment
meets comes first, once a turn: a scoped one when its topics appear in those
lines by the same test as the opening, an unscoped one when the moment touches it
(over the ambient floor or by its words) and it is not resting. Ranked memory takes any slot
left; candidates are verified in that order until the round's places fill, the
candidates run out or verification is unavailable. Nothing comes to mind that
the turn already holds: its packet, what came to mind before, a withheld
agreement, a memory carried in the USER picture, an association whose whole
expansion was delivered, and what the turn deliberately read. A deliberate read is a `memory.recall` hit
delivered whole or an exact-id page delivered whole, including
`context.expand memory:`; a preview or a shortened hit leaves room for the rest.
Reads are held on the prepared turn for that turn only, so they spend none of
the four.
`mind.came_to_mind` names the memories and which of them were agreements.
Once the four are spent, a later fresh moment still brings an agreement to
mind and nothing else: on the installed app the allowance was reached in three
turns of a day and half of what it kept out were agreements.

`MemoryContext` checks selected memory against canonical scope
and roots under current Trust. `MemoryRecordDisclosurePolicy` is shared with the
explicit reader and the surface projections. `NativeAgentEngine` gives `native-memories` separate Mac and iOS packets. The
phone packet is filtered for its surface before the part draws it.
Use [personality evidence and controls](personality-ablation.md) to inspect the
turn's `mind.why` decision and change its presentation settings.

### Spotlight

`MemoryStorage` builds the Spotlight snapshot from canonically eligible
rows. `MemoryIndexer` records completion only when the canonical
fingerprint still matches the generation it indexed. Each item carries the
memory's kind as its keyword. Launch and Memory diagnostics use the same marker
check. At launch a missing, mismatched or unreadable marker rebuilds the index:
the marker is removed, the domain deleted and the snapshot indexed again. Diagnostics show **Unavailable** when the canonical
snapshot or the generation marker cannot be read.
`SystemSpotlightIndexClient` passes `valid_to` as native expiration so it
applies while the app is quit.

## Consolidation and hygiene

`MemoryStorage` owns lifecycle and retention. Read the [data bounds](data-bounds.md)
for capacity and archival policy. `REMConsolidator` reads correction evidence
and stages lessons through the [REM proposal contract](COGNITION_WIRING.md#rem-proposal-replacement-evidence).
The derived graph and USER picture follow committed facts.
