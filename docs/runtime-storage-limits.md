# Runtime storage limits

This answers how long diagnostic evidence stays readable, when the runtime
reclaims its storage, and which evidence the Inbox keeps in view.

## Experience details

`ExperienceStore` keeps ordinary turn traces and standalone receipts as details
in the [experience record](EXPERIENCE.md#storage), which owns detail retention,
row size and compaction.

`TurnTraceEvent` summarizes ordinary payloads at 12 KiB. Model-call receipts use
the detail row ceiling. Tool dispatch keeps the inline result within the shared
8,000-byte limit or carries its retained reference. A context snapshot keeps
its complete redacted `feelingFrame` within the detail ceiling. See
[Subconscious](SUBCONSCIOUS.md#what-reaches-the-model) for what that field measures.

`ProviderToolResultRecoveryStore` keeps a redacted result head up to 4 MiB
under `tool_results/` and names a cut in its reference and body. Its store-time
cleanup uses the experience detail horizon, checks once per day per root after
success, and retries a failed cleanup on the next store.

## Rotating feeds and captures

| Owner | Evidence and retention |
|---|---|
| `JSONLPathOwnedCapPolicy`, enforced by `appendPathOwnedJSONL` | `activity/events.jsonl` and `telegram/receipts.jsonl` trim at a 5,000-row trigger toward 4,000 rows. The activity feed reserves samples of rare kinds. First-append and 128-append stride checks permit up to 127 rows of overshoot between checks. Both feeds use soft 4 MiB bookkeeping triggers and have no hard byte ceiling. |
| `BrowserCaptureCache` | Browser captures share 128 MiB, 256 groups and seven days, enforced on writes. An artifact is limited to 16 MiB and a group to 32 MiB. Eviction groups only recognized regular capture files and skips unknown names and symlinks. |
| `AppToolExecutor` | Page PNGs in `diagnostics/page_shots/` trim after a save, at seven days, 64 files and 64 MiB. The current PNG is protected even if it exceeds the byte target. A trim failure returns the saved path before delivery. A delivered inline PNG owns its bytes independently of later file rotation. |
| `FaceLinkLog` | The body and Face keep `diagnostics/FaceLink.log`, with turnover at 32 MiB. The writer attempts to preserve one previous copy, truncates the current file and records turnover, including a failed copy's cause. |

`DataRootDiskHygieneCheck` reports oversized state and offers cleanup through
the user's Inbox. `MaintenanceBackgroundWork` owns the cleanup offer and execution.

## Recovery and cutoff artifacts

`ProviderOutputDiagnostics` saves redacted cutoff output and reason under
`diagnostics/cutoffs/` and keeps the newest 100 text files on write. The Codex
adapter's `codex.reply.produced` receipt can carry the saved path or the retention
failure even if the caller stopped waiting. The [Stop law](STOP.md) governs
settlement.

## Notification inbox

`ForPerson` starts its reading with open user matters and up to 500 recent
matters from the last 30 days. It trims its oldest settled readings toward 500
while retaining their source in the experience record. Approval decisions and
phone readback follow the [approval contract](approval-schema.md).
