# Desk vocabulary

This guide answers where the agent's durable work lives, how to address and
read it, and who owns waits, reservations and the table.

## Items and evidence

`DeskStore` owns the journal and the materialized `DeskState`.
Validated operations commit under the store's lock, with earlier operations
in an atomic batch visible to later checks in that batch. Failure to read
required journal evidence leaves that reading unavailable.
Once an append is durable, a compaction failure is logged separately. The store
records pending compaction before replacing the base or tail. A later append
retries pending compaction even when the visible tail is below the usual threshold.

The live Desk uses `desk/desk_ops_base.json` and `desk/desk_ops.jsonl`.
Before compaction publishes a new base, it durably retains one generation in
`desk/desk_ops_base.prev.json` and `desk/desk_ops.prev.jsonl`. The previous
base file binds the seed base, compaction timestamp and work-retention day to
the retained journal by digest. During publication, `desk/desk_ops.prev.pending.jsonl`
holds the staged journal until it takes the retained journal's place. The digest
identifies which journal the previous base describes. The first compaction
records an empty seed explicitly.

Local restore points capture the base, journal and their two retained `.prev`
files under the Desk journal lock, along with any pending compaction marker and
staged journal. A local restore applies and verifies that membership under the
same lock, including absent files. An interrupted restore resumes from its sealed
backup before the app opens the Desk. Older points with no Desk files leave the
current Desk where it is. Off-disk capture includes the Desk folder.

