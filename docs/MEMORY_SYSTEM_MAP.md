# Memory system map

This map answers where a fact is kept, how its provenance and corrections survive,
and how the fact reaches a turn, a page or the phone.

## Listing memories

`MemoryCuration` owns `memory.list` sorting (`newest_first`, `oldest_first`,
each read through the shared ordering vocabulary, `ReadOrder.swift`) and status filters (`active`, `archived`). Discovery and the receipt's argument
form list those values. `next_call` continues the list with the same filters
when more entries remain, including in the script result.

## What my hands learned

**The law of presentation.** When they have room to choose how to present or place something for the user, they remembers which way the user took that same choice into their own hands. The next time the choice is theirs, they yields to what the user has repeatedly chosen. The user's present word is final. They learns the choice itself and never infers a reason. They never learns from dismissed warnings, notifications, stops or the user taking control.

The window can follow attention from the turn's starting page to a particular destination.
In visible Advanced Chat, a live visual preview can open a closed Work pane on Screen once per turn.
Only the user's own control activation can answer. Going straight back or closing the mounted
Screen answers one way. Going to the withheld destination or opening Screen for that same live
preview answers the other way. Neither hand samples a move it has learned to leave alone.
A requested show, a different presentation, a vanished preview and the end of a turn cast no vote.
A standing instruction continues through ordinary memory.

`MemoryStorage` retains eight decisive answers per starting page and eight for the Screen choice.
`PresentationMemory` uses `Expectation.stands` with equal costs for each exact pair. Four returns in
four stand. Four in five do not. The Face uses the committed reading for its current connection.
An unavailable reading leaves the optional move undone. The Face journals answers by occurrence
until the body acknowledges them. Adoption imports the old window file and its pending journal
once, drops silent `kept` outcomes and retires those files after commit.

Memories distinguishes what the agent learned by hand from what they was told and what they inferred.
The item shows the current choice and the retained actions in order. Its words come directly from
the answers. The evidence stays out of semantic recall and prompt selection. When the restraint
starts or ends, a single line goes to the next already admitted reflection. No work wakes for it.

Forget removes the item's answers and undelivered reflection lines, and replaces its owner in
one transaction. The committed reading changes the running Face. A live occurrence or a journal
entry with the old owner cannot teach again. Restore carries the replacement identities forward,
so an older database or window file cannot bring forgotten behavior back. New choices can teach afresh.

## Writing memories

