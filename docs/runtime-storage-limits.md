# Runtime storage limits

This answers how long diagnostic evidence stays readable, when the runtime
reclaims its storage, and which evidence the Inbox keeps in view.

## Experience details

`ExperienceStore` keeps ordinary turn traces and standalone receipts as details
in the [experience record](EXPERIENCE.md#storage), which owns detail retention,
row size and compaction. Pruning and compaction run at a quiet moment after a
turn, never inside a write: when no resident turn is open. Compaction waits while
the volume's free space is less than the record's size, and the pass is then
deferred, not completed. A prune or compaction that fails is owed
`experiences.maintenance` repair, which only a completed pass settles; the writes
before it stand. The record accounts for its own size in the storage card: the
file's size and its reusable free pages, both from SQLite's page counts. Clean Up
keeps the record.

`record.read` reads in pages of at most 200 rows and 256 KiB, one row
always fitting, clips a detail larger than the result retention limit less 64 KiB
and names its full size, and continues by `before` and `skip`.

`TurnTraceEvent` summarizes ordinary payloads at 12 KiB. Model-call receipts use
the detail row ceiling. Tool dispatch keeps the inline result within the shared
8,000-byte limit or carries its retained reference. A context snapshot keeps
its complete redacted `feelingFrame` within the detail ceiling. See
[Subconscious](SUBCONSCIOUS.md#what-reaches-the-model) for what that field measures.

`ProviderToolResultRecoveryStore` keeps a redacted result head up to 4 MiB
under `tool_results/` and names a cut in its reference and body. Its store-time
cleanup uses the experience detail horizon, checks once per day per root after
success, and retries a failed cleanup on the next store. It removes only regular
files named as result handles; any other entry stays.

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
| `FaceLinkLog` | The body and Face keep `diagnostics/FaceLink.log`, with turnover at 32 MiB. The writer attempts to preserve one previous copy, truncates the current file and records turnover, including a failed copy's cause. |

`appendPathOwnedJSONL` checks both feeds on the first append and every 128
appends after that, allowing up to 127 extra rows between checks. LF and CRLF
rows count alike. The activity feed reserves samples of rare kinds.

`DataRootDiskHygieneCheck` reports oversized state and offers cleanup through
the user's Inbox. `MaintenanceBackgroundWork` owns the cleanup offer and execution.
A local day is recorded as complete after disk accounting and notice handling succeed,
or as partial when the scan reached its entry or depth bound. A partial reading is never
reported as a clean disk; when nothing tripped it keeps the prior notice, and when
something tripped its notice is filed as usual.

## Recovery and cutoff artifacts

`ProviderOutputDiagnostics` saves redacted cutoff output and reason under
`diagnostics/cutoffs/` and keeps the newest 100 text files on write. The Codex
adapter's `codex.reply.produced` receipt can carry the saved path or the retention
failure even if the caller stopped waiting. The [Stop law](STOP.md) governs
settlement.

## Notification inbox

`ForPerson` keeps every open user matter and every Inbox row not yet put
away, whatever its age, plus two windows of the 500 most recently touched:
settled Inbox rows, and matters that never show as a row. At launch the
windows read only the last 30 days; while running each keeps its own 500,
and an exact matter outside them is still read by id from the experience
record ([delivery and face](EXPERIENCE.md#delivery-and-face)). Approval decisions and
phone readback follow the [approval contract](approval-schema.md).
