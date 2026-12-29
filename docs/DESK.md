# Desk vocabulary

Where the agent's durable work lives, how to address and read it, and who owns waits,
reservations and the table.

## Items and evidence

`DeskStore.now` reads the folded `DeskState` under the `DeskHeld` mutex. A hit needs no journal read.
A miss waits for the journal file lock and checks again before reading and folding the files.
A commit withdraws the held value until it publishes the saved changes.
Validated operations commit under the store's lock, with earlier
operations in an atomic batch visible to later checks in that batch. A new base is read
back and compared before it is written. Failure to read required journal evidence leaves
that reading unavailable.
Once an append is durable, a compaction failure is logged separately. The store
records pending compaction before replacing the base or tail. A later append
retries pending compaction even when the visible tail is below the usual threshold.

The fold carries the newest stamp, last operation, unread status, alias maxima and last
nonterminal states without keeping the tail in memory. Each live item's revision keeps
its writer through compaction. An edit outside a turn has an explicit null writer.
An older base without that information leaves the writer unknown. Marking a notification
or a round handled leaves the writer alone. When another writer changes the work during
a round, the round handles only the revision it opened on.

The live Desk uses `desk/desk_ops_base.json` and `desk/desk_ops.jsonl`.
Before compaction publishes a new base, it durably retains one generation in
`desk/desk_ops_base.prev.json` and `desk/desk_ops.prev.jsonl`. The previous
base file binds the seed base, compaction timestamp and work-retention day to
the retained journal by digest. During publication, `desk/desk_ops.prev.pending.jsonl`
holds the staged journal until it takes the retained journal's place. The digest
identifies which journal the previous base describes. The first compaction
records an empty seed explicitly.

A copy of the agent takes the base, journal, their two retained `.prev` files, any
pending compaction marker and staged journal together under the Desk journal lock.
Going back to it takes those files as one, including which of them were absent. A copy
with no Desk files leaves the current Desk where it is.

