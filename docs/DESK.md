# Desk vocabulary

This guide answers where the agent's durable work lives, how to address and
read it, and who owns waits, reservations and the table.

## Items and evidence

`SwiftNativeDeskStore` owns the journal and the materialized `DeskState`.
Validated operations commit under the store's lock, with earlier operations
in an atomic batch visible to later checks in that batch. Failure to read
required journal evidence leaves that reading unavailable.

A `DeskItem` has a stable handle and a permanent visible number.
`DeskState.matching` resolves a handle, number, `desk.<number>`,
`#<number>`, number with title or exact title. Where a name is ambiguous, use the handle.
Read with `app {"page":"desk"}` and open a row by its item address.
`SwiftToolDispatcher` owns `desk.read` paging for notes, refs, detail and
archived rows. `waiting_on_user:true` filters the live list by recorded Desk
owner waits and MY QUEUE steps filed for user messages or presence. A
descriptive wait counts when it names the user by their saved profile name.
Follow the returned offsets. Read a finished item by exact handle with
`include_archived:true`. `next_archive_read` carries further archive pages.
A failed archive read carries its cause.

After a committed write, a failed `SwiftToolDispatcher` confirmation read
reports `desk_confirmation_unavailable` with `effects:occurred` and the
handle. Read that handle before repeating the mutation.

A `DeskRef` links an item to evidence such as a transcript, approval or
artifact. Owners retain their own evidence. The Desk projection gathers
work and related decisions. `native-desk` draws that packet and displays
unavailable readings alongside the live rows.

## MY QUEUE and waits

MY QUEUE holds what the agent promised or still owes the user. List it with
`app {action:"desk.read", args:{query:"my queue"}}`.

`MyQueue` files a `DeskStep` with `queue.add` and updates its named fields
with `queue.update`. The step holds the timing or causal wait, words, habit
and ending where declared. Use `queue.done` or `queue.drop` with its exact ID.
`MyQueue` settles any retained habit result before closing the step.
Repeated matching closure reads the retained outcome. The
[intentions contract](INTENTIONS.md) owns timing, readiness, causal offers,
promise filing and completion evidence.

`DeskSequencing` reads dependencies on other Desk work. A declared pursuit
wait follows the [causal wait contract](INTENTIONS.md#declared-pursuit-waits).
`DeskBlockedOnArgs` and `DeskDeferArgs` require strings for `blocked_on` and
`until`. An explicit empty string clears the corresponding wait. `desk.add`
and `desk.defer` accept local date words in `until`. `desk.read` accepts the
same words in `updated_on`, with week words filtering the whole local week.
`SwiftNativeDeskStore` closes the root and its eligible open descendants in
one locked journal batch for `desk.close` with `subtree:true`. It checks the
supplied root version and all affected checkpoint holds before committing.
The receipt gives `closed` and `handles`, with the root Desk number first.
Without a version check, an already terminal subtree returns
`already` and closes zero rows.

After `desk.close`, `desk.wait` and `desk.note` commit, the door uses
`desk.read` with the canonical handle from each committed operation.
A subtree close reads each affected handle. A descriptive wait reads the
stored status and waiting party. A dependency wait reads the blocker handles.
A note can be committed while its
world verdict remains `unknown` because the note projection carries no
identity that attributes a visible note to that operation.

`PartRunStore` owns stopped part checkpoints. `SwiftNativeDeskStore` keeps
their reservations on the referenced live items while the checkpoint is
retained. Ordinary turns and ability inputs hold their own work without
taking a Desk reservation.

## Table and pieces

The standing table is a `BoardDocument` surfaced on the Desk. `MakeStudio`
keeps its latest 200 versions and prunes older versions under the write lock.
`SwiftToolDispatcher` binds table actions to its checked edit and readback.
Use `table.put` with `type` to add an element. An occupied ID then returns
`exists`. Omit `type` and supply an existing ID to edit its named fields.
A shape, container or text can use absolute placement or one anchor
(`beside`, `after`, `under`, `inside` or `cluster`). The edit returns the resolved
rectangle. An exact opening text can guard an edit with `if_text`.
`AppToolExecutor` sends a resident `table.cross` on a linked card through
`desk.close`. `SwiftToolDispatcher` signs a contact's cross on a linked card
and lets that contact take back its own cross. An unlinked mark toggles.
`table.remove` removes the element with its arrows.

`MakeStudio` keeps a piece's versions by ref. `make.add` adds a version when supplied
the existing ref. With `content` and no `name`, it keeps the latest version's file type.
New pieces supplied as `content` need `name` with a file type. `make.read` lists versions of the ref.
`make.remove` moves a piece's folder, with every version, to the Trash.

## Reading a work result

`WorkOverviewRead` projects Desk, approval and Inbox evidence. The
[experience record](EXPERIENCE.md) holds outcome and delivery evidence for
work that crosses surfaces. An open request can survive an unavailable
reading. `DeskFaceEditors` sends Mac edits through the body.
`DeskWindowPresentation` waits for the acknowledged draft before reporting
that a reply draft opened.