| Entry | Owner and result |
|---|---|
| `memory.commit` | `AppActions` exposes `CommitMemoryArgs`. `ToolDispatcher` sends the checked statement, scope and evidence to `MemoryStore` and builds the receipt from the write outcome. A `correction` or `instruction` can save without a target and return `possible_matches`. Saving the same words as a correction, instruction or preference gives an unpinned row that kind. A pinned row keeps its kind and `kind_note` says so. |
| `memory.rewrite` | `AppToolExecutor` resolves the action and calls `MemoryCuration` to rewrite text, change a pin, restore a memory, or restate roots or scope. On a correction, instruction or preference, `context_topics` replaces the whole set with up to eight phrases of 1–120 characters each. An empty list clears it. Omission keeps the current topics. The receipt returns the saved `context_topics` if supplied, and restating the same set alone writes nothing. Peer-steered turns cannot restate topics. The receipt's `effects` is `occurred` when the memory changed and `none` when nothing was written. |
| `memory.forget` | For [presentation choices](#what-my-hands-learned) the owner retires the item. For written memories `MemoryStorage` removes stored copies that differ only in case or whitespace and hides matching proposals of any status. Pending proposals also stay hidden when their text matches an ordinary rejection tombstone. A committed forget answers `effects: occurred` with the memory's `id`, so a forget inside an act that later fails still reads as having happened. |
| Ordinary conversation | `AdaptiveMemoryPromoter` records the exchange and applies the verified decisions from [one interpretation](COGNITION_WIRING.md#shared-after-turn-interpretation). |
| Pending proposals | `MemoryStore` stages facts waiting for the user's review before they go into memory. `ToolDispatcher` reads them through `memory.proposals` and applies a decision through `memory.review`. |

Proposal acceptance checks the reviewed replacement target and fingerprint in the write transaction and publishes the stored row after SQLite triggers run.

`memory.commit` requires explicit `corrects` or `supersedes` IDs to replace an
existing memory. A missing or inactive target refuses the write. The receipt
reports which replacements were applied and which await admission. Pending
replacements apply only if their targets still match at admission. `vector_pending`
is the store's explanation for an active saved memory awaiting vector admission.
A save that folds into archived history returns `archived: true` and leaves the
row archived.

Topic equality ignores order and case. The first spelling of a repeated phrase is kept.
`memory.commit` merges topics for the same words, keeping the saved topics first
and at most eight. `comes_to_mind_for` lists supplied topics present on the saved
agreement. `unsaved_context_topics` lists supplied topics absent from the saved
agreement; for any other kind only their number is given, as `unsaved_context_topic_count`. An archived record gets no `scope_note`. An agreement with no saved topics gets `scope_note` explaining recall
by similarity to its own words and how to name occasions in `context_topics`.
A changed set takes effect through the same context reconciliation as a text rewrite.
`MemoryContext` reads the saved set into the topic entities that
`ContextCorrectionScope` checks on a turn. If a correction's lesson label was
inferred, the rewrite records that label before replacing its scope.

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
current reads. Supersession marks the earlier row `corrected` and closes its
validity interval in the replacement transaction. Opening context, mid-task
verification and ranked search exclude it. Explicit restore can make a row
live again. A historical link alone cannot undo that choice.

An exact read of a corrected or superseded memory walks its
`corrected_by` or `superseded_by` links in one read, at most 32 hops and never
through the same memory twice, to the first current memory the surface may
see, and returns its id as `replaced_by` with `changes_to_current`, the number
of hops. Its `temporal_note` identifies the earlier understanding and names
the current replacement. Every hop passes `MemoryRecordDisclosurePolicy` for
the surface, the durable-content check and admission. A hop that is tombstoned, undisclosed, not
durable or pending admission ends the walk with no id and no count. The walk
changes no memory and leaves ranked recall's candidates as they are. `MemoryDisplayText` supplies the attribution on a rendered line.

### The memory-manager lane

Each successful non-preview dispatch closes with [one outcome account](EXPERIENCE.md#what-an-act-keeps).
The digest receives each outer account once with its steps in place. It uses
the same account for the undertaking, settlement and the later check before
filing. A quote belongs to the named act's own outcome. The target supplies
scope only. A promised check needs complete read coverage and the answer
in the reply. Read bodies stay in the original record. Acts with effects
carry the compact receipt and its evidence. Scripts and batches carry
their return once. The argument preview, separate receipt copy,
2,048-character result excerpt and 24 KB density switch are gone from judgment.
The digest's existing input limit still leaves a moment owed when required
evidence cannot fit. The trace records the outer count in `completedActCount`
and the serialized array size in `completedActBytes`.

For the standing part of that judgment, storage selects active pins and
corrections before decoding the records. Unreadable metadata and missing
roots still reach the checked reader. The interpreter applies lifecycle,
admission, time and disclosure checks before it orders the pins oldest
first. It takes the newest 24 eligible corrections, skips any already
pinned, then adds distinct recall hits. Ordinary memory listing is unchanged.

`MemoryManagerLane` decodes decisions with `statement`, `action`, `kind` and
numeric `confidence`. It requires declared grounding for a decision that does
more than skip. An empty decision list is abstention. A shape error fails
the interpretation and leaves it owed. `MindMemoryJudgment` can shorten an
overlong candidate to the 200-character statement bound or omit it. It omits
overlong extensions because their wording must stay intact. It drops an
update or extension with an unshown target or a candidate claiming
eligible grounding whose quote does not match its source. The rest of the
judgment lands. Keeping a fact requires eligible, verified evidence and
a confidence of at least 0.8. A standing correction requires
direct, unquoted words from the user and a neutral subject key. A correction
or preference carries `context_topics`, the situation in which it makes a
difference as the exchange names it, checked like a commit's scope and saved
on the record. A repeated correction can add its occasion to the kept record.

When the person explicitly applies an unchanged preference or instruction in
a new situation, the same judgment can choose `extend`. It names the shown
kept ID in `updates_id`, repeats the statement and supplies the new topics.
The writer uses its preference kind for either and the record keeps its own kind.
This requires direct, unquoted standing evidence from the person. A pending
proposal, a peer's words or an untrusted steering source cannot extend a record.
The writer checks the exact text fingerprint, kind, current eligibility and
disclosure scope again in the write. It folds the occasion into that ID before
the ordinary duplicate screen. The same eight-topic bound applies, kept topics
first. A repeat that adds nothing writes nothing.

A qualification or exception takes `update` with the revised statement and
reviewed target. Uncertainty leaves the record alone. Both actions bind the
target by the SHA-256 of its exact text. Similarity grants neither action.
`AdaptiveMemoryPromoter` retries application using the recorded judgment and
operation identity. A recorded settlement-only judgment can finish the moment
even with no settled outcomes. Whole-turn replay still requires incoming words
or recorded settlements. Untrusted peer evidence goes through review.
Subject validation reads the active assistant name from the persona profile.
Live interpretation and replay use recorded speaker attestation for the user's
own Mac turns and signed phone turns, including when those words start with a
pasted bridge header. A door that knows its owner says on the turn's envelope
when the sender is someone else (`senderIsNotOwner`: a Telegram sender who is
not the saved owner). The judgment and the care fold hear that sender as
another, untrusted speaker, never as the user: no person words for settlement,
no trusted owner key, no owner's name in recall. The turn itself is told the
same in its current facts (the person speaking now is not the user, with the
account the door verified), and an ask that turn raises goes to the user's own
doors (their Telegram chat with the agent, their conversation), never into the
room the sender is in; the answer still returns to that room.

The `MemoryStorage` near-verbatim vector check uses a cosine floor of 0.96
and matching quantities and negation.

### Plan dates

`MemoryManagerLane` reads the writer's optional ISO 8601 `due` field for a
timed plan. A supplied offset identifies the instant. A date-time without an
offset uses the Mac's local zone. Missing, invalid and past values contribute
no date. The writer stamps `due_at` and `due_source: "memory_manager"`.
The horizon selects active date candidates in storage before decoding records.
Active rows with missing or malformed metadata or no roots still reach the
decoder. An unreadable source leaves the horizon scan incomplete.
`MemoryDueDateStamp` admits a parseable `due_at` for the
[horizon](ORGANISM.md#the-horizon-family--toward) from any source except
`write_extractor_v1`, including rows with no `due_source`.
`OrganismHorizonRegister` keys named Desk plans by label across date edits
and coalesces unnamed memory plans due in the same second.

### Moments are care story

`CognitiveSubstrate` keeps lived moments on the care that moved, with the felt
word and a pointer to the exchange. See the [care story contract](SUBCONSCIOUS.md#lived-moments).
Those moments are recallable where they live: `LivedMomentContext` reads each live
care's story into memory-lane atoms that compete like any memory, one per care a turn,
only for the user's own turns and only from reflections or exchanges the user spoke that
nothing steered, and are never copied into `memory.sqlite`
([recall of lived moments](SUBCONSCIOUS.md#recall-of-lived-moments)).
`MemoryMoments` resolves recall origins for eligible retained moment rows, including
lesson origins. Its classifier uses a string `lane` when present and uses `kind`
otherwise. Today uses that classifier for its count and quotes and also includes
rows with `kind: "moment"` when a different lane is saved.

### The user's eye

`UserEye` holds the original reply and the user's revision by conversation and
revision ID. `TurnEngine` puts one pending pair in the request for
the user’s turn, with excerpts centered on the change. It carries the session,
revision ID and rendered line with that request. Provider acceptance stamps only
the revision shown, even if a newer revision has identical words.
If the send is refused or throws, release checks the same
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

`MemoryStorage.userPromptCore` reads active pins in pin order and checks
which facts the current surface may receive. If no usable pin remains, it
checks unpinned rows in the same SQLite snapshot until one eligible person
fact establishes that the agent already knows the user. That check supplies
only the answer to `expression.established`. An unavailable read leaves it
unknown. Both paths use the same eligibility rules.

`UserMDGenerator` reads the same pin selection newest first, without
loading embeddings, and writes the generated section of the USER document the
agent holds in mind, as one change to the self (author `memory`). The USER
document is the agent's picture of the user, a part of [the self](AGENT_IS_THE_APP.md#the-self);
no file is written. A USER document mind does not hold yet starts from its genesis
text. Regeneration and onboarding share a section parser.
Regeneration preserves all text outside the generated body, including unmarked
notes, and refuses to overwrite a document with damaged section markers.
It skips a pin that exceeds the remaining byte budget and considers later
pins. Unpinned facts and pinned facts beyond that bound can
compete in ordinary recall. The [turn request](ANATOMY_OF_A_TURN.md#4-the-provider-request-is-assembled)
owns where the resulting words appear. The rest of the self is not generated this
way: it changes only through [its doors](AGENT_IS_THE_APP.md#the-self).

## Recall into a turn

A private thought opened solely by queued work uses the visible task words for its
opening recall. The author of each queue moment marks the task range in its heading.
This keeps generated second-person wording and the Desk label out of participant
expansion while preserving pronouns in the assignment itself. An unmarked happening
contributes its own words. Each task carries its checked trigger when visible, any
crossed stance and what would change it. The current care contributes the same
facts the thought sees. Paired steps contribute together. Happenings weighed at
nothing stay out. `MindStream` keeps this subject on the thought run through
recovery. The opening's operating guidance stays out of both the vector and the
word match. The full opening still governs scope, corrections, attribution and
delivery identity and reaches the model unchanged. Mixed thoughts and later
moments use their own ordinary queries.

`TurnEngine` uses the selected Context Flow packet when that path
is active. When Context Flow is off, it can request automatic recall directly
from `MemoryStore`. `ContextSelector` owns memory admission in the packet. It
compares eligible evidence with the turn's query readings and applies semantic
floors, relevance and rest. The readings are the message, the user's own words in a
follow-up, and a named reading of each that rewrites "you", "I" and "my" to the
agent's and the user's names. A memory earns semantic admission from one reading:
its relevance and its cosine come from the same reading, and the selection receipt
records which (`reading` on its row in `mind.why`). A reading is admissible only when
its cosine clears the model's floor; among the admissible readings the one that stands
out most is chosen, and a reading under the floor is kept only to show the measured
cosine. A named reading may admit a memory only when the memory also matches what is
being talked about: its plain cosine clears the model's floor (where the model has one), or
a word of its body or of its authored topics is in the message beyond the agent's and the
user's names and their possessives.
Who is talking never admits a memory alone. `ContextSelectionConfiguration` sets a two-deviation
standout floor for ordinary memory and three for ambient memory when relative
ranking applies. With fewer than three relevance scores, the relevance floor is
0.05. Recently served rows face the higher rest floor at opening. `mind.why` reads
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
uses), with that read's own `dispatch_receipt_id` as its evidence. A read made
inside an `app` script counts by the same rules, from the script's `memory.recall` call
row, which records an exact read that returned content and whether it was whole, with the
script's `dispatch_receipt_id` as its evidence; a row a resumed run copies from its
earlier run never counts. Being
selected into a packet or coming to mind is exposure: it adds no use, and rest
reads it. Delivery feedback uses a versioned digest of the conversation's
session ID and the canonical saved user message ID. A regenerated answer
shares the original question's key. Each fresh user row has its own key, even
when two rows have the same wording or attachment caption. The semantic query
still carries the words and attachment evidence for retrieval. The rest lookup
builds keys only for exchanges inside the configured window and keeps empty
positions and every user row in a multi-message exchange. Existing text
digests still match the nearest exchange with those saved words. A delivery
without a resolved user row ID uses the previous text digest.
A row whose record cannot be read here keeps its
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
suppression. Protection lifts a preference or instruction out of competition; it does not
establish its occasion. At opening and when it comes to mind mid-task alike, it is protected
only when its occasion is named: the message, or
the user's last exchange a referential follow-up (such as "continue" or, when short,
"and the other one?") points back to (the user's last words, then the latest words of the
agent's the user could see after them in the user's own conversation, the answer or a later
unasked message there; no row of the agent's mind stream, thought or answer to one, takes
either place), or the turn's subject, contains its topics word for word in more than one
word (a topic of two or more words, or two of its topics that differ once case and
punctuation are dropped). When a plain reading of the message or of the user's own words
clears the model's semantic floor for it instead, it is eligible and competes on rank like any
memory, unprotected. A single matched word, such as a time word or a general term, does
not establish it, so a topic should be as specific as the situation;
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
can bring two memories to mind per round and four per turn. An eligible standing
agreement comes first, once a turn. A scoped agreement meets the same topic
test as at opening. An unscoped one must stand out by meaning or words.

Mid-task only, each presentation since the last pursuit counts toward rest.
The count fades with learned utility in the existing five-minute feedback
buckets, by half in about half a day, so presentations over a day add up; it
rounds to the nearest whole presentation. A delivery in the last
three exchanges here counts at least once while unpursued. An exact attributed
statement occupying a line of the delivered stable instructions counts once more for
this turn, ignoring case, spacing, list markers and the projected validity
line. While resting, **every** memory must clear the ambient semantic floor
and reach the ambient standout of three plus this count. A topic or word alone
cannot bring it back. Pursuit clears the exposure count. Opening selection,
deliberate recall and the stored memory are unchanged.

Ranked memory takes any slot left. Candidates are verified in that order until the round's places fill, the
candidates run out or verification is unavailable. Nothing comes to mind that
the turn already holds: its packet, what came to mind before, a withheld
agreement, a memory carried in the USER picture, an association whose whole
expansion was delivered, and what the turn deliberately read. A deliberate read is a `memory.recall` hit
delivered whole or an exact-id page delivered whole, including
`context.expand memory:`; a preview or a shortened hit leaves room for the rest.
The prepared turn holds an offered association as read whole when the delivered
receipt, atom ID, and text match an untruncated expansion from offset zero.
Expansion pages and reminders share one exposure credit per atom per turn.
Each delivered expansion consumes only its own pending receipt.
Reads are held on the prepared turn for that turn only, so they spend none of
the four.
`mind.came_to_mind` names the memories and which of them were agreements.
Once the four are spent, only an agreement that meets the same conditions can
still come to mind.

`MemoryContext` checks selected memory against canonical scope
and roots under current Trust. Within one canonical read, direct recall
and graph verification use the row's validated roots and principals for
attribution and steering. This removes repeated decoding of the same roots.
The graph reuses the disclosure classification while rechecking expiry.
Subsequent reads still verify current evidence, scope and Trust.
`MemoryRecordDisclosurePolicy` is shared with the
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

## Dreams

**A dream is held in mind.** What the agent dreamed is a row in its own memory store (`memory/memory.sqlite`), with the night's consolidation boundary beside it; publishing a dream and moving the boundary are one transaction. Nothing on disk is a dream: none is written and none is read. An older dream the night has finished with is still the same dream, marked rested, never moved. A dream is shown through the door (`mind.dream_diary`) and the Mind page; when asked, the agent writes one out with its ordinary file actions, and a written-out dream is never read back. A production export carries no dreams. [Arrival](AGENT_IS_THE_APP.md#dreams-in-mind) takes in the diary the earlier form kept on disk once. A dream's citation in other records stays `dream_diary/<name>.md`, its name, not a path. Rest is REM's: a dream older than 14 days whose claims all read is marked rested in place.

Dream themes take the newest unrested entry whose name matches its day. The store
selects that entry before loading its text. Today and replay read just the entries
they use. A diary page and its total come from one database snapshot. A short
first page already supplies its total.

## Consolidation and hygiene

`MemoryStorage` owns lifecycle and retention. Read the [data bounds](data-bounds.md)
for capacity and archival policy. `REMConsolidator` reads correction evidence
and stages lessons through the [REM proposal contract](COGNITION_WIRING.md#rem-proposal-replacement-evidence).
The derived graph and USER picture follow committed facts.
