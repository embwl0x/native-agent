# Memory system map

Where a fact is kept, how its provenance and corrections survive, and how the fact
reaches a turn, a page or the phone.

## Listing memories

`MemoryCuration` owns `memory.list` sorting (`newest_first`, `oldest_first`) and status
filters (`active`, `archived`). Each row gives the words and a dated attribution in
`provenance`, counting extra sources. Set `include_roots` to true for the full
`roots` on each row, including archived entries. Exact reads, saves and rewrites
give those roots directly. `next_call` keeps the filters and source detail.
The count and page share one snapshot. Only selected rows need their text
and evidence read, and the page uses the metadata already read for the count.

## What my hands learned

**The law of presentation.** Where the agent has room to choose how to present or place something for the user, it remembers which way the user took that same choice into their own hands, and next time yields to what the user has repeatedly chosen. The user's present word is final. The choice itself is learned, never a reason, and nothing is learned from dismissed warnings, notifications, stops or the user taking control.

In visible Advanced Chat, a live visual preview can open a closed Work pane on Screen once per turn.
Only the user's own control activation can answer. Closing the mounted Screen answers one way.
Opening Screen for that same live preview answers the other way. The hand does not sample a move
it has learned to leave alone. What the agent works on stands beside the talk without a choice to
learn: a pane the user closes stays closed for that turn.
A requested show, a different presentation, a vanished preview and the end of a turn cast no vote.
A standing instruction continues through ordinary memory.

`MemoryStorage` retains eight decisive answers for the Screen choice.
`PresentationMemory` uses `Expectation.stands` with equal costs for each exact pair. Four returns in
four stand. Four in five do not. The Face uses the committed reading for its current connection.
An unavailable reading leaves the optional move undone. The Face journals answers by occurrence
until the body acknowledges them.

Memories distinguishes what the agent learned by hand from what it was told and what it inferred.
The item shows the current choice and the retained actions in order. Its words come directly from
the answers. The evidence stays out of semantic recall and prompt selection. When the restraint
starts or ends, a single line goes to the next already admitted reflection. No work wakes for it.

Forget removes the item's answers and undelivered reflection lines, and replaces its owner in
one transaction. The committed reading changes the running Face. A live occurrence or a journal
entry with the old owner cannot teach again. Going back to a copy replaces the current owner
only when evidence from the same history names that owner's memory ID as forgotten. A stale
replacement from another Mac leaves choices learned under a newer owner intact.

## Writing memories

