# Memory system map

For a fact, start with [what to keep](#what-a-good-memory-is), [writes](#writing-memories)
or [automatic judgment](#the-memory-manager-lane). For a missing memory, check
[scope and corrections](#corrections-supersession-and-scope), [expiry](#a-memory-that-is-over),
[embeddings](#embeddings) and [selection](#recall-into-a-turn).
Distinguish [what a reply used](#what-use-teaches) from [what appears on Memories](#the-memories-page).
[Dreams](#dreams) and [the self](AGENT_IS_THE_APP.md#the-self) share the store.

## Listing memories

`MemoryCuration` owns `memory.list` sorting (`newest_first`, `oldest_first`) and status
filters (`active`, `archived`). Each row gives the words and a dated attribution in
`provenance`, counting extra sources. Set `include_roots` to true for the full
`roots` on each row, including archived entries. Exact reads, saves and rewrites
give those roots directly. `next_call` keeps the filters and source detail.
The count and page share one snapshot. Only selected rows need their text
and evidence read, and the page uses the metadata already read for the count.

## What my hands learned

For an optional presentation, follow repeated user choices. A current
instruction wins. Learn only the choice. Warnings, notifications, stops and
taking control teach nothing.

In visible Advanced Chat, a live preview can open Screen once per turn.
Only user activation closing the mounted Screen or opening it for that same
preview counts. Requested shows and disappearing previews cast no vote.
Respect a closed pane throughout the turn. Never sample a learned restraint.

`PresentationMemory` applies [equal-cost expectation](SURPRISE.md#the-law)
to the last eight decisive answers per pair. Four of four stand, four of
five do not. Journal by occurrence until acknowledged. Without a committed
reading skip the move. Memories shows answers in order outside semantic
recall. A change of restraint reaches the next admitted reflection.

Forget retires answers and undelivered lines with the owner in one transaction.
Old occurrences cannot teach again. Restore replaces an owner only on
same-history evidence of forgetting that ID.

## Writing memories

### What a good memory is

Write one fact, preference, decision or relationship useful in a month.
Name the user or agent it concerns. Keep time, source, quoted evidence and
scope in their fields. Leave running jobs, windows and raw output with their
owners. A complete proposition can have a one-word object.

`MemoryCandidateQuality` rejects empty statements and tool transcript noise.
Exact ID, current replacement and turn context check durable content.
Ranked `memory.recall` omits that check. Search fills `k` places in rank order.
A `close_to` hit joins the first matching lead without taking another place.
`MemoryManagerLane` also checks automatic grounding, kind and shape.

### Corrections, supersession and scope

| Entry | Promise |
|---|---|
| `memory.commit` | `MemoryStore` requires explicit `corrects` or `supersedes` IDs for replacement. Missing or inactive targets refuse. A correction or instruction without a target may return `possible_matches`. Reusing words for a standing agreement changes kind unless pinned. |
| `memory.rewrite` | `MemoryCuration` changes text, pin, roots or scope or restores a row. Omission keeps topics, an empty list clears, a supplied list replaces. Peer-steered turns cannot restate topics. An unchanged rewrite performs no write. |
| `memory.forget` | Remove case and whitespace copies and matching proposals of every status together. Report `effects: occurred` even inside a later failure. A vanished proposal retires pending updates. [Presentation choices](#what-my-hands-learned) have their own owner. |
| Conversation | `AdaptiveMemoryPromoter` applies [one interpretation](COGNITION_WIRING.md#shared-after-turn-interpretation). |
| Review | `memory.proposals` and `memory.review` expose staged facts. Verify target and fingerprint in the write and publish after triggers. |

For corrections, instructions and preferences, `context_topics` holds up
to eight phrases of 1–120 characters. Ignore order and case for equality.
Keep first spelling and merge saved topics first on duplicate commit.
`comes_to_mind_for` and `unsaved_context_topics` distinguish saved and omitted
input. Other kinds report only the omitted count. A live agreement without
topics gets a `scope_note`. Reconcile scope like text and preserve inferred
lesson labels before rewriting.

[Going back to a copy](canonical_data_paths.md#going-back) reads forgets across branches of the
same history, including those another Mac recorded before the chosen copy. `MemoryStorage` applies forgotten IDs, deleted-memory tombstones and presentation
owner replacements to the prepared life. Matching words under another ID in that copy also
retire that ID from context. The arrival names the interval when evidence is
missing. A failed read or write stops the exchange.
Restoring an individual memory without replacement text checks the reviewed row before embedding and again in the write transaction.
If the row has changed, the restore asks for a fresh review.

Kind backfill validates every row proposal before applying the approval. An absent, empty or invalid row list returns a refusal with no writes.
Each write checks the staged content hash against the current row.

### Whose words

Record prior outside reading in the root's `from`. Only verified user words
in that turn belong to the user alone. Other tellings keep the named source
and prior reading through restatement. **Remember this** keeps the agent’s reply as its own words.
A commit can cite `provenance_by:"history:<session>/<id>"` with `told`, without `since` or `roots`.
An exact message or heard turn must identify one unsteered user row in that conversation.
For an opening, the heard record and the row must both attest the user. For a joined message,
the delivery receipt must match the receiving run and conversation. Only the joined row can
attest its own speaker. The entire message must match the committed text after trimming
outer whitespace. The evidence names that original row.
A verified instruction uses that row’s date, so quoting it later cannot displace a newer pin.
An untrusted turn can verify only its own conversation or the turn that opened its current work. A peer's report alone
cannot establish this. For a peer telling with just one possible agent, `teller_note` reports a corrected name.
A claim of `user`, `the user` or `self` never becomes a peer name.

### Replacement and exact reads

`vector_pending` means saved but awaiting admission. Recheck reviewed target
IDs, text fingerprints and own-past steering at vector landing. Refuse stale
or conflicting reviews. Merge current roots and carry pins, missing dates
and plan words. For an agreement without supplied topics inherit distinct
same-scope topics under the [topic limit](#corrections-supersession-and-scope).
Old-store imports preserve topics, limits and plan dates, merging duplicates and
filling missing dates. If a merged teller still steers an own-past restatement,
discard tentative changes and archive the owed row with the reason. Provenance
errors during duplicate folding leave it owed. Folding into archived history
keeps it archived.

In the replacement transaction close the old interval and mark it `corrected`.
Only explicit restore can revive it. `MemoryRecordDisclosurePolicy` checks
state, lifecycle, expiry, persona and surface. Current reads check valid-from.
Search hits show dated attribution and, where known, a `history` pointer.
`context.expand` rechecks access. A pointer proves no authorship.

Exact reads use one snapshot without embeddings. Follow `corrected_by` or
`superseded_by` up to 32 hops without repeats. Return `replaced_by` and
`changes_to_current` for the first visible current replacement. Stop without
either field at an undisclosed, tombstoned, non-durable or unadmitted hop.
Exact reads and each hop check tombstones after folding case and whitespace.

### The memory-manager lane

Use [outcome accounts](EXPERIENCE.md#what-an-act-keeps) once in completion
order, with steps attached. Missing room for required evidence leaves judgment
owed. Check `completedActCount` and `completedActBytes` for packet coverage.
[Promise proof](INTENTIONS.md#promises-the-agent-makes) checks the same evidence per row.
[Lasting conduct](AGENT_IS_THE_APP.md#held-or-recalled) keeps the quote in its origin.

The judgment is shown the memories it may change: the active pins, oldest first, the newest 24
eligible corrections, the user's nearest twelve [plans](#plans) on the user's own turns, and what recall finds
for the exchange. Each has passed the lifecycle, admission, time and disclosure checks. The memories the turn
itself was shown are asked about only for [what the reply stood on](#what-use-teaches).

`MemoryManagerLane` decodes decisions with `statement`, `action`, `kind` and
numeric `confidence`. It requires declared grounding for a decision that does
more than skip. An empty list is abstention. After a shape error, keep the valid rows
of [one correction](COGNITION_WIRING.md#shared-after-turn-interpretation).
On the first answer `MindMemoryJudgment` can shorten a candidate to 200 characters. It omits
overlong extensions because their wording must stay intact. It drops an
update or extension with an unshown target or a candidate claiming
eligible grounding whose quote does not match its source. The rest of the
judgment lands. Keeping a fact requires eligible, verified evidence and
a confidence of at least 0.8. A standing correction requires
direct, unquoted words from the user and a neutral subject key. Corrections
and preferences carry checked `context_topics` for the occasions they apply.

A concession keeps the user's own reason (`under`) and, if named, what they
gave up (`instead`) in `extras.preference_limit`. Each quotes up to 60 characters
of direct user speech. The judgment resolves a named last local day as
`through` (YYYY-MM-DD). Its end sets `valid_to`. A bad quote or day drops
that candidate. Nothing infers a limit for old records.

The limit leads recalled statements, pins and the next judgment. Statements
identify duplicates. Repetition never raises a concession's confidence.
A live limit follows same-scope replacements. Repeating its reason keeps
any omitted sacrifice and last day, even while pending. A direct,
unconditional `update` with `under` null clears the limit, even for
unchanged words. History keeps the reason until forgotten.

`restate` names a shown kept agreement in `updates_id` with empty statement.
Recheck text, kind, time, eligibility and disclosure. A repeated correction
via `add` must match the checked limit. Direct unquoted user evidence adds
one occurrence per message, preserving kind and scope. Review can fill a missing link.

The same judgment can name the specific earlier act or delivered answer the user challenges in
`against`. It sees distinct excerpts from the last four earlier meetings with the user in this conversation,
under the same steering checks, in up to 520 characters. The link keeps the result and turn IDs,
the part and version when known, and whether recall delivered that agreement before the result where
recorded. Delivery is measured at the opening actually sent, delivered reminders and whole reads.
Missing records leave delivery unknown. An unlinked correction still stands and charges no part.
See [surprise](SURPRISE.md) and [meetings](HABITS.md#h3--keep-what-repeats-not-what-happened-once).

`extend` requires the user explicitly applying an unchanged preference or
instruction to a new situation. Repeat its statement, name `updates_id` and
supply new topics. The answer says `preference` for either kind. Retain
the stored kind, recheck eligibility and scope and merge [topics](#corrections-supersession-and-scope)
before duplicate screening. Exclude proposals, hearsay and untrusted steering.

A qualification takes `update`. A correction cannot replace a newer rule or preference,
even across kinds. Compare preferences by `turn_at`, using creation time only if absent.
`ended` needs exact words from a trusted speaker or the agent's reply. Only the user
can end a standing agreement. Bind changes to the SHA-256 of reviewed text.

Replay identifies the successor by saved operation. Checking a reviewed proposal and
staging its successor commit together. An intervening review skips only that decision. Settlement alone can finish without
outcomes. Whole-turn replay needs incoming words or recorded settlements.
Use [message attribution](EXPERIENCE.md#who-spoke) throughout. Only older bridge
records lacking it can use headers. Slack identity includes workspace.
Telegram needs a single established owner. Other or unknown accounts require
review. Keep teller and steering (`through`) separate. Route approval by
envelope to the user and the answer back to the sender's room.

Only the same words are the same memory (`MemoryStorage.sameWordsKey`): every letter, digit and sign, apart from
letter case, spacing, typographic quotes and the punctuation at the very end. Admission and pending
visibility use this key to exclude repeats of forgotten or rejected words. A proposal at 0.96 cosine or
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
it clears the saved ending and restores the memory. A future day still limits it. Taking back a lapsed
concession clears its limit.

Besides a stated end date, three judgments end a memory: the after-turn answer `ended`, what comes in and ends a [plan](#plans), and the night. A dream is shown up to
twelve goals no turn has touched in three weeks (`QuietGoals.swift`), longest untouched first, each under a key bound
to its text. Touched means kept, changed, shown to a turn or found by a search. For each the agent says whether it still holds and why. One that holds counts as
touched, so the next nights leave it alone. One that does not is ended with that sentence. One it leaves out stays as it is and is
shown again. The app ends nothing by itself.

### Plans

What the user says they will do on a named day is a memory, errand or not: "I'm calling the bank tomorrow" is on no
calendar. So is what they say they expect, wait for or count on, with a day or without: "I'm still waiting for Dana to
write back". What they merely mention is not. The after-turn judgment gives it kind `schedule` and `plan`: `on`, a day
(`YYYY-MM-DD`) or an ISO 8601 local date-time, or null when undated. Skip a plan unless `words` stands alone. `ends` says what will be
true once it is over. `move` names who has to act next, `user` or the name they gave. Each of the three is
one line, asked for in at most 60 characters and kept whole when longer. Only what was said counts, never a wish, a guess, the agent's own undertakings or a
reminder they asked for. An unreadable `plan` sends the answer back; a plan whose day was already over when it was said is
dropped.

The writer stamps `due_words`, `plan_ends`, `plan_move` and `due_source: "memory_manager"`, and with a day also `due_at`, and
`valid_to` at the end of that day, so the memory reads as past from then. A plan without a day never lapses by the clock: it
ends by replacement, the user's words, the agent reporting the awaited outcome in a delivered reply, or the world. Keep the exact evidence.
`due_at` as a day means the whole day. `MemoryDueDateStamp` reads any source except `write_extractor_v1`, and rows without
`due_source`; a dated memory without `due_words` goes by its statement, and one without `plan_ends` is ended by its words.

What comes in from the world is [held against](SUBCONSCIOUS.md#what-someone-is-counting-on) the user's standing plans. One it ends is ended
with the words that ended it, who said them and the record they came in (`ended`), and **Take back** opens it again. One it breaks
stands and says so the same way (`broke`), and the agent gets a thought about it. A quote keeps its source
index in the arrival. For Mail, the first page of exact memory recall in a trusted turn offers `read_original`
through `mail.recent`. The body stays in Mail until requested. An old group without spans has no attributed link.

`MemoryStorage.standingPlans` reads active, admitted plans still standing within their day, if dated.
The partial index includes missing roots and malformed metadata for the same checks. Today shows the user's
dated plans beside calendar and reminders. Plans ended today fold into **Ended** with the words that ended them.
**What you're counting on** shows undated plans by their full statement and what broke them. A row opens the
source letter or the user's message. The
[horizon](ORGANISM.md#the-horizon-family--toward) keys dated plans by words.
[Judgment](#the-memory-manager-lane) can update them. Only a requested reminder speaks.

### Moments are care story

`LivedMomentContext` draws memory atoms from care stories without copying
them into `memory.sqlite`. Check [source evidence](SUBCONSCIOUS.md#source)
separately from [audience and care limits](SUBCONSCIOUS.md#audience).
`MemoryMoments` resolves older retained moment rows for Today.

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

`KnowledgeGraphIndexer` takes the first 24 ordered entities from canonical
text, including grounded people, profile and contact names, matched brands,
code names, file paths and system-tagged names. Only backtick extraction
skips all-letter tokens in every script. Capitalization alone establishes
nothing. The acronym check requires two to five uppercase letters. Uncased
scripts pass it. Tagging depends on system language support. Declared kind
sets the primary-user relation. Other facts use `remembers`.

Batch changes trigger reconciliation. A changed extraction fingerprint
rebuilds the view. `KnowledgeGraphStore` checks validity and audience in
the same snapshot as recalled facts.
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

`MemoryStorage.userPromptCore` checks active pins for this surface.
[Relationship and tone](AGENT_IS_THE_APP.md#held-or-recalled) remain independent.
`UserPicture` reads authored USER and eligible pins together without embeddings.
Order by pin, oldest creation, then ID. Fit the whole presentation within
6,000 UTF-8 bytes, skipping oversized pins and trying later ones. Overflow
can still compete in recall. Exclude carried IDs.

About you shows authored text, Mac selection and overflow. A turn retains its
opening selection. With cross-conversation recall off only authored text
remains. Keep earlier rows and history, excluding generated bullets without
rewriting the self.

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

A few memories come, up to three, each because it fits what was just said; when nothing fits, nothing comes. Each passes two tests; anything else the agent looks up.

- **It is not already in front of the agent.** A memory or lived moment made from an exchange the held conversation still
  carries stays out: the words themselves are there. A compiled memory names the exchange it came from
  (`ContextEntity.exchangeKind`: the turn for a memory, the message for a lived moment), and `SessionHistoryTail.exchanges`
  names those the turn holds. A scoped correction still comes.
- **It is near, and nearer than it usually is.** `ContextSelector` compares the message's own words, as they
  were written: names put in for its pronouns would bring every memory that only mentions them. Some memories sit close to everything and some close to nothing, so both readings count
  the same: how near the memory is, and how much nearer than its usual pull (`ContextSelector.memoryRelevance` takes off the
  share of that pull that gives each an equal say). Nearness alone brings the memories that resemble every message; taking off the
  whole pull brings odd ones that are near nothing. Use relevance and cosine from the same strongest passage. The exchange before
  is never asked: the conversation is already in front of the agent, and a message that says next to nothing by itself brings nothing.

Two things the agent already knows let a memory come on less, and neither brings it alone: it [served a near ask](#where-it-has-served),
or it shares two telling words with the message (`ContextSelectionConfiguration.topicWords`). A word weighs the lesser of how
rare it is among the memories and how rarely it was ever said, and tells from `topicWordWeight` up. The names of the user and the
agent say nothing about a topic, and neither do words that only join a sentence, by the system's own grammar for the language:
pronouns, adverbs, prepositions, interjections (`RecallLexicalNormalization.joiningWords`). The several names one person goes by
count once. A linked memory is offered only through a name the message itself tells.

`MemoryRecallScoring.rarity` discounts common words across records and source
text. Grounded names match even when omitted from the statement. Prefixes
need four characters with a letter among them. Count the strongest match per
person per fact. Other source words affect rarity only. Exclude secret matches
from both. `RecallLexicalNormalization` uses system word breaks, English plural
rules and available base forms. Ignore accents and width for lexical ranking,
preserving original words for phrases, protection and evidence.

`VectorMath.bestOfChance` sets the bar at `sqrt(2 ln N)` standard deviations, the best that chance alone gives among `N`
memories, and never under two (three mid-task), for facts and [lived moments](SUBCONSCIOUS.md#audience) alike. A served ask or two
shared telling words bring it down to three where it is higher.

A young agent has too few memories for standing out to say much, so nearness has to hold too (`ContextSelector.isFar`): until
the bar reaches three, at about ninety memories, a memory also has to be nearer than the model's cosine floor (0.55 for
`bge-large-en-v1.5`) or stand clear by one more deviation than chance gives. For what the user says, a memory past the floor is
measured against the ones that are not, while those are at least half: measured against all of them, the several memories of the
one thing its user talks about would hide each other. What the agent reads mid-task sits near most of them, so it is always
measured against all. Below eight memories nearness alone decides.

`mind.why` reads
the applied bar from the selection receipt, with how near a served ask was (`served`), and reports recorded
winners, up to eight excluded candidates and the three nearest scored
candidates, with ranks when recorded and `more_withheld` counting additional
withheld candidates. Each named candidate carries its fate as decided:
`protected`, `ranked`, `association`, `withheld` (with its reason), `lost_rank`,
`passed_here` (a weaker match passed over on a related ask) or `not_distinctive`.

#### Places and close memories

`ContextBudgetPolicy` allows three places at an opening, each up to 1,200 characters: standing agreements first, then
the nearest memories, then the names linked to them. Other mandatory
items count separately. Rank by relevance, raised by a served ask, times [reachability](#what-use-teaches).
Close embeddings (cosine 0.9 for `bge-large-en-v1.5`) share one place through association
and verification, led by the first survivor. Only surviving indirect pointers and their heading
count toward the delivered pointer budget.
Omit identical words. A place tells its nearest at the opening and up to three mid-task; count
the rest with `memory.recall` or `mind.inner_state`. Long text uses its best
passage. Group verified readings of [one exchange](SUBCONSCIOUS.md#recall-of-lived-moments)
even across cares. Preserve each reading's age, words, expansion and credit.
Render once with the prepared clock for opening and delivery evidence.

An unreadable record withholds that row while preserving its fate. Unavailable
required semantic readings withhold semantic recall with the cause.

### The published generation

`ContextMindTable` shares source eligibility, atom order and stable coverage
across opening and mid-turn. `context_made_from` in `context/context.sqlite`
records build, memory revision, profile names, contact trust and unreadable
sources. Reuse across launch. Reconcile `memory_changes` since that revision.
Build, name or trust changes require a full read. Republish only changed
atoms. Activation and suppression follow memory sources into the held generation.

Start query readings only with recall enabled. Verify choices together.
Fold steps in order before the turn's own words. Record newly met lines
after sending. `last_used_at` tracks delivered recall. A search hit needs delivered text or a preview.
A deliberate whole read requires all its words. `metadata.recall_count` measures merged evidence.

### Standing agreements

Protect a scoped correction when applicable, even over suppression. A scoped
preference or instruction needs an exact multiword topic or two distinct
topics after case and punctuation normalization in the message or turn subject. Exclude the agent's and user's names as topics. A plain
reading clearing the model's semantic floor instead competes on rank.
Unscoped agreements compete normally.

Check disclosure, validity, expiry, suppression and USER coverage. Admit at
most eight newest updates within half the room after other protected context.
Each takes one of the opening's three places; the nearest memories take what is left.
Withheld agreements stay out for the turn, including associations and mid-task.
`mind.why` explains why.

### Lessons about an act

`KnowHow` binds a skill memory or dream lesson to the act named by words
or evidence. `with_act` excludes opening and ordinary similarity picks.
Offer before a call it could change or after a miss, never after success.
`KnowHow+Miss.swift` excludes previews, unrun calls and user decisions.
Show only the nearest eligible lesson above chance per act and code per turn.
Spend on delivery, excluding already held lessons and those in a [hand](HABITS.md#a-hand).
Deliberate recall remains available. See [usefulness](SURPRISE.md#a-lesson-earns-its-place)
and [dream replacement](COGNITION_WIRING.md#lesson-replacement).

### What use teaches

`mind.why` defaults to the latest recorded completed turn on the caller's
verified route. [Turn evidence and gaps](personality-ablation.md) apply to
that selection. Separately, `week` covers the last seven elapsed days across
**all conversations**. `NativeCognitionRuntime.recallWeek` counts judged
items and `reply_stood_on` with its share. `late_use` counts credited items
first seen through deliberate reading on turns with timing. A lookup alone
establishes no miss.

Count actual opening and delivered reminders by source and revision.
Pins, mandatory lines, protected agreements and act lessons alone earn no
ordinary mark. Whole authorized reads can join with matching dispatch or
expansion evidence, including a script's own call row or a chat message
resolving to one lived moment. List hits never count. An opening followed to
source remains one case.

[Interpretation](COGNITION_WIRING.md#shared-after-turn-interpretation) asks
only about shown, unchanged, permitted rows on delivered exchanges. Earlier
results and extra reads share 1,120 characters. Resolve shown IDs only.
Missing or failed judgments mark nothing. An unknown ID faults the answer.
The first valid `leaned` marks what changed the work or reply, other judged
rows `unused`. Skip later edits. A failed write keeps [the moment owed](SUBCONSCIOUS.md#lived-moments).
Credit the original turn time once per memory. `ContextFeedbackState` raises
reachability without changing deliberate recall or stored text.

### Where it has served

A memory's words say whether it is near an ask; an ask it has served makes it easier to reach. The `served` table in
`experiences.sqlite` (`ExperienceStore+Served.swift`) keeps, for each memory and lived moment, the newest eight asks a
reply stood on it and the newest eight it was passed over for. Each points to the ask's turn. Its words are in
the record. [Meeting backfill](HABITS.md#h3--keep-what-repeats-not-what-happened-once) owns its vector and audience.

- **It serves.** A reply that stood on the memory teaches the ask, including when the agent looked it up during work.
- **It comes back.** `ServedAsks` weighs a new ask against the newest 512 asks of the same audience and every one a
  memory points at, by the same bar of chance among asks. A served ask past that bar, or the same ask again (the model's
  closeness mark, cosine 0.9), raises the memory's rank by as much and lets it come on three deviations; its own words must still be that near.
- **It was passed over.** An ordinary opening match carries what it was compared as and its strength on its `unused` mark.
  With no retained use in that audience and vector space, a strictly weaker match on a near ask leaves its
  place empty. Only the same revision, passage, embedding epoch and scoring mode compare.
  For a lived moment the revision follows its own words, origin, time, activation and vector epoch.
  Another moment changing the story leaves this comparison intact. The whole story still identifies the projection.
  A mark missing that evidence or made against an earlier story hash cannot suppress a moment.
- **It keeps coming and is not used.** Three such marks since the memory last served that audience, on whatever asks, and it comes
  again only on a match at least as strong as the strongest of them. One reply that stands on it starts the count over.
  In both, agreements, pins, corrections, the user's picture, a fresh mid-task cue and deliberate reads keep their own paths.
- **Whose ask it was.** An ask is only ever compared with asks of its own audience, so one speaker's asks never
  bring a memory to another. An ask with no vector of its own teaches nothing. Clearing a conversation takes its asks
  out of the memories.

### Mid-task

Give fresh successful results up to two leads each round plus close companions.
Eligible [agreements](#standing-agreements) come first, once per turn.
Ranked matches meet the opening's bar, never under three deviations, and must stand out more
than held scored ordinary memories. A name alone never suffices, and shared words lower nothing.
Verify in order until full, exhausted or unavailable.

Exclude already held items, withheld agreements, USER pins, exact lines
in stable instructions and [held cares](SUBCONSCIOUS.md#audience).
Familiarity covers only delivered text. A handle, preview or shortened hit
leaves room for the rest. Count whole deliberate reads and expansions only
with matching evidence, including receipt, atom ID and untruncated text
from offset zero for an association. Consume only its own receipt.
`mind.came_to_mind` records what arrived. See [act lessons](#lessons-about-an-act).

## Memories and Spotlight

`MemoryContext` checks canonical scope and roots under current Trust.
`NativeAgentEngine` filters separate Mac and phone packets before
`native-memories` renders them.

### The Memories page

`NativeAgentEngine+MemoriesKept.swift` counts and lists from the same
surface-filtered snapshot. Pins and spans up to 100 arrive with the page.
Open longer spans in pages of 60 (`item:"kept-earlier"`). Include the first
page immediately for a sole populated span. Restart when visible membership,
order or content changes.

Mac-only `memories.reading` shows lexical then semantic search, sources,
links and sent corrections. Chat sources open as `message:<chat>/<message>`.
`memory.correct` links to the request. Only the memory's state or pending
proposal shows the outcome. `StoredMemory.isHeld` governs correction.
A replaced record opens as past words with a pointer to the current one.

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

`MemoryStorage+Dreams.swift` owns diary rows and boundary in `memory/memory.sqlite`.
`DreamDiary` reads page and total together. `dream_diary/<name>.md` remains
a citation. [Publication](COGNITION_WIRING.md#dream-publication) uses a separate
work journal. Themes take the newest unrested entry named for its day.
Reserve section headings at line starts, even indented. Older indented headings
leave peer provenance unknown.

At [store arrival](AGENT_IS_THE_APP.md#arrival), including a restored pre-import
copy, take regular Markdown entries from `dream_diary` and rested ones under
`archive/` once. Undated names use the modification day in GMT. Read the
boundary from `.dream_state.json` or the newest change. Leave files in place.

`DreamArchiver` rests a row in place only when it is more than 14 local calendar days old
and every claim can be read.

## Consolidation and hygiene

`MemoryStorage` owns lifecycle and retention. No number of memories pushes another out: a current memory stays reachable by its cue until the
agent or the user replaces, archives or forgets it. A superseded version, or one still awaiting admission, keeps its row, history, forget and
restore, and isn't current. The dream reads what was corrected and learned; `REMConsolidator` reads the
dreams and stages lessons through the [REM proposal contract](COGNITION_WIRING.md#rem-proposal-replacement-evidence).
The derived graph and USER picture follow committed facts.