**Every row reads.** A saved row this version cannot decode is still a row: it keeps its
place and its bytes in the journal, folds as a note on its item saying the item may be out
of date, and still holds the number it gave. Nothing is set aside and nothing is asked of
anyone; a version that can decode it folds it where it stands and the note is gone.
Compaction waits while such a row is in the tail, so history is never folded past it.
A line that is not JSON at all carries nothing to read. Before a compaction folds past one, the
journal is kept whole in a sibling `desk_ops.jsonl.damaged-<unix seconds>`. Doctor's `op_log_health`
counts both. The base says how far it has folded by its newest stamp: commit stamps only
go up, so a row at or before it is already in the base and any other is not. A base
that cannot be decoded is folded again from the retained generation as it is read.
If neither can be read, the user can
[go back to a copy](canonical_data_paths.md#going-back) from before the damage under
Trust → Your data → Copies of me. That takes the whole agent back, and everything since is
set aside on this Mac. To take back only the Desk, first
[verify and unpack the copy](canonical_data_paths.md#off-disk-recovery), quit NativeAgent,
move the current `desk` folder aside and copy `data/desk` into the active data
root before reopening NativeAgent.

A `DeskItem` has a stable handle and a permanent visible number.
`DeskState.matching` resolves a handle, number, `desk.<number>`,
`#<number>`, number with title or exact title. Where a name is ambiguous, use the handle.
Read with `app {"page":"desk"}` and open a row by its item address.
`desk.read` lists board or query results in `items`. List rows and direct children carry
`note_count`, `reference_count` (including earlier step revisions) and `child_count`.
Open the handle for the notes, evidence and direct parts. A text query searches
retained notes too. When only a note matches, `matching_note` shows the newest
match around the words sought. An exact title or project query shows the latest
note in `latest_recorded_notes`. The Desk rows in `work.context` show excerpts
of the three newest notes used in matching.
A page reads the board and dependency plan from the same Desk snapshot.
A read also recognizes the UUID of a `desk_` handle after exact matches.
For a live item, `desk.read {handle}` returns `record` and three sibling arrays. `children`
holds its direct parts, `notes` starts with the newest note and `linked_evidence`
holds its refs with only the newest revision of its step; `earlier_steps` counts
the revisions left out, which the whole record lists. Each can be empty. `offset`, `total` and `has_more` describe
`items` or `children`. Follow `next_read`, `next_notes` and `next_links` for
their respective pages. With `detail_offset`, read `record` and `detail_text`.

`waiting_on_user:true`, Home's Waiting on you row and the phone
question all use the owner case of `DeskNextMove`. A message or presence trigger
is an event. It asks nothing of the user. The reserved party `owner` (also
`user` or `human`), an exact saved name or first name and a name kept by
`personality.user_name` identify the user. A longer description beginning with one of those names stays a separate wait.
Follow the returned offsets. Read a finished item by exact handle with
`include_archived:true`. Archived rows are in `archives.items` and
`next_archive_read` carries further archive pages.
If any archive rows cannot be read, `desk.read` returns `partial` with the cause in
`archives.issue`. Unfiltered pages keep unread rows in place. Filters match only
readable rows. A partial read cannot rule out an earlier finding. Updating carried
notes preserves unread lines.
An exact live handle can also name an Inbox card. `desk.read` reports an
unreadable Inbox when the handle requires a card lookup. Door pages use the
same lookup for their supported card aliases and can still serve a visible
page row directly.

`desk.note` takes a number, handle or unambiguous exact title. The note stays on
that item, including a queue step or reminder, with the step's words and timing
intact. For new work, `desk.add` takes a `note` with the title. A `project` names
a Desk bucket. In its place, `place` checks a unique project name through
`Projects.roots` on a trusted Full Mac turn and uses that name as the bucket.
The Desk keeps no folder inventory.

With a note or `until`, reuse needs a unique open match on title, project and
assignee ignoring case. Resolve an ambiguous deferral by handle with `desk.defer`. An identical last note by the same author stays
once on reuse. To add another occurrence use `desk.note`. The write returns the item from its committed view. Add resolves the
next move on that view, including on reuse.
Both actions give the note's timestamp in `note_at`. On a verified note or
close the receipt identifies the item by number and project.

A `DeskRef` links an item to evidence such as a transcript, approval or
artifact. `desk.add_ref` accepts only fields belonging to the selected reference
kind. Owners retain their own evidence.

To tie an item or queue step to one ask in `agent.jobs {detail:"now"}`, use `desk.add_ref` with the item's `handle`,
`ref_kind:"agent"`, the exact agent key (`peer:…` or `self`) as `name`, the thread or session as `session_id` and the
ask ID as `handoff_id`. All three must match. A later ask in that window keeps its own standing. Use `desk.wait`
for a named wait, the queue step's condition for a watch and `desk.close` to mark the item done or canceled.
The ask uses the same sequencing plan as the Desk, including deferrals, blocking ancestors and cycles.
When several items link to one ask, the oldest outstanding user decision takes precedence, then the latest open item.
Only the item whose move the ask shows gives up its separate row. While the session is working or waiting for input,
each open item keeps its row. A live permission request still needs an answer.

The Desk projection gathers
work and related decisions. `native-desk` draws that packet and displays
unavailable readings alongside the live rows. The page reads in one order: what
asks the user, what the agent is on now with the jobs still running, what it
made, what is next, what waits or is watched, what is set aside, what could not be read, and what is over, folded by the day it
ended whatever kind it was, a day saying which jobs on it failed or were
stopped. A commission opened there stands in the same words `agent.read` uses
(`AgentJob+Standing.swift`), including pending helpers, reports and gaps in sight.
A result wait follows the job through the last report. Open the row for the full answer and check.
The acts beside it are the ones `agent.read` offers on that same attempt, each with what it
does, except the agent's own judgment of the ending. Reminders, timers, the night and the agent's own upkeep end the page.
Automatic parking requires a successful jobs read. A missing jobs file counts
as an empty list. An unreadable jobs file prevents automatic parking, while
explicit deferral can still place an item in Parked.

⌘K includes Desk items wherever the user opens search. Find item narrows the same
palette to active board items. Search everywhere widens it without changing the words.
The palette follows the published Desk and matches alias, full title and project.
Return opens the item, even when a search starts with “close”, “defer” or “note”.
The row offers the note editor, the item's deferral choices and Close. Close checks
that the active item still has the version shown on that row.

## MY QUEUE and waits

MY QUEUE holds what the agent promised or still owes the user, and the steps it set itself. List it with
`app {action:"queue.list"}` or `app {action:"desk.read", args:{query:"my queue"}}`: one compact
row per open step, with what it waits on and what brings it back. Its notes and evidence stay
behind `desk.read {handle}`.

`MyQueue` files a `DeskStep` with `queue.add` and updates its named fields
with `queue.update`; `text` there replaces the step's words whole. A new `when` on a step another party still holds is saved and the receipt's `timing` says the wait still governs until the step is handed back. The step holds its timing or wait, words, habit, [needs](INTENTIONS.md#what-can-still-be-spent) and ending. `desk.close` closes a step as it closes any Desk item; `queue.drop` lets one go by its exact ID.
Queue updates, causal waits, and closure recognize the `desk.` number prefix
regardless of case.
An explicit close by the agent releases a single eligible return
already ended on that step, even if cleanup after the close fails. An
ambiguous or unconfirmed linked judgment is owed for review in Ongoing work.

[After-turn promise capture](INTENTIONS.md#promises-the-agent-makes) preserves an existing
step's instructions. On the reviewed revision, `MyQueue.capture` attaches a proof to the same item
with its aim and condition intact. A new claim takes only its own subjects. An unknown subject
appears as unverified. Other commitments can change the condition.
`DeskStore` commits the step reference and a note for any additional work together. Capture
preserves the item's title subject to the existing withholding rule. Explicit `queue.update`
remains the way to replace the words. A new source quote takes its own evidence
session and turn together. Repeating or omitting the quote keeps the earlier
source. The delivery session and reply route of an existing queue entry stay
with the entry. See [the Desk read](ONE_DOOR.md) for the source pair.

`MyQueue` settles any retained habit result before choosing the step's ending, including for `desk.close` and subtree closes.
Repeated matching closure reads the retained outcome. The
[intentions contract](INTENTIONS.md) owns timing, readiness, causal offers,
promise filing and completion evidence.

[DeskNextMove](../Modules/NativeAgentCore/Sources/DeskCore/Desk/DeskNextMove.swift)
decides who owes the next move. An explicit party takes precedence over an
assignment and the step's filed timing. Ordinary open work the agent takes on or
leaves unassigned goes at once, [once per ready revision](INTENTIONS.md#moments),
in [its own conversation](INTENTIONS.md#a-piece-of-work-has-its-own-conversation) unless a condition holds it.
Its Desk row opens that conversation, and Details opens the item.
`desk.read` and `queue.list` report the effective `next_move`, `when` and
`comes_back`.

A step that needs more than one look carries an aim and [goes on round after round until it is met](INTENTIONS.md#work-goes-on-until-it-is-what-was-asked).
The item keeps the last outcome, work made and seen, and chosen version. Sheet pictures count only when their pixels reach the model.
A pursuit is the agent's own piece of that kind: a reason, an aim that says what would make the agent let it go, and its first
step on the same row, going on while the user is away. Further steps link to it through `lane_of`, and it waits for the
[last live one to end](INTENTIONS.md#when-the-last-pursuit-step-ends). It has no session budget, expiry, score or limit on
how many are open. Reusing an open pursuit for a cited care requires the same title, reason and
whole aim, including what it is compared against. Canceling a step leaves the pursuit open.
Vetoing the pursuit ends it. When the agent finishes a pursuit with a chosen Make version,
the project keeps that version and the act that checked it when recorded. Its link stays on the
project after the result leaves What changed.

Use `desk.wait` with the same handle for board work and queue steps.

| `on` | What happens |
|---|---|
| `"agent"` | Take the item back. Ordinary work goes at once. This replaces a named wait, declared cause or ordinary step timing. Independent dependencies and deferrals still apply. Bound habits, fixed speech, rhythms and card conditions keep their timing. Work the user [stopped](STOP.md#stop-a-piece-of-work) is taken back only in a turn of theirs. |
| `"owner"` | Put the question in `note`. The agent sees the wait on the user's [next verified message](INTENTIONS.md#the-agents-words-for-it) and judges whether to take it back. An unrelated message leaves the wait in place. |
| [A moment](INTENTIONS.md#declared-pursuit-waits) | As in `queue.add` or `queue.update`, give a time, duration, event edge, name, id, subject or event. Use `wait_on` for one send. |
| A list | The first arrival brings the item back once and names the cause. Use `desk.blocked_on` for all Desk dependencies. |

For a saved handoff that names no single contact, the Desk and `desk.read` say the item cannot
come back on its own. If the contact list cannot be read, they say so. The handoff stays in place.

A live Codex or Claude Code send can name the `desk` item directly. The job returns
once [on its own](agent-communication.md#live-session-jobs). For separate follow-up work,
`queue.add {text, wait_for}` files the step and its cause together. A result row naming
a job waits for the job's terminal return. A pickup notice or a question leaves that step waiting.
A line of the agent's own that stopped at a card
waits on that card alone, with no second row for its job. Read an ended job with `agent.read {job}`.
Complete item detail shows a Desk dependency's number, status and title, and reads an `exp:` one in the
experience record as open, settled, unresolved or unavailable.
An offered step stays held if its turn stops or its outcome is uncertain. Check what ran before releasing it.
Unconfirmed notification delivery holds nothing back.
`DeskBlockedOnArgs` and `DeskDeferArgs` require strings for `blocked_on` and
`until`. An explicit empty string clears the corresponding wait. `desk.add`
and `desk.defer` accept local date words in `until`. An item the agent adds keeps the file limits, steering and
conversation of the turn that added it, on a step with no words of its own. Creation or reuse commits
the item, required step and any note or defer date together. `desk.read` accepts the
same words in `updated_on`, with week words filtering the whole local week.
`DeskStore` closes the root and its eligible open descendants in
one locked journal batch for `desk.close` with `subtree:true`. It checks the
supplied root version and all affected checkpoint holds before committing.
The receipt gives `closed` and `handles`, with the root Desk number first.
Without a version check, an already terminal subtree returns
`already` and closes zero rows.

A Desk write that returns its committed operation says `effects:occurred`.
`desk.defer` of a timed MY QUEUE step moves the step through `MyQueue`, which
returns no operation, so it answers with its confirmation alone, as does a `desk.wait` that declares a cause
without a note. `desk.close`, `desk.wait`, `desk.note`,
`desk.set_status`, `desk.blocked_on` and `desk.work_log` hand the door the
operations they committed. `desk.add` hands over the operation for a note it appended.
The door checks admission for `desk.read` on each
affected handle, then compares the fields in one live Desk snapshot directly.
A close checks stored status, a status checks stored status and waiting party,
a handback checks the current step reference, and a blocker change checks
the handles. A removed experience blocker that has settled counts as released.
A note or work log needs the exact text and timestamp in the retained notes,
independent of page size or clipping. A different result is a mismatch.
Denied access or unreadable state leaves the observation unknown.
Title, reference, cadence, notify and ordinary defer writes carry the effect
verdict and their confirmation alone.
An owner wait, from `desk.wait` or a `desk.set_status` of
`waiting on owner`, commits its status and then its note, and one read
establishes both. If saving an owner wait's note throws
or is cancelled after its status committed, the receipt is
`desk_note_unconfirmed` with `effects:occurred`, the status still read back,
and a `desk.read` of the handle; the note is added again only if that read
does not show it. A `desk.wait` that declares a cause with a note answers the
same way when its note does not confirm, carrying the saved `wait_for`.

An unreadable saved mute date counts as unmuted.
The user can still change reminder settings, and direct and urgent Desk notifications
still follow their own consent rules.
Notification checks read the held Desk. The automatic bundled policy receives items with an
unstamped revision under direct or inherited consent, active reminder items and their ancestors.
With no such items the policy runs only for a reminder mute or to clear records of removed items
while reminders are enabled. Edited policies, previews and explicit unmute still receive the full read.
Admission, sequencing and wait receipts count only live dependencies. Reopening checks restored
edges for cycles. Reminder checks look up parents by handle. Settlement rechecks both files under the Desk lock, compares the
observed items and checks the reminder settings. If either changed, the runner reads and proposes again
without repeating the release of held notices.
When only the person's delivery record changes or quiet hours end, the runner checks
for held notices and keeps the next Desk deadline. A held notice the user read
[is let go](EXPERIENCE.md#delivery-and-face) and counts as told. A change of notification
choice that retires a held notice settles the filing quietly. This also lets an elapsed mute
end when the user no longer wants the digest alert. Startup, Desk edits, settings,
policy edits, clock changes and due Desk deadlines take precedence when wakes coincide.
If a notice or digest still needs a delivery stamp, the next wake reconciles it against
the Desk. A failed or interrupted policy check also leaves review pending.

`PartRunStore` owns stopped part checkpoints. While a checkpoint remains, `DeskStore` checks
its reservations under the lock for competing edits. Ordinary turns and ability inputs hold
their own work without Desk reservations.

## Table and pieces

The standing table is a `BoardDocument` surfaced on the Desk. `MakeStudio`
keeps its latest 200 versions, and any older one a step chose, and prunes the rest under the write lock.
The table is the piece `piece.put`, `piece.cross` and `piece.remove` change when `ref` is
left out ([one made thing](ONE_DOOR.md#one-made-thing)); `ToolDispatcher` binds them to its checked edit and readback.
Use `piece.put` with `type` to add an element. An occupied ID then returns
`exists`. Omit `type` and supply an existing ID to edit its named fields.
A shape, container or text can use absolute placement or one anchor
(`beside`, `after`, `under`, `inside` or `cluster`). The edit returns the resolved
rectangle. An exact opening text can guard an edit, a cross or a removal with `if_text`;
on an item card it is the task's title.
Agent edits can set `color` on unlinked shapes, containers and strokes.
Table color validation and both palettes use `BoardDocument.PaintColor`.
`terracotta` paints like `peach`. The saved color name is preserved.
Table stroke readings measure target frames with the same masked linked-card
titles and layout rules as the Mac canvas.
`AppToolExecutor` sends a resident `piece.cross` on a linked card through
`desk.close`. `ToolDispatcher` signs a contact's cross on a linked card
and lets that contact take back its own cross. `crossed` names an unlinked mark's end
state, so a mark already in it stays as it is; without it the mark toggles.
The published drawing carries `marks: 1`, which tells an iPhone that this Mac
reads the end state and the opening words of a cross or removal. The controls
read "Cross off", "Uncross" or "Close task" by what will happen, and a card whose
task is closed offers none.
`piece.remove` removes the element with its arrows.

`MakeStudio` keeps a piece's versions by ref. `make.add` adds a version when supplied
the existing ref, and is refused when the user has changed the piece by hand since the version
it was made from ([the version an act saw](ONE_DOOR.md)). A file is kept under the type its bytes
have, and a file from a path that was shelved before is that piece's next version. With `content` and no `name`, it keeps the latest version's file type.
An open board item's `on_the_table` lists the pieces it puts on the table.
A piece on the Desk page opens the piece itself: in Make on the Mac, as its own page
(`page:desk/made:<ref>`) on the iPhone, where **What I made** lists the newest 200.
Closed items retain their links in `linked_evidence`.
New pieces supplied as `content` need `name`; a name with no file type takes one read from the content. `make.read` lists the ref's versions, its unshown takes and what the user said of it.
`make.remove` moves a piece's folder with every version and take to the Trash. A piece the user changed by hand
since the agent last read it stays. The receipt keeps the name, ref, version count and the exact folder's identity
and locations. Put back restores that folder with its links. If another piece holds the ref, the user can accept
a new ref for the returning piece. The existing piece keeps its links and the restored row opens the new ref.

## Reading a work result

`WorkOverviewRead` projects Desk, approval and Inbox evidence. The
[experience record](EXPERIENCE.md) holds outcome and delivery evidence for
work that crosses surfaces. A Desk mutation's act keeps the handle its receipt
returned and the reason the call stated ([what an act keeps](EXPERIENCE.md#what-an-act-keeps)),
so an item's history with the agent outlives the receipt detail. An open request can survive an unavailable
reading. `DeskFaceEditors` sends Mac edits through the body.

On the Mac, an open Desk item or execution supplies its own link and title to the
ask bar. The board and each open item keep separate drafts.

Reply on the Mac answers where the question is. It takes the item in
the user's hand with its question as it was asked, puts the caret in the
page's own ask bar (in the chat, its composer) and leaves the page and the chat's draft alone. Words typed for a
question belong to that question: another Reply shows an empty line, and the first one brings its words back. The words go
through the one send, to the conversation active at Return. The body reads the item again as they are sent and tells the agent its address,
the question they answer, and whether it still waits, changed, closed or left the Desk; the words always go. The row and the
opened item say the answer went, what the turn that got it is doing and how it ended if it failed, was stopped or can't be
known, until that question leaves the waiting list. An item whose question an approval owns has no Reply: it is answered at the
approval. An item that asks nothing has Discuss, which takes the item in hand by its title.