| Entry | Owner and result |
|---|---|
| `memory.commit` | `AppActions` exposes `CommitMemoryArgs`. `ToolDispatcher` sends the checked statement, scope and evidence to `MemoryStore` and builds the receipt from the write outcome. A `correction` or `instruction` can save without a target and return `possible_matches`. Saving the same words as a correction, instruction or preference gives an unpinned row that kind. A pinned row keeps its kind and `kind_note` says so. |
| `memory.rewrite` | `AppToolExecutor` resolves the action and calls `MemoryCuration` to rewrite text, change a pin, restore a memory, or restate roots or scope. On a correction, instruction or preference, `context_topics` replaces the whole set with up to eight phrases of 1–120 characters each. An empty list clears it. Omission keeps the current topics. The receipt returns the saved `context_topics` if supplied, and restating the same set alone writes nothing. Peer-steered turns cannot restate topics. The receipt's `effects` is `occurred` when the memory changed and `none` when nothing was written. |
| `memory.forget` | For [presentation choices](#what-my-hands-learned) the owner retires the item. For written memories `MemoryStorage` removes stored copies that differ only in case or whitespace and deletes matching proposals of any status in the same transaction. A saved update to a proposal that is gone retires without blocking later decisions. Pending proposals also stay hidden when their text matches an ordinary rejection tombstone. A committed forget answers `effects: occurred` with the memory's `id`, so a forget inside an act that later fails still reads as having happened. |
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

[Going back to a copy](canonical_data_paths.md#going-back) reads forgets across branches of the
same history, including those another Mac recorded before the chosen copy. `MemoryStorage` applies forgotten IDs, deleted-memory tombstones and presentation
owner replacements to the prepared life. Matching words under another ID in that copy also
retire that ID from context. The arrival names the interval when evidence is
missing. A failed read or write stops the exchange.
Restoring an individual memory without replacement text checks the reviewed row before embedding and again in the write transaction.
If the row has changed, the restore asks for a fresh review.

Kind backfill validates every row proposal before applying the approval. An absent, empty or invalid row list returns a refusal with no writes.
Each write checks the staged content hash against the current row.

A root also keeps whose words the turn had read before the memory was saved (`from`: `mail from …`, `page …`), and its line
says so: "I noticed this on 2026-12-23, after reading mail from …". Words told by the user that stand in what the user said in that
turn are the user's alone and carry no `from`. Any other telling saved in such a turn keeps the name the agent gave and says
what had been read; it does not count as told by the user, nobody is asked, and restating the memory later keeps that root. What the memory manager quotes from the
user's own message stays theirs. A commit can cite `provenance_by:"history:<session>/<id>"` with `told`, without `since` or `roots`.
An exact message or heard turn must identify one unsteered user row in that conversation.
For an opening, the heard record and the row must both attest the user. For a joined message,
the delivery receipt must match the receiving run and conversation. Only the joined row can
attest its own speaker. The entire message must match the committed text after trimming
outer whitespace. The evidence names that original row.
A verified instruction uses that row’s date, so quoting it later cannot displace a newer pin.
An untrusted turn can verify only its own conversation or the turn that opened its current work. A peer's report alone
cannot establish this. For a peer telling with just one possible agent, `teller_note` reports a corrected name.
A claim of `user`, `the user` or `self` never becomes a peer name.

Use the [memory writing standard](memory-quality.md) for the statement itself.
`MemoryStorage` keeps the statement, lifecycle, time and source fields together.
`MemoryStorage` can save a replacement pending vector admission. It keeps
the reviewed target ID, content fingerprint and own-past restatement flag
for the Trust check at admission. A conflicting or stale review refuses the
replacement. When admission succeeds, the same transaction merges the
target's current roots into the replacement, carries its pin, carries its
date and plan words when the replacement names none, and closes the old interval. A replacing
correction, instruction or preference that names no `context_topics` takes the
distinct topics of every target with the same disclosure scope, at most eight.
Bringing memories back from an old store carries their `context_topics` and
date and plan words; an exact duplicate of the same words merges those topics and takes the
date when it has none. At vector landing, the own-past steering check refuses a
restatement when its merged roots name a teller who still steers. The
transaction discards tentative changes and archives the owed row with the
refusal reason. Duplicate-fold provenance errors leave the row owed.
`MemoryRecordDisclosurePolicy` classifies rows by state, lifecycle, expiry,
persona and allowed surfaces. `MemoryStorage` checks the valid-from bound on
current reads. Supersession marks the earlier row `corrected` and closes its
validity interval in the replacement transaction. Opening context, mid-task
verification and ranked search exclude it. Explicit restore can make a row
live again. A historical link alone cannot undo that choice. Ranked search leaves out what has
expired, except an asked `memory.recall` and the user's search of the Memories page, which find [what is over](#a-memory-that-is-over) too.

A search hit gives the dated attribution and, when its recorded evidence names
both conversation and message, a `history` pointer for `context.expand`.
Opening it checks conversation access then. The pointer alone proves neither
availability nor authorship. Ranking is in the order of the hits. A hit gives
an observation time separately only when it differs from the start of validity.
An exact read checks the stored words, audience, validity, admission and tombstone in one database snapshot
without loading the embedding. For a corrected or superseded memory the agent walks its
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
The digest receives each outer account once with its steps in place. Completion order
names acts and steps across the packet (`a1`, `a2`, …). The agent checks each citation
against the original receipt and uses the same account for the undertaking, settlement and
the later check before filing. A quote belongs to the named act's own outcome. The target supplies
scope only. A promised check needs complete read coverage and the answer
in the reply. The digest's input limit leaves a moment owed when required
evidence cannot fit. The trace records the outer count in `completedActCount`
and the serialized array size in `completedActBytes`.

The judgment is shown the memories it may change: the active pins, oldest first, the newest 24
eligible corrections, the user's nearest twelve [plans](#plans) on the user's own turns, and what recall finds
for the exchange. Each has passed the lifecycle, admission, time and disclosure checks. The memories the turn
itself was shown are asked about only for [what the reply stood on](#what-use-teaches).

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
on the record.

When the user repeats a standing correction, instruction or preference, `restate` names the shown kept
ID in `updates_id` with an empty statement. The writer checks the exact reviewed wording, kind, time,
eligibility and disclosure again. A direct unquoted correction from the user adds one occurrence per
originating message without writing the memory, changing its kind or widening its scope. The occurrence
holds the reviewed fingerprint and the user's evidence. Pending proposals cannot be restated.

The same judgment can name the specific earlier act or delivered answer the user challenges in
`against`. It sees distinct excerpts from the last four earlier meetings with the user in this conversation,
under the same steering checks, in up to 520 characters. The link keeps the result and turn IDs,
the part and version when known, and whether recall delivered that agreement before the result where
recorded. Delivery is measured at the opening actually sent, delivered reminders and whole reads.
Missing records leave delivery unknown. An unlinked correction still stands and charges no part.
See [surprise](SURPRISE.md) and [meetings](HABITS.md#h3--keep-what-repeats-not-what-happened-once).

When the user explicitly applies an unchanged preference or instruction in
a new situation, the same judgment can choose `extend`. It names the shown
kept ID in `updates_id`, repeats the statement and supplies the new topics. The answer
says `preference` for either, and the record keeps its own kind.
This requires direct, unquoted standing evidence from the user. A pending
proposal, a peer's words or an untrusted steering source cannot extend a record.
The writer checks the exact text fingerprint, kind, current eligibility and
disclosure scope again in the write. It folds the occasion into that ID before
the ordinary duplicate screen. The same eight-topic bound applies, kept topics
first. A repeat that adds nothing writes nothing.

A qualification or exception takes `update` with the revised statement and
reviewed target. Uncertainty leaves the record alone.

When the exchange says that what a shown kept memory states is over and nothing new takes its place, the answer is `ended`,
with the exact words that say so. The words come from a trusted speaker or the agent's own reply; a correction,
preference or instruction ends only by the user's own words, and a pending proposal cannot end.
[A memory that is over](#a-memory-that-is-over) says what that does. All three actions bind the
target by the SHA-256 of its exact text. Similarity grants none of them.
`AdaptiveMemoryPromoter` retries application using the recorded judgment and
operation identity. A recorded settlement-only judgment can finish the moment
even with no settled outcomes. Whole-turn replay still requires incoming words
or recorded settlements. Untrusted peer evidence goes through review.
Subject validation reads the active assistant name from the persona profile.
Live interpretation and replay read the message’s `MessageAttribution`. The
admitting door identifies the user, another account, a contact, a helper, the
agent’s own words or work, or an unknown speaker. Only an older bridge record
without attribution can take a speaker from a message header. Slack accounts
include the workspace. Telegram identifies the user only when the configuration
establishes a single owner. Other accounts and unknown speakers are untrusted.
Observation, pronouns in recall, corrections, settlement and saved evidence all
use that identity. The root keeps the teller’s key and a name when available,
such as “Dana on Slack”. The steering principals in `through` remain separate.

Approval routing still follows the envelope. For a Telegram sender known to
differ from the owner (`senderIsNotOwner`), an ask goes to the user’s own doors
and the answer returns to the sender’s room.

Only the same words are the same memory (`MemoryStorage.sameWordsKey`): every letter, digit and sign, apart from
letter case, spacing, typographic quotes and the punctuation at the very end. Admission, proposals and matching
against a rejection all use this one key, and anything else is kept as its own memory. A proposal at 0.96 cosine or
closer to a compatible rejection or forget vector still goes through, and its card says so in one line.

Forget keeps the item IDs, date, a case and spacing fingerprint for deletion and the same-words
fingerprint for refusing repeats. A new forget record keeps no words; one from an earlier version keeps what it held. A saved vector can flag a
near match without quoting it. A change of embedding model cannot recreate that vector.
Preparing a copy to go back to removes matching proposals and brings the forget records in without words. Original conversations, operation records and existing backups are separate.

### A memory that is over

A memory is over when its `valid_to` has passed (`MemoryEnding.swift`). Its words are never changed. `ended` in its metadata keeps
who said it is over, in which words and in which message. It leaves the opening, mid-task recall, the USER picture, the graph,
the horizon, Spotlight and the dream's reading. An asked `memory.recall` still finds it beside the current ones and says when it
ended (`ended`), and so does an exact read. `memory.list` shows it under `archived` with `memory_status` `ended`.
The Memories page keeps it where it was, as ended, with **Take back**. That is `memory.rewrite` with `restore`, the same for the agent:
it clears `valid_to` and the saved ending, and the memory is current again.

Three things end a memory, each by the agent's own judgment: the after-turn answer `ended`, what comes in and ends a [plan](#plans), and the night. A dream is shown up to
twelve goals no turn has touched in three weeks (`QuietGoals.swift`), longest untouched first, each under a key bound
to its text. Touched means kept, changed, shown to a turn or found by a search. For each the agent says whether it still holds and why. One that holds counts as
touched, so the next nights leave it alone. One that does not is ended with that sentence. One it leaves out stays as it is and is
shown again. The app ends nothing by itself.

### Plans

What the user says they will do on a named day is a memory, errand or not: "I'm calling the bank tomorrow" is on no
calendar. So is what they say they expect, wait for or count on, with a day or without: "I'm still waiting for Dana to
write back". What they merely mention is not. The after-turn judgment gives it kind `schedule` and `plan`: `on`, a day
(`YYYY-MM-DD`) or an ISO 8601 local date-time, or null when they gave none; `words`, the thing alone; `ends`, what will be
true once it is over, in their terms; and `move`, who has to act next, `user` or the name they gave. Each of the three is
one line of at most 60 characters. Only what was said counts, never a wish, a guess, the agent's own undertakings or a
reminder they asked for. An unreadable `plan` sends the answer back; a plan whose day was already over when it was said is
dropped.

The writer stamps `due_words`, `plan_ends`, `plan_move` and `due_source: "memory_manager"`, and with a day also `due_at`, and
`valid_to` at the end of that day, so the memory reads as past from then. A plan without a day never lapses by the clock: it
ends by what ends it, by the user, or by being replaced. The evidence beside it says who said it, when and in which message.
`due_at` as a day means the whole day. `MemoryDueDateStamp` reads any source except `write_extractor_v1`, and rows without
`due_source`; a dated memory without `due_words` goes by its statement, and one without `plan_ends` is ended by its words.

What comes in from the world is [held against](SUBCONSCIOUS.md#what-someone-is-counting-on) the user's standing plans. One it ends is ended
with the words that ended it, who said them and the record they came in (`ended`), and **Take back** opens it again. One it breaks
stands and says so the same way (`broke`), and the agent gets a thought about it. A quote keeps its source
index in the arrival. For Mail, the first page of exact memory recall in a trusted turn offers `read_original`
through `mail.recent`. The body stays in Mail until requested. An old group without spans has no attributed link.

`MemoryStorage.standingPlans` is the one read: active, admitted, not ended, its day, if it has one, not over. Today shows the user's
plans for the day beside calendar and reminders, and under **What you're counting on** those without a day, those something broke, and
those something ended today, with its words; a row opens the letter that did it, or else the message they said it in. The
[horizon](ORGANISM.md#the-horizon-family--toward) keys each dated one by its words. The after-turn judgment is shown the nearest
twelve in every conversation of the user's, so a changed plan updates the one kept. Nothing here speaks: a
reminder is made only when asked for.

### Moments are care story

`CognitiveSubstrate` keeps lived moments on the care that moved, with the felt
word and a pointer to the exchange. See the [care story contract](SUBCONSCIOUS.md#lived-moments).
Those moments are recallable where they live: `LivedMomentContext` reads each live
care's story into memory-lane atoms that compete like any memory, one per care a turn,
only for the user's own turns and only from reflections or exchanges the user spoke that
nothing steered, and are never copied into `memory.sqlite`
([recall of lived moments](SUBCONSCIOUS.md#recall-of-lived-moments)).
`MemoryMoments` resolves the exchange a retained moment row came from. Its classifier uses a string `lane` when present and uses `kind`
otherwise. Today uses that classifier for its count and quotes and also includes
rows with `kind: "moment"` when a different lane is saved.

### The user's eye

Mac Revise saves `DraftRevision` on the message the user sends. The answer ID
identifies the source. Its version is the SHA-256 of the visible Markdown the
editor opened, trimmed and redacted. The row keeps that draft because an answer
can be replaced and its rendered Markdown can differ from the stored prose.
The message body holds the user's edit.

The [turn reading](ANATOMY_OF_A_TURN.md#4-the-provider-request-is-assembled)
compares the two passages. Unchanged words belong to the draft. The agent
takes a factual correction as a fact and can keep competing readings of a
writing choice until another choice distinguishes them. For after-turn
judgment only inserted word runs are quoted, excluding identified moves.
An edit as a whole cannot attest to a direct request or a verbatim memory.
An old row without the field reads as before. Nothing consults a pending
revision file or stamps a revision separately from the message.

## Embeddings

`MemoryStore` supplies the embedding runtime for memory and Context Flow. An
embedding epoch identifies the vector space. The model's own digest in it is kept beside the
compiled model for as long as every file of the model keeps its stamp. `MemoryStorage` tracks row vectors
against that epoch. `EmbeddingModelDownload` owns installing the optional model
distribution, and `NativeContextFlowRuntime` reads the active epoch for query and
source preparation. `ManagedEmbeddingProvider` shares one activation prediction per Core ML load.
Only a usable vector makes the provider resident and available to derived readers. Launch still tells the
action index. Doctor joins a load in progress and makes a fresh prediction on a resident provider.

A text longer than the model sees has a vector for each passage in `memory_passages`. The best passage
ranks the memory, and the memory still takes one place. On a write the loaded tokenizer records the expected
passage count beside the embedding after supersession sets the final validity, including on a folded duplicate.
Zero means the whole text fits. A missing count, including on an older
row, means unexamined. An overflow with no split stays unresolved. A rewrite, a change of epoch or a loss
of eligibility clears the count and slices together. Forgetting removes both with the memory.

Convergence reads text only for unexamined memories, changed split rules and incomplete passage sets.
It checks existing slices against the split and repairs missing or damaged sets. A count or rule change
alone leaves the recall revision untouched. Compare only compatible vectors. When semantic evidence is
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
under the [memory writing standard](memory-quality.md). Each batch of memory changes signals one check
against the canonical rows. Changes during a check share the next pass. A changed extraction fingerprint
rebuilds the memory view. `KnowledgeGraphStore` reads recalled facts together and checks their validity
and audience in the same snapshot. Opening an entity also reads its relationships. Memory titles and summaries
come from the statement, with the kind kept separately. The system tags joined names in context, including at
the start of a sentence. Its grammar replaces English stopwords and lists of allowed name particles. Short names
in uncased scripts pass the acronym check. Tagging still depends on the system's language support.
Graph lookup ignores accents, character width and case from the substring index through ranking. The requested spelling earns
extra weight. Entity identity ignores case and canonical Unicode composition, keeping different accents distinct.

The exchange judgment can give `grounding.person` for a fact. One spelling names a person.
Several mean the user explicitly linked those names or handles. `AdaptiveMemoryPromoter` requires
separate exact spans in the user's recorded words with the source message ID. A recalled fact shows
spellings omitted from the statement alongside it. The other words of the message stay in evidence.

For a connection the agent checked directly, `memory.commit` takes `person` with `provenance: verified`.
The agent names what connects the person in the statement and lists distinct, separate exact spans
of that text, including logins, handles, addresses or numbers. The check is the agent's judgment.
The store keeps the originating turn and requires a direct verified root. A guess, a peer's report
or a shared name supplies no link. A duplicate keeps the original evidence and names. The receipt
says when the requested names were not added.

Each set of linked names belongs to one fact's person in the graph. `graph.search` checks the names
against the disclosed fact in the same snapshot and gives the provenance and `memory_id` for
`memory.recall`. No chain joins different facts. Changing the statement or evidence clears the link.
Replacing, ending or forgetting the fact removes the link from the current graph. Older facts keep
their recorded names. No names are inferred from their words.

A missing graph store retains prior compiled Context relation sources for rebuild.
Compilation reports the read as unavailable, and turn-time verification withholds unverified relations.

`MemoryStorage.userPromptCore` reads active pins in pin order and checks
which facts the current surface may receive. It never searches unpinned
memories to decide whether the user has answered the introduction.
The shipped turn listens for the user's relationship and tone preferences
independently of this read, including when the read is unavailable.
[The self](AGENT_IS_THE_APP.md#the-self) holds the answers.

`UserPicture` reads authored USER text and eligible pins in one snapshot, without embeddings.
The order is pin order, then oldest creation time first, then memory ID. One 6,000-byte UTF-8
allowance covers the heading, preamble, bullet marks, separators and facts. A pin too large
for the remaining room is skipped and later pins still get a chance. Recall recognizes
carried memories by ID. Other memories, including overflow, can compete in ordinary recall.

About you shows the full authored text, the Mac chat selection and which eligible pins did
not fit. The agent's USER read includes the full authored text and the selection for that
surface at read time. A turn keeps its opening selection. With cross-conversation recall
off, only the authored text remains. Memories still holds all pins. No regeneration
runs or writes to the self. Onboarding and reads recognize earlier sections, leaving old
rows and history intact and excluding stored generated bullets from the picture.

## Recall into a turn

A return turn in a [piece of work's own conversation](INTENTIONS.md#a-piece-of-work-has-its-own-conversation)
recalls by the step's own words (the item's title when it has none) and the words of what released its wait, never by the
opening's operating guidance. `MindStream` keeps that subject on the run through recovery. The full opening still governs
scope, corrections, attribution and delivery identity. Other thoughts recall by their own words.

### What comes at the opening

`TurnEngine` uses the selected Context Flow packet when that path
is active. When Context Flow is off, it can request automatic recall directly
from `MemoryStore`. Both paths use the [same choice](SETTINGS.md#my-inner-life) at opening.
With either **An inner life** or **What comes to mind** off, the packet leaves out lived moments and
indirect graph pointers, and direct recall leaves out related names. Matching facts stay eligible.

`ContextSelector` owns memory admission in the packet. It
compares eligible evidence with the turn's query readings and lets a memory come only when it
stands out from the others by more than chance would give. Otherwise nothing comes, and nothing is a good answer:
a place left empty stays empty. The readings are the message with the last exchange beside it, the user's own
words alone, and, for text recognized as English, a named reading of each that rewrites "you", "I" and "my"
to the agent's and the user's names. A memory earns semantic admission from one reading:
its relevance and its cosine come from the same reading, and the selection receipt
records which (`reading` on its row in `mind.why`); among the readings the one that stands
out most is chosen. A named reading may admit a memory only when the memory also matches what is
being talked about: a plain reading of it stands two standard deviations out, or
words of its body, its person's grounded names or authored topics are in the message and say enough together, beyond the agent's and the
user's names.
What a word says is measured, never listed: it says less the more of the stored memories, and of the words
those were drawn from, hold it (`MemoryRecallScoring.rarity`), so what is common in any language counts little.
For both automatic selection and `memory.recall`, a grounded name can match even if the statement
omits that spelling. A name or login also matches by a prefix of at least four characters with a letter among the first four. Only the strongest
match among a person's words and prefixes counts per fact. Other source words contribute only to rarity.
Source words that trigger the secret filter contribute neither matches nor rarity. A match leaves the
fact's disclosure, time and admission rules in force.
Words are cut by the system's word breaker where a language writes no spaces, and marks that change a
word are kept (`RecallLexicalNormalization.words`). Lexical ranking ignores accents and character width.
It uses the English plural rules for English and the system's base forms where available for other preferred
languages. A grounded name also keeps its own spelling for matching. Exact phrases, topic protection and
evidence still use the original words. The last exchange's words ask beside the message's, and
together weigh no more than a short message.
Who is talking never admits a memory alone. The bar is the best that chance gives among as many memories as were
weighed, `sqrt(2 ln N)` standard deviations (`VectorMath.bestOfChance`), and never more than three: most of what replies have stood on
stood just past three.

A lived moment keeps a bar of two, three mid-task. A memory whose own words are in the message (half of the message's
weight, or its whole phrase) comes with that evidence at two. Among fewer than eight a crowd says little: there the bar is two and a
cosine must also clear the model's mark (0.55 for `bge-large-en-v1.5`), and with fewer than three relevance scores the
relevance floor is 0.05. A memory also comes to an ask near one [it has served](#where-it-has-served), and a weaker incidental match can leave its place empty.

`mind.why` reads
the applied bar from the selection receipt, with how far past it a served ask carried a row (`served`), and reports recorded
winners, up to eight excluded candidates and the three nearest scored
candidates, with ranks when recorded and `more_withheld` counting additional
withheld candidates. Each named candidate carries its fate as decided:
`protected`, `ranked`, `association`, `withheld` (with its reason), `lost_rank`,
`passed_here` (a weaker match passed over on a related ask) or `not_distinctive`.

Close memories stand together: walking the ranked memories, one whose embedding
is at or over the model's closeness mark (cosine 0.9 for `bge-large-en-v1.5`, measured on stored
pairs) against a memory already chosen in this selection comes under it, in its own words, short, with its date and
the way to the whole. It takes no place of its own. The three nearest the ask are told and the rest are counted
under them, with the call that reads them (`memory.recall`, or `mind.inner_state` for lived moments); the words two neighboring lines open with are said once.
Only a memory in the same words as one already held is left out. A memory too long to be seen whole is offered by
its best passage. A rank is the relevance, raised to the bar (with fewer than
three scores, a missing or zero relevance counts as 0.05), times reachability;
usefulness has no part in it; [use](#what-use-teaches) is what raises reachability.
A row whose record cannot be read here keeps its
fate with the record withheld; it does not hide the lane. Unavailable required
semantic readings withhold semantic recall with a stated cause.
Memory ages are rendered with the prepared turn's clock and time zone.
After verification, readings of [one exchange](SUBCONSCIOUS.md#recall-of-lived-moments) stand together
even across cares. Each keeps its own words, age, expansion and credit. The opening and the delivery
record use the same rendered lines.

### The published generation

What belongs to a published generation is worked out once and kept with it: which sources a surface
may read, the order of its atoms and what the stable instructions already carry. Its search is one table
(`ContextMindTable`): a memory is a row number, and each word, name and act points at the rows that hold it, so a
question opens only the rows its own words touch; the rest take one pass of plain arithmetic. A change to one memory changes that memory's row.
A published generation stands across a launch. Beside it is kept what its memories were made from (`context_made_from` in
`context/context.sqlite`): the running build, the revision of the memories, the two names in the memory profile, who the
contacts named in those memories are and whether the user trusts them, and the memories that could not be read. While all of it is the same,
no memory is read or judged again. Every write to a memory raises the revision and marks that memory (`memory_changes`, by trigger),
so at launch and at each change alike only the memories marked since are read. Another build, another name or another trust
reads them all once, and only an atom that then says something else is published again. What use has taught
(`ContextFeedbackState`) takes each saved event as it comes and touches only the atoms that event names.
Selection itself is a pure reading of those, the question and the moment; it runs off the coordinator,
so preparing one turn holds up no other, and the sources that verify the chosen rows are asked together.
Mid-turn too: what a step's words touch and what was learned about its acts are weighed over the same table and
checked in one read. The cares feel the step beside the turn, each step after the one before it, and the turn's own words
wait for them. Which lines the turn had met before is looked up from memory; the new ones are written once the request has left.
The question's readings start once this turn may recall at all; with recall off, none is asked for.
Delivered recall records when a memory last came to mind in `last_used_at`.
`metadata.recall_count` measures merged evidence.

### Standing agreements

A standing agreement (a preference, an instruction or an explicit correction)
with `context_topics` is brought in when its situation recurs, without the
similarity contest, as protected context. Disclosure, validity, expiry and
post-selection verification still apply. A scoped correction is admitted
whenever its scope applies, over a
suppression. What a topic is about is told by its nearness to the message, not by a list of words. Protection lifts a preference or instruction out of competition; it does not
establish its occasion. At opening and when it comes to mind mid-task alike, it is protected
only when its occasion is named: the message, or
the user's last exchange (the user's last words, then the latest words of the
agent's the user could see after them in the user's own conversation, the answer or a later
unasked message there; no row of the agent's mind stream, thought or answer to one, takes
either place), or the turn's subject, contains its topics word for word in more than one
word (a topic of two or more words, or two of its topics that differ once case and
punctuation are dropped). When a plain reading of the message or of the user's own words
clears the model's mark for it instead (cosine 0.55 for `bge-large-en-v1.5`), it is eligible and competes on rank like any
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

### Lessons about an act

What the agent learned about doing something belongs to the act it names (`KnowHow.swift`): a
`skill` memory or a dream lesson whose words, or else whose evidence, carry an action's name. It is
projected with the `with_act` policy, so neither the opening nor likeness ever picks it. A lesson comes when it can
still change what happens: [before a call](ANATOMY_OF_A_TURN.md) that would go otherwise for having it, or after a call that did not go
through, before the next try. After a call that went right nothing is told. What did not go through is read in one place
(`KnowHow+Miss.swift`) for a call alone, in a batch or in a script; a call that waits for the user or is theirs to decide,
one that never ran and a preview are none of it. The one lesson about that act nearest to the failed call (its words, its code and
what it answered) comes, past the same bar of chance as before a call, under the same Trust and verification as any
memory: one for each act and code in a turn, spent when it is delivered, and never one the turn already holds. With none that near, nothing
comes. What a standing [hand](HABITS.md#a-hand) carries is not told: it is in the hand. It spends
none of the places below. An asked `memory.recall` still finds it. At night the dream is shown its own
lessons on the acts that surprised it, each with [how it has done](SURPRISE.md#the-agent-learns-from-surprise); a new
lesson says what is still true and `replaces` the lines it takes in, and always the ones about the same act and failure, which are superseded like any revised memory if they still read as the dream reviewed them
([the dream's reading](COGNITION_WIRING.md#the-subconscious-loops--times-artifacts-re-entry)). A lesson the agent or the user saved another way is never
replaced by a dream.

### What use teaches

A memory teaches an ask when the judgment says that the reply depended on it.
`ContextFeedbackState` counts that mark (`expansion`) once a turn per memory.

The turn log holds what reached the model, with each source and the revision of its words. Ordinary recall
comes from lines in the actual opening and delivered reminders. A pin, mandatory line, protected agreement
or act lesson alone earns no ordinary recall mark. The log also takes whole exact reads on the authorized
lease while live recall is allowed. A delivered expansion matches the page receipt and text. An exact memory
read needs dispatch evidence. Script calls need a whole read on their own call row, which replay removes.
A whole chat message can join one unambiguous lived moment by session and message. A list hit teaches nothing.

An opening followed to its source stays one case. A completed turn saves this record with its moment.
The same judgment asks only about unchanged, permitted material. Earlier results and extra read rows share
1,120 characters, including row separators. Only rows actually shown enter the judgment. It names in
`leaned` what changed the work or reply. Other judged rows are `unused`.

The exchange rules in `Resources/prompts/turn-interpretation.md` ask for `leaned` only when
the app supplies Recall use rows. The app reads the model's own reply directly. The digest ability
neither asks nor carries this answer. A memory already shown has the same short id (`m1`, `m2`, …)
for updates and recall use. Other reads carry their words with a separate id (`L1`, `L2`, …).
Only a shown id resolves to the original record. A judgment that did not
run, failed or came back without `leaned` marks nothing either way, and one that names anything it was not asked
about is a fault and marks nothing. When other parts are asked again, so is this while it has no valid answer, and
the first valid one stands. A turn that delivered no reply, a care wake and a settlement are not asked.

The marks settle like any part of the moment, as `leaned`: a write that fails keeps
the judgment and is tried again, and a settled one never runs again. A memory whose words changed after the judgment
is left out. A mark counts at the time of its turn, however late it is judged. The last interpretation detail `mind.why` holds for that turn lists `leaned` and `unused` as they
were accepted. Being shown is not use and teaches nothing by itself.

Reachability rises with use. Deliberate recall and what is stored are untouched by any of this.

### Where it has served

A memory is near an ask when its words are, or when an ask it has served is; the nearest counts. The `served` table in
`experiences.sqlite` (`ExperienceStore+Served.swift`) keeps, for each memory and lived moment, the newest eight asks a
reply stood on it and the newest eight it was passed over for. Each points to the ask's turn. Its words are in
the record, and its vector and audience in [its meeting](HABITS.md#h3--keep-what-repeats-not-what-happened-once), which stays as long as
the conversation does. A new embedding model makes those vectors again however old the ask is.

- **It serves.** A reply that stood on the memory teaches the ask, including when the agent looked it up during work.
- **It comes back.** `ServedAsks` weighs a new ask against the newest 512 asks of the same audience and every one a
  memory points at, by the same bar of chance among asks. A served ask past that bar, or the same ask again (the model's
  closeness mark, cosine 0.9), brings the memory over its own bar by as much.
- **It was passed over.** An ordinary opening match carries the reading kind and strength on its `unused` mark.
  With no retained use in that audience and vector space, a strictly weaker match on a near ask leaves its
  place empty. Only the same revision, passage, embedding epoch, scoring mode and reading compare.
  For a lived moment the revision follows its own words, origin, time, activation and vector epoch.
  Another moment changing the story leaves this comparison intact. The whole story still identifies the projection.
  A mark missing that evidence or made against an earlier story hash cannot suppress a moment.
- **It keeps coming and is not used.** Three such marks since the memory last served that audience, on whatever asks, and it comes
  again only on a match at least as strong as the strongest of them. One reply that stands on it starts the count over.
  In both, direct naming, agreements, pins, corrections, the user's picture, a fresh mid-task cue and deliberate reads keep their own paths.
- **Whose ask it was.** An ask is only ever compared with asks of its own audience, so one speaker's asks never
  bring a memory to another. An ask with no vector of its own teaches nothing. Clearing a conversation takes its asks
  out of the memories.

### Mid-task

Fresh lines from successful results can bring up to two leads each round,
whether the door returns the action's own result folded or wrapped. Close companions travel with their lead.
The turn keeps what came to mind to prevent repeats. Later rounds have the same two places
however many agreements or companions came before. The agent records
familiarity at delivery from the result in the fitted request. A handle alone
leaves the text unfamiliar. An opening or a later page counts only for what
the agent sees there. An eligible standing
agreement comes first, once a turn. A scoped agreement meets the same topic
test as at opening. An unscoped one must stand out by meaning or words.

A ranked memory must clear the mid-task bar (three deviations in a crowd) for this result
and stand out more for it than any ordinary memory already held and scored. A name alone
cannot bring it. Standing agreements never raise that comparison. An exact attributed statement occupying a line of the
delivered stable instructions does not come this turn, ignoring
case, spacing, list markers and the projected validity line.

Ranked memory takes any slot left. Candidates are verified in that order until the round's places fill, the
candidates run out or verification is unavailable. Nothing comes to mind that
the turn already holds: its packet, what came to mind before, a withheld
agreement, a memory carried in the USER picture, an association whose whole
expansion was delivered, and what the turn deliberately read. A deliberate read is a `memory.recall` hit
delivered whole or an exact-id page delivered whole, including
`context.expand memory:`; a preview or a shortened hit leaves room for the rest.
The prepared turn holds an offered association as read whole when the delivered
receipt, atom ID, and text match an untruncated expansion from offset zero.
Each delivered expansion consumes only its own pending receipt.
Reads are held on the prepared turn for that turn only.
`mind.came_to_mind` names the memories and which of them were agreements, or the failures they answer.

A standing agreement or a lesson about an act also meets the act before it runs: a round that changes something, whose own
words come near one the agent does not have in front of it, is shown it beside its answer and never held for it
([what a round meets](ANATOMY_OF_A_TURN.md)).

`MemoryContext` checks selected memory against canonical scope
and roots under current Trust, at every read. `MemoryRecordDisclosurePolicy` is shared with the
explicit reader and the surface projections. `NativeAgentEngine` gives `native-memories` separate Mac and iOS packets. The
phone packet is filtered for its surface before the part draws it.

### The Memories page

Both count the same kept memories they list (`KeptMemories`): pins and any span of up to 100 come with the page, and a longer
Today, This week or Earlier shows its whole count and is read 60 at a time as it is opened (`item:"kept-earlier"`),
its first 60 with the page when it is the only one holding any.
One reading of the store gives what is counted, what is drawn and what the surface may see. A span's revision is the ordered list
of what that surface may see in it, so a memory that begins to hold, is made private, is changed, added or deleted
moves it the same way, and a reading under way starts again from the top by itself.
The Mac window reads one more page, `memories.reading`, which only the engine publishes and no phone is given: what a search
found, words first and meaning added after them in place, and one memory with every source it rests on, what links to it and
the correction the user sent from it. The system separates words written together for search and recall.
Full-width and half-width spellings match in the window and in lexical recall, including linked names.
The recorded words and the exact spans required for a link keep their spelling.
A source in a chat opens as `message:<chat>/<message>`. A correction goes to the agent
as `memory.correct`, by the same ask and under the same review as before; the memory's reading shows the
correction that was sent, as a link to its message, and nothing in it says how the conversation went: what took effect is the
memory's own state, a replacement, a proposal waiting for review or changed words. A record that was replaced opens as past,
words only, and points to the one held now; `StoredMemory.isHeld` is the one rule for which record can be corrected.

`mind.why` also carries `week`, counts for the last seven days over every conversation: how many memories came to mind on turns
that were judged and how many of those a reply stood on (`reply_stood_on`, as a share in `share_stood_on`).
`late_use` counts credited items that first appeared through a deliberate read on the turns with recorded
timing (`turns_with_timing`). A lookup alone establishes no miss.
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
applies while the app is quit. Pressing one in Spotlight opens that memory on Memories; one that is gone opens the
page and says so.

## Dreams

**A dream is held in mind.** What the agent dreamed is a row in its own memory store (`memory/memory.sqlite`), with the night's consolidation boundary beside it; publishing a dream and moving the boundary are one transaction. Nothing on disk is a dream: none is written and none is read. A dream is shown through the door (`mind.dream_diary`) and the Mind page; when asked, the agent writes one out with its ordinary file actions, and a written-out dream is never read back. A production export carries no dreams. A dream's citation in other records stays `dream_diary/<name>.md`, its name, not a path. Rest is REM's: a dream older than 14 days whose claims all read is marked rested in place.

Dream themes take the newest unrested entry whose name matches its day. A diary page and
its total come from one database snapshot.

## Consolidation and hygiene

`MemoryStorage` owns lifecycle and retention. No number of memories pushes another out: a current memory stays reachable by its cue until the
agent or the user replaces, archives or forgets it. A superseded version, or one still awaiting admission, keeps its row, history, forget and
restore, and isn't current. The dream reads what was corrected and learned; `REMConsolidator` reads the
dreams and stages lessons through the [REM proposal contract](COGNITION_WIRING.md#rem-proposal-replacement-evidence).
The derived graph and USER picture follow committed facts.