Call `desk.repair` when the Desk refuses a damaged base or journal. Repair
copies each original it rewrites to a sibling `<name>.damaged-<unix seconds>`
file, reports unreadable records and orphan operations by physical line, and
adds a system note to each affected live item. If an interrupted compaction's
boundary record is damaged, repair also reports any lines it can verify were
already folded into the base. Most orphan operations have no effect on replay.
Repair also completes pending compaction when the checked journal or retained
generation establishes the boundary.
An orphan `archive_item` still marks its handle archived, so setting it aside
can make a later-created item with that handle visible. A damaged base is rebuilt
by replaying the checked previous generation with its recorded work-retention day.
If the Desk's compacted state cannot be read or rebuilt, the user can restore a
verified local point that captured the Desk under Trust → Advanced → Backups.
For an iCloud Drive → NativeAgent-Backups snapshot, first
[verify and unpack the copy](canonical_data_paths.md#off-disk-recovery).
Quit NativeAgent, move the current `desk` folder aside and copy `data/desk` into the active data
root before reopening NativeAgent.

A `DeskItem` has a stable handle and a permanent visible number.
`DeskState.matching` resolves a handle, number, `desk.<number>`,
`#<number>`, number with title or exact title. Where a name is ambiguous, use the handle.
Read with `app {"page":"desk"}` and open a row by its item address.
`desk.read` lists board or query results in `items`. For a live item,
`desk.read {handle}` returns `record` and three sibling arrays. `children`
holds its direct parts, `notes` starts with the newest note and `linked_evidence`
holds its refs. Each can be empty. `offset`, `total` and `has_more` describe
`items` or `children`. Follow `next_read`, `next_notes` and `next_links` for
their respective pages. With `detail_offset`, read `record` and `detail_text`.

`waiting_on_user:true`, Home's Waiting on you row and the phone
question all use the owner case of `DeskNextMove`. A message or presence trigger
is an event. It asks nothing of the user. The reserved party `owner` (also
`user` or `human`) and an exact saved name identify the user. For older waits
this includes exact first names and names preserved by `personality.user_name`.
A longer description beginning with one of those names stays a separate wait.
Follow the returned offsets. Read a finished item by exact handle with
`include_archived:true`. Archived rows are in `archives.items` and
`next_archive_read` carries further archive pages.
A failed archive read carries its cause.
An exact live handle can also name an Inbox card. `desk.read` reports an
unreadable Inbox when the handle requires a card lookup. Door pages use the
same lookup for their supported card aliases and can still serve a visible
page row directly.

After a committed write, a failed `ToolDispatcher` confirmation read
reports `desk_confirmation_unavailable` with `effects:occurred` and the
handle. Read that handle before repeating the mutation.

A `DeskRef` links an item to evidence such as a transcript, approval or
artifact. `desk.add_ref` accepts only fields belonging to the selected reference
kind. Owners retain their own evidence. The Desk projection gathers
work and related decisions. `native-desk` draws that packet and displays
unavailable readings alongside the live rows.
Automatic parking requires a successful jobs read. A missing jobs file counts
as an empty list. An unreadable jobs file prevents automatic parking, while
explicit deferral can still place an item in Parked.

Global Palette search uses Desk's published board and refreshes when the Desk
search rows or their availability change.

## MY QUEUE and waits

MY QUEUE holds what the agent promised or still owes the user. List it with
`app {action:"queue.list"}` or `app {action:"desk.read", args:{query:"my queue"}}`: one compact
row per open step, with what it waits on and what brings it back. Its notes and evidence stay
behind `desk.read {handle}`.

`MyQueue` files a `DeskStep` with `queue.add` and updates its named fields
with `queue.update`; `text` there replaces the step's words whole. A new `when` on a step another party still holds is saved and the receipt's `timing` says the wait still governs until the step is handed back. The step holds the timing or causal wait, words, habit
and ending where declared. Use `queue.done` or `queue.drop` with its exact ID.
Queue updates, causal waits, and closure recognize the `desk.` number prefix
regardless of case.
An explicit queue close by the agent releases a single eligible return
already ended on that step, even if cleanup after the close fails. An
ambiguous or unconfirmed linked judgment is owed for review in Ongoing work.

[After-turn promise capture](INTENTIONS.md#promises-the-agent-makes) preserves an existing
step's instructions. On the reviewed revision, `MyQueue.capture` keeps or changes its condition
and `DeskStore` commits the step reference and a note for any additional work together. Capture
preserves the item's title subject to the existing withholding rule. Explicit `queue.update`
remains the way to replace the words. A new source quote takes its own evidence
session and turn together. Repeating or omitting the quote keeps the earlier
source. The delivery session and reply route of an existing queue entry stay
with the entry. Older steps with no recorded evidence session never infer it
from the delivery route. See [the Desk read](ONE_DOOR.md) for the source pair.

`MyQueue` settles any retained habit result before choosing the step's ending, including for `desk.close` and subtree closes.
Repeated matching closure reads the retained outcome. The
[intentions contract](INTENTIONS.md) owns timing, readiness, causal offers,
promise filing and completion evidence.

[DeskNextMove](../Modules/NativeAgentCore/Sources/DeskCore/Desk/DeskNextMove.swift)
decides who owes the next move. An explicit party takes precedence over an
assignment and the step's filed timing. Ordinary open work the agent takes on or
leaves unassigned comes back in free time [once per ready revision](INTENTIONS.md#moments)
unless a condition holds it.
`desk.read` and `queue.list` report the effective `next_move`, `when` and
`comes_back`. Saved step references retain the filing history.

A pursuit stays on the board. Its steps link to it through `lane_of`.
While a step is live, the pursuit waits for the last live step to end.
When that happens, the Desk names the ended step and the
[one return on the agent's own turn](INTENTIONS.md#when-the-last-pursuit-step-ends).
After that return is spent, a pursuit with no step or wait reads
`no automatic return`. A declared wait keeps its own cause.
Canceling a step leaves the pursuit open. Vetoing the pursuit ends it.

Use `desk.wait` with the same handle for board work and queue steps.

| `on` | What happens |
|---|---|
| `"agent"` | Take the item back. Ordinary work returns in free time. This replaces a named wait, declared cause or ordinary step timing. Independent dependencies and deferrals still apply. Bound habits, fixed speech, rhythms and card conditions keep their timing. |
| `"owner"` | Put the question in `note`. The agent sees the wait on the user's [next verified message](INTENTIONS.md#the-agents-words-for-it) and judges whether to take it back. An unrelated message leaves the wait in place. |
| Another name, conversation or description | Hold for that party or condition until handed back. For automatic return on a contact's reply use the send's `wait_on` id. |
| A Desk or experience id, or a list | `DeskSequencing` holds the work until the dependencies settle. |
| `{at}`, `{happening}` or `{desk}` | A [declared cause](INTENTIONS.md#declared-pursuit-waits) replaces a described block on a pursuit, queue step or other carried item and brings it back when that cause arrives. |

A live Codex or Claude Code send needs no wait: its job returns the answer
to the conversation that sent it, once. Read an ended job with `agent.read {job}`.
Complete item detail checks each named dependency in the recorded experience
store without initializing it. It reports open, settled, unresolved or unavailable.
`DeskBlockedOnArgs` and `DeskDeferArgs` require strings for `blocked_on` and
`until`. An explicit empty string clears the corresponding wait. `desk.add`
and `desk.defer` accept local date words in `until`. A new item and its
initial defer date commit together. `desk.read` accepts the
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
operations they committed, and the door reads them back with one `desk.read`
per affected handle: a close by its stored status, a status by its stored
status and waiting party, a handback that refiles a step by its current
`step_ref`, a blocker change by its blocker handles, and a note
or work log by a note with the operation's timestamp and exact text. A note the
read clips, or one missing from a read whose notes continue, is `unknown`, not
a mismatch. Title, reference, cadence, notify and ordinary defer writes carry
the effect verdict and their confirmation, with no observation. A subtree
close reads each affected handle.
A descriptive wait, from `desk.wait` or a `desk.set_status` of
`waiting on …`, commits its status and then its note, and one read
establishes both. A dependency wait commits its blockers, status and note
together and is read the same way. If saving a descriptive wait's note throws
or is cancelled after its status committed, the receipt is
`desk_note_unconfirmed` with `effects:occurred`, the status still read back,
and a `desk.read` of the handle; the note is added again only if that read
does not show it. A `desk.wait` that declares a cause with a note answers the
same way when its note does not confirm, carrying the saved `wait_for`.

An unreadable saved mute date counts as unmuted.
The user can still change reminder settings, and direct and urgent Desk notifications
still follow their own consent rules.
Notification checks use the Desk's existing replay of the base and operation log.
They count direct blockers with the same rule as sequencing and look up parents
by handle. Settlement rechecks both files under the Desk lock, compares the
observed items and checks the reminder settings before accepting the proposal.
When only the person's delivery record changes or quiet hours end, the runner checks
for held notices and keeps the next Desk deadline. Startup, Desk edits, settings,
policy edits, clock changes and due Desk deadlines take precedence when wakes coincide.
If a notice or digest still needs a delivery stamp, the next wake reconciles it against
the Desk. A failed or interrupted policy check also leaves review pending.

`PartRunStore` owns stopped part checkpoints. `DeskStore` keeps
their reservations on the referenced live items while the checkpoint is
retained. Ordinary turns and ability inputs hold their own work without
taking a Desk reservation.

## Table and pieces

The standing table is a `BoardDocument` surfaced on the Desk. `MakeStudio`
keeps its latest 200 versions and prunes older versions under the write lock.
`ToolDispatcher` binds table actions to its checked edit and readback.
Use `table.put` with `type` to add an element. An occupied ID then returns
`exists`. Omit `type` and supply an existing ID to edit its named fields.
A shape, container or text can use absolute placement or one anchor
(`beside`, `after`, `under`, `inside` or `cluster`). The edit returns the resolved
rectangle. An exact opening text can guard an edit with `if_text`.
Agent edits can set `color` on unlinked shapes, containers and strokes.
Table color validation and both palettes use `BoardDocument.PaintColor`.
`terracotta` paints like `peach`. The saved color name is preserved.
Table stroke readings measure target frames with the same masked linked-card
titles and layout rules as the Mac canvas.
`AppToolExecutor` sends a resident `table.cross` on a linked card through
`desk.close`. `ToolDispatcher` signs a contact's cross on a linked card
and lets that contact take back its own cross. An unlinked mark toggles.
`table.remove` removes the element with its arrows.

`MakeStudio` keeps a piece's versions by ref. `make.add` adds a version when supplied
the existing ref. With `content` and no `name`, it keeps the latest version's file type.
An open board item's `on_the_table` lists the pieces it puts on the table.
Closed items retain their links in `linked_evidence`.
New pieces supplied as `content` need `name`; a name with no file type takes one read from the content. `make.read` lists versions of the ref.
`make.remove` moves a piece's folder, with every version, to the Trash.

## Reading a work result

`WorkOverviewRead` projects Desk, approval and Inbox evidence. The
[experience record](EXPERIENCE.md) holds outcome and delivery evidence for
work that crosses surfaces. A Desk mutation's act keeps the handle its receipt
returned and the reason the call stated ([what an act keeps](EXPERIENCE.md#what-an-act-keeps)),
so an item's history with the agent outlives the receipt detail. An open request can survive an unavailable
reading. `DeskFaceEditors` sends Mac edits through the body.
`DeskWindowPresentation` waits for the acknowledged draft before reporting
that a reply draft opened.
