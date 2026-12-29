# Runtime storage limits

How long diagnostic evidence stays readable, what trims it, and which evidence the Inbox keeps in view.

## Experience details

`ExperienceStore` keeps ordinary turn traces and standalone receipts as details
in the [experience record](EXPERIENCE.md#storage), which owns how long a detail stays, its
size and when it is pruned. The record is never rewritten whole: the pages a prune frees are written again. It accounts for
its own size in the storage card: the file's size and its reusable free pages, both from
SQLite's page counts. Clean Up keeps the record. What `record.read` gives at once is
[its own](EXPERIENCE.md#reading-the-agents-own-record).

`TurnTraceEvent` summarizes ordinary payloads at 12 KiB. Model-call receipts use
the detail row ceiling. Tool dispatch keeps the inline result within the shared
8,000-byte limit or carries its retained reference. A context snapshot keeps
its complete redacted `feelingFrame` within the detail ceiling. See
[Subconscious](SUBCONSCIOUS.md#what-reaches-the-model) for what that field measures.

## Results, pictures and files

`ProviderToolResultRecoveryStore` keeps a redacted result head up to 4 MiB
under `tool_results/`. `ChatToolDispatchTracer` uses 256 KiB when dispatch evidence
includes `reader`. A cut is marked in both reference and body. These are disk limits.
[The running program and turn have separate limits](ONE_DOOR.md#three-limits-on-a-read). The store also keeps
every picture a model was shown, as `picture-<id>`, so `reply.attach` and `chat.post`
can send it later, and each screen a step showed the user in the Work pane, as
`picture-seen-<hash>`, which its line in an opened work fold draws. Its store-time
cleanup uses the experience detail horizon, checks once per day per root after
success, and retries a failed cleanup on the next store. It removes only regular
files named as result handles or pictures; any other entry stays.

What goes with a reply is copied once, under the hash of its own bytes, into `generated_images/replies/`, as a clone that
takes no room while the original stands; a smaller copy made for a door that takes less stands beside it; a file already there is used again only when its bytes match. A piece written out for others stands in Make under
`make/<ref>/out/vN/<mark>/` and stays with the piece. The files a version was made from, and the pictures
a document names, are cloned read-only into `make/<ref>/sources/vN/`, never rewritten there, and go with the piece. A take is such a clone too: nothing removes one by a rule.

The window keeps [what it last held](../Modules/NativeAgentCore/FACE_LINK.md#before-the-body-joins)
in `window_picture/`. `HeldPicture` trims resting conversations toward a total of 12
in memory, releasing eligible resting conversations under memory pressure. Disk holds
the last rows of the newest 24 listed conversations with messages, one file per page
and one for the list. The window rewrites each in place. `window_words/`
holds [what the user has not sent](canonical_data_paths.md#other-durable-owners). Copies leave both out.

`ContextFedRecord` keeps the last saved context per conversation in
`diagnostics/fed/`. The latest save's publication record in
`diagnostics/fed-publications/` lets the disclosure show a recorded failure or
unconfirmed save alongside that saved context after restart. If the publication
record itself cannot be saved, the app can show that error for its current session.

## Rotating feeds and captures

| Owner | Evidence and retention |
|---|---|
| `JSONLPathOwnedCapPolicy` | `activity/events.jsonl` and `telegram/receipts.jsonl` trim from over 5,000 rows to 4,000 rows. |
| `BrowserCaptureCache` | Browser captures share 128 MiB, 256 groups and seven days, enforced on writes. An artifact is limited to 16 MiB and a group to 32 MiB. Eviction groups only recognized regular capture files and skips unknown names and symlinks. |
| `AppToolExecutor` | Page PNGs in `diagnostics/page_shots/` trim after a save, at seven days, 64 files and 64 MiB. The current PNG is protected even if it exceeds the byte target. A trim failure returns the saved path before delivery. A delivered inline PNG owns its bytes independently of later file rotation. |
| `FaceLinkLog` | The body and Face keep `diagnostics/FaceLink.log`, with turnover at 32 MiB under an exclusive lock. The writer attempts to preserve one previous copy, truncates the current file and records turnover, including a failed copy's cause. |

`appendJSONLCapped` checks `activity/events.jsonl` and `telegram/receipts.jsonl` on the first append and every 128
appends after that, allowing up to 127 extra rows between checks. LF and CRLF
rows count alike. The activity feed reserves samples of rare kinds.

`DataRootDiskHygieneCheck` reports oversized state and offers cleanup through
the user's Inbox. `MaintenanceBackgroundWork` owns the cleanup offer and execution.
Clean Up checks the selected card under its offer lock. A settled card cannot act on a later offer.
A local day is recorded as complete after disk accounting and notice handling succeed. When
part of the disk could not be read the day stays owed and the prior notice stands.

## Recovery and cutoff artifacts

`ProviderOutputDiagnostics` saves redacted cutoff output and reason under
`diagnostics/cutoffs/` and keeps the newest 100 text files on write. The Codex
adapter's `codex.reply.produced` receipt can carry the saved path or the retention
failure even if the caller stopped waiting. The [Stop law](STOP.md) governs
settlement.

## Notification inbox

`ForPerson` keeps every open user matter, everything the user does not know yet and every
Inbox row not yet put away, whatever its age, plus two windows of the 500 most recently touched:
settled Inbox rows, and matters that never show as a row. At launch the
windows read only the last 30 days; while running each keeps its own 500,
and an exact matter outside them is still read by id from the experience
record ([delivery and face](EXPERIENCE.md#delivery-and-face)). Approval decisions and
phone readback follow the [approval contract](approval-schema.md).
