# Canonical data paths

This answers which root an operation belongs to, where to find its durable
record, and what a local restore carries into the next data-root life.

## Durable replacement

`DurableFiles.writeDataAtomicDurable` flushes the replacement
file with checked `F_FULLFSYNC`, renames it, then checks `fsync` on the parent
directory. A directory-sync failure after rename can leave the replacement
visible with durability unproven. The writing owner reconciles that exact
destination before retrying.

## Root resolution

`PersistenceCore.defaultDataRoot()` resolves the process root once. It uses a
nonempty `NATIVE_AGENT_DATA_ROOT` literally, then a stamped checkout's `data/`,
then the installation's Application Support folder. The canonical public
installation uses `~/Library/Application Support/NativeAgent`. The resolver
selects a location without creating it.

Public-release startup requires the canonical public bundle identifier and a
`VERSION` resource, with no development `REPO_PATH` stamp. Startup and Doctor
read the same version-one install marker. A missing marker can be initialized
in place. Startup logs an unreadable or unsupported marker and continues with
the selected root. Doctor reports the fault, and the marker stays on disk for
repair.

`defaultPersonaRoot(dataRoot:)` puts checkout persona beside checkout data
and other persona inside their supplied data root.
[The self the agent holds in mind](AGENT_IS_THE_APP.md#the-self) lives only in
`memory/memory.sqlite`, and persona documents an earlier version kept there are
read once, at Arrival, and never again; no other file there is read as the
self or as guidance. Backup, export and the privacy map carry the folder as files.
`NativeAgentWorkspaceRoot`
resolves the workspace from a trimmed, tilde-expanded
`NATIVE_AGENT_WORKSPACE_ROOT`, checkout `workspace/`, or data-root
`workspace/`, in that order. Relative file paths start in the workspace
when the file route uses that base. A leading slash is absolute.
`NativeAgentWorkspaceRoot` preserves literal percent characters in path
spelling and decodes URL escapes for an explicit `file:` URL. Move and
trash resolve the parent and act on the named entry, including a symlink
itself. [The threat model](threat-model.md#files-and-processes) owns the
authority and path fences.

`files.trash` coordinates access to iCloud Drive items so macOS can make
the item available before moving it to the Trash. If macOS cannot make
a recoverable move, the action reports the cause and stops.

## Conversation transcripts

`ChatSessionIndexFile` owns `chat/sessions.json`; [session conversations](session-conversations.md)
owns the meaning of its rows. `ContactThread` appends or replaces JSONL
transcripts in `chat/messages/<sessionId>.jsonl`. New empty rows start with
generation zero; transcript transactions advance the stored generation.
`ChatSessionRetention` saves the archived transcript and its locator before
removing the hot index row, then removes hot bytes. Every archival reason reads
the transcript through the same check: an index that records messages with
missing, empty or unreadable bytes prevents archival, keeps the hot row and owes
`chat.archive` repair under a digest of the conversation, and a manual archive
also fails. An indexed empty conversation can be archived with an empty transcript. An interrupted manual archive can reuse
its matching archive row and identical cold bytes before removing the hot
index row. On restore, a locator-free row with `messageCount: 0` contributes
no cold bytes and preserves any hot transcript. Other locator-free rows
require repair before opening.

`SessionHistoryReader` defaults to the hot transcript and checks a supplied
transcript URL against the resolved `chat/messages` and `chat/archive/messages`
directories. `ChatSessionRetention` owns the archive locators that callers
resolve before passing an archived URL. Exact `chat.message` coverage reports a
gap when an indexed archive transcript is missing. A readable matching row can
still be returned with incomplete coverage. `ChatHistoryIndex` owns the derived
SQLite history projection in `chat/index/history.sqlite`. The projection keeps
each message’s recorded attribution with its searchable words. On first write
access to a version 3 index, the app recreates the derived tables together
as version 4. Launch repair and on-demand reads populate them from the
unchanged transcripts. After committing an append or replacement, `TurnRunner`
queues that transcript for indexing. At launch the
session and history indexes share one inventory of hot files and archive
locators. History compares inode, byte count and modification time with a
single read of the manifests and their projection checks. Only new, changed
or invalid entries need absorption. A missing projected line, outdated
projector or missing tool receipt invalidates its entry. Paths absent from
the inventory release their references, and shared rows remain until the
last reference goes.

The [context history contract](conversation-context-history.md) owns replay
selection; the [Face](../Modules/NativeAgentCore/FACE_LINK.md) draws bounded
transcript readings without changing the stored conversation.

### Conversation scratch

`ChatSessionScratch` owns `chat/sessions/<sessionId>/scratch.json` under a writer
lock. A missing file reads empty. A malformed file fails its read. The private
`__private_working_memory` field holds up to 1,200 characters for the serving
conversation and is omitted by public scratch reads. Empty text explicitly
releases it. Off-disk backup includes scratch; local restore, production export
and phone transcript sync skip it.

## Other durable owners

All paths below are relative to the selected data root.

| Path | Owner and purpose |
|---|---|
| `life-id` | `DataRootLife`, the restore boundary for resumable work |
| `chat/pinned_session_ids.json` | `ChatSessionRetention`, ordered conversation pins and any phone snapshot request still owed for a saved pin |
| `chat/proactive_speech.json` | `ProactiveSpeechState`, [proactive speech claims](#proactive-speech-claims) |
| `chat/hand.json` | `AppToolExecutor.Hand`, the drawn hand kept across launches: its data root and life, its verbs, the drawn `app` schema's digest, each ability's content digest and the authored actions at the drawing, and its use stamp. Unreadable or foreign means the next launch draws afresh; when a kept drawing survives relaunch is [One door](ONE_DOOR.md#one-door-every-action)'s rule. |
| `memory/memory.sqlite` | `MemoryV2`, [durable memory](MEMORY_SYSTEM_MAP.md) including optional presentation choices, [the self](AGENT_IS_THE_APP.md#the-self) with its history, and [the agent's dreams](AGENT_IS_THE_APP.md#dreams-in-mind) with the night's boundary |
| `dream_diary/work/*.json`, `dream_diary/.dream_run.lock` | `DreamCycleRunner`, pending dream work journals and the dream run reservation. Dreams are not here: any `*.md` or `archive/` the earlier form left was read once on [Arrival](AGENT_IS_THE_APP.md#dreams-in-mind) and is never opened again. |
| `presentation-pending.json` | Face answers awaiting a committed memory receipt. Replaces `follow-pending.json` and the independent `mind/follow.json` history after adoption. |
| `memory/profile.json` | `PersonaCompiler`, saved identity. `persona.recheck_profile` checks the saved values, preserves damaged bytes beside the live file and refuses repair that would require choosing profile content. |
| `her_screen/names.json` | `AgentScreen`, stable workspace slugs and numbers. A page resolves aliases together. When issuing item numbers, keep the current page and its aliases alongside the newest 200. A changed save retires titles for evicted numbers. `workspace.repair_names` keeps readable entries and reports those set aside. A damaged numbering counter makes repair preserve the file and refuse the rewrite, because retained rows cannot establish every number already assigned. |
| `agents/jobs.json` | `AgentJobStore`, retained jobs. `agent.repair_jobs` keeps readable records and reports those set aside. |
| `experiences/experiences.sqlite` | `ExperienceStore`, [what happened, its evidence and obligations](EXPERIENCE.md#storage). Its storage owner reports the file's size and its reusable free pages, both from page counts; Clean Up keeps it. |
| `clock/times.json` | `OneClock`, declarations, civil projection, delivery and end records, owed instants until their owner accepts, EventKit bindings and baselines, Calendar window entry. Use `schedule.create` to redeclare a watch or scan after damage. |
| `experiences/owed_writes.jsonl` | `ExperienceStore`, [queued writes storage refused, owed until they land](EXPERIENCE.md#storage) |
| `experiences/owed_writes.held.jsonl` | `ExperienceStore`, [writes waiting behind an unreadable owed file](EXPERIENCE.md#storage) |
| `desk/desk_ops.jsonl`, `desk/desk_ops_base.json`, `desk/desk_archive.jsonl` | `DeskStore`, active work and archive |
| `desk/desk_ops_base.prev.json`, `desk/desk_ops.prev.jsonl`, `desk/desk_ops.prev.pending.jsonl` | `DeskStore`, one generation retained before compaction publishes a new base. The previous base file binds the seed base, compaction timestamp and work-retention day by digest to the retained or staged journal. |
| `desk/desk_ops_base.json.damaged-*`, `desk/desk_ops.jsonl.damaged-*` | `desk.repair` preserves the full original of each rewritten file in a sibling `<name>.damaged-<unix seconds>` file. |
| `desk/nag_config.json` | `DeskNagConfigStore`, reminder settings and delivery ledger. Use `desk.nag` with enable, disable or mute to set reminders again after damage. |
| `desk/desk_compaction_pending` | `DeskStore`, compaction owed on the next append or explicit `desk.repair` when the boundary can be checked. Local restore points capture and restore the journal, base, retained generation and any pending compaction files under the journal lock. |
| `agents/peers.json`, `agents/conversations.json` | `AgentPeerStore` and `AgentConversationStore`, contact identity and retained exchanges |
| `workflows/approvals/requests.json` | `ApprovalInbox`, [approval authority and outcomes](approval-schema.md) |
| `abilities/` | `AbilityStore`, [authored source and accounting](skill_manifest_spec.md#storage-and-package-metadata) |
| `abilities/state.json` | `AbilityStore`, run accounting. `abilities.restore_state` without arguments returns the readable rows and checked digest when row boundaries can be checked. Restore takes recovered state and that digest, keeps readable rows intact and reports damaged records. Uncheckable boundaries make repair refuse the rewrite. |
| `telegram/update_inbox/<update-id>.json`, `telegram/bots/*/*.inbox/<update-id>.json`, sibling `claims_index.json` | `TelegramUpdateInbox`, durable claims and admission index. Each index entry carries its claim's runs, conversation and chat, so reply recovery, session delivery and `/retry` read only the claim files that match; an entry from an older index without them is read until recovery backfills them. A claim is read per claim: one that is malformed or missing is set aside in the index, keeping its run, conversation and chat keys, and owes repair; one that cannot be read right now (permission, I/O) owes repair and stays as it is. A lookup returns the readable claims and whether it is complete. It is incomplete when it sets a matching claim aside itself, while a matching set-aside claim's file is still present unrepaired, or when a matching claim cannot be read right now; once repair has archived the file, that entry no longer makes it incomplete. While incomplete, `/retry` gives its unreadable answer and reply recovery creates no new claim; unrelated lookups keep working. Recovery saves its backfilled keys even when one entry is unreadable. `telegram.repair` takes the inbox path, keeps readable claims and preserves their admission fences. It quarantines named unavailable claims and refuses a rewrite if it cannot identify every index entry it fences. A set-aside claim blocks a new reply claim unless it is known to belong to a different conversation and chat. |
| `cognition/cognition.sqlite` | `CognitiveSQLiteStore`, including the lived-moment journal. A batch read fails if any selected row is unreadable. Wake retention keeps damaged rows for `doctor.repair` with `live.cognition.journal`, which preserves a consistent SQLite snapshot before setting those rows aside. |
| `mac_control/trusted_remote_nodes.json` | `TrustedRemoteEffectNodeStore`, user-provisioned execution authority. A damaged file disables remote execution. The door directs the user to Finder to preserve the damaged declaration and restore a verified copy or redeclare the nodes they trust. |
| `senses/<id>/state.json` | `AbilityStore`, [the part's notebook](skill_manifest_spec.md#part-notebook) |
| `attention/notebook.json` | `AttentionNotebook`, the turn program's notebook |
| `user_prefs.json` | `TurnQuietHoursWindow`, quiet-hours policy. Use `quiet_hours.set` or `quiet_hours.clear`. |
| `research/config.json` | `ResearchClient`, optional SearXNG base URL. Use `setting.set` for `research.search_url`. Missing configuration leaves search unconfigured. |
| `auto_doctor/config.json` | `DoctorReadout`, [Automatic Doctor settings](SETTINGS.md#automatic-doctor-and-search-service). |
| `cognition/user_turn.json` | `UserTurnStamp`, latest verified user turn and its preceding timestamp. The next verified user turn repairs a damaged stamp. |
| `mind/body_said.json`, `mind/body_nerve.json` | `BodyFelt` and `BodyNerve`, what the agent's turns were told and what its body has felt. A delivered body line and a body beat respectively repair damage. |
| `mind/rhythm.json` | `PersonRhythm`, [the user's day](RHYTHM.md). Use `mind.rhythm` to refresh it. |
| `mind/self.json` | `CognitiveSelfKnowledge`, the self reading. Use `mind.sleep` to run the next nightly write. |
| `research/` | `ResearchClient` keeps the newest 200 mixed fetch receipts by checked file metadata, across UUID and `source-` JSON files. |
| `backups/index.json` | `TrustBackupPersistence`, the checked array catalog with optional row pins. `createdAt` is capture start and `completedAt`, when recorded, is when the snapshot finished capture and validation. Absence starts empty. Malformed or unreadable bytes block catalog operations. |
| `backups/restore-receipt-<transaction UUID>.json` | `TrustBackupPersistence` writes one durable completion receipt per restore transaction before removing its intent. The receipt records the restored scopes, the scopes kept as they were, what was not kept and the raw `notCarried` reasons. |
| `tool_results/` and `diagnostics/` | [Runtime storage limits](runtime-storage-limits.md) names the result and diagnostic owners |

Store repairs preserve original bytes in sibling `<name>.damaged-<unix seconds>`
files before changing live records. The SQLite journal repair preserves the full
database including committed WAL data in a consistent snapshot under that name.

`PrivacyMap` inventories data by scope. Backup scope, privacy inventory and
phone projection have their own readers. Use each path's owner when interpreting
missing, unreadable or partially published state.

These settings and small state files preserve damaged bytes beside the replacement as
`<name>.damaged-<unix seconds>`. Checked reads report unreadable data until the owner
saves a replacement.

`ChatSessionRetention` reads the pin list with checked decoding. A missing
file reads empty. A failed read blocks retention and `TranscriptsFacade`
keeps the last published pins. Off-disk capture includes the pin file. Local
backup, export and raw phone sync exclude it. See [phone pins](mobile_companion.md#what-the-mobile-app-exposes).

## Proactive speech claims

`TurnRunner` holds the claim lock across reconciliation
and append. A duplicate requires an exact assistant row at the recorded
session and run, with the caller source and idempotency key. `chat.post` claims
include the resolved conversation. Retained claims from earlier builds use their
recorded conversation. Checked absence lets a pending claim finish at the same
destination and run. A damaged read
without that positive match, or a legacy claim without a recorded destination,
leaves the outcome unknown and blocks another append.

## Restore law

`DataRootLife` records the life in which resumable work began. Only current-life
work may resume. An unstamped record belongs to the first life. Old-life work
reads stopped with reason `restored`. Approval continuations and sealed part
checkpoints with a malformed life stamp read stopped with reason
`malformed_life_stamp`. Resume refuses such a checkpoint before passing Desk
holds or replaying the journal. An explicit new run starts in the new life.

`TrustBackupPersistence` capture checks each scope's bytes and is sequential.
It holds the conversation index lock across the index, hot transcripts and
archive, and uses SQLite's read-only backup path for live memory. Local capture
records the resolved persona destination for validation. Off-disk recovery
copies exclude credential stores. Off-disk capture takes the experience record,
its `owed_writes.jsonl` and the cognition database at one instant: `ExperienceStore`
holds its writes only while capture opens read-only SQLite snapshots of both
databases and reads the owed writes as a regular file without following a link.
What that instant finds present or absent is what the backup carries; a database
that appears later is not copied. The agent keeps writing while both databases are
copied from their snapshots, and concurrent committed writes no longer invalidate an
established snapshot. The record's copy keeps experiences, events, addresses and the
attention records it retains during pruning; the owed writes are restored with it in
the `experiences` scope. Other detail rows stay on the Mac. Local backup, export and
raw phone sync exclude the record.

### Off-disk recovery

The existing daily deadline and identity notifications share one running tick.
A pending check reads the newest verified capture again. For an archive,
the app compares the current profile (excluding `updatedAt`) and ordered
self text across all personas and documents with what actually reached the
staged copy. A missing profile has its own value. Damaged profile bytes
are distinguished by digest. A difference supplies its observation time
to `backup-cadence`. Unchanged content leaves the daily deadline in force.
Older folders lack a content fingerprint and use the earlier profile and
self change times until the first archive.

New `auto-yyyy-MM-dd-HHmmss-SSS` folders in iCloud Drive → NativeAgent-Backups
contain `snapshot.aar` and `completion.json`. NativeAgent creates the archive
locally from the same credential-filtered snapshot. Before publication it
streams every file back through SHA-256, checking membership, sizes, the
manifest and its 64 MiB limit. Only a directory without file data can denote
the archive root. Every regular file must match a unique manifest member or
the manifest itself. The app checks the finished archive's size and digest
through a regular file descriptor before writing and reading back the
completion record, all outside iCloud Drive. File identity, size and modification time must remain
stable during hashing. A metadata-only change while hashing is permitted.
A later metadata change invalidates the cached check. One rename publishes
the pair, so Finder never sees a partial or hidden folder. Completion and
retention settle together once publishing starts.
A retention error leaves the completed copy intact.

Freshness looks newest first and stops at the first verified capture.
A changed archive or receipt requires a new checksum check. The app skips
unreadable, undownloaded and invalid archives and leaves them in place.
Only a verified new archive can retire an older archive. Fourteen archives
whose completion record is valid and whose size matches it must remain; older
ones are not hashed again, and one that iCloud has evicted still counts. At
most one surplus archive holding only the expected two files (and Finder's
`.DS_Store`) is retired per capture. When every surplus folder holds something
else, Doctor reports retention as failed and names them. Legacy `auto-yyyy-MM-dd-HHmmss` folders
are left in place. Their completion record, manifest digest, snapshot ID,
capture time and data paths and sizes still establish coverage.

Use a fully downloaded copy. For a new archive, compare the two digest values
below in its folder. Stop on a mismatch. Extract to a new, empty local directory
outside the active data root. macOS supplies both tools.

```sh
/usr/bin/plutil -extract archiveSHA256 raw -o - completion.json
/usr/bin/shasum -a 256 snapshot.aar
destination="$(mktemp -d)" && /usr/bin/aa extract -i snapshot.aar -d "$destination"
printf '%s\n' "$destination"
```

For a legacy folder, use its existing `manifest.json` and `data/` directly.
In either case check the manifest's SHA-256 against `manifestSHA256` in
`completion.json` and verify the required files against `files` before
moving any live state. Link targets are recorded separately under `links`.
Use the relevant owner's recovery procedure, such as [Desk](DESK.md).
These are off-disk recovery copies. Trust's local restore points have their
own catalog, credentials and restore checks.

Backup cleanup considers only registered snapshots that pass restore
verification. A snapshot proven invalid (a missing manifest or member, malformed
contents, a failed check) stays in place and is reported as a verification
failure. A snapshot or staged dependency that cannot be read stops reclamation.

Local restore points capture the Desk's six-path membership under the journal
lock: the base, the journal, their two retained `.prev` files, the staged
previous journal and the pending compaction marker. Restoring a captured Desk
uses the file membership of that point, including which of the six were absent.
Older local points without Desk files leave the Desk where it is. Off-disk
capture includes the Desk folder. See [Desk recovery](DESK.md).

Before staging, `TrustBackupPersistence` checks `integrityVersion: 2`,
`scopeVersion: 4`, canonical `lifeID`, declared links, file membership and
SHA-256. The saved `personaRoot` must match the live canonical
destination. The snapshot must include the persona folder, `memory/memory.sqlite`,
current abilities and a checked `chat/sessions.json`. Staging validates the
captured Trust policy, capability authority and transcript generations, checks
the live transcript generation floor and writes `backups/restore-intent.json` as
`staged`, with the persona destination it resolved. Launch restores into that
recorded destination only while it is this data root's own: its live persona
destination, or the checkout persona beside it, found by the checkout's
markers, none of which is under the persona. A restore interrupted after it removed a
checkout's persona so still finds where the persona goes, and a recorded
destination anywhere else is refused. An intent without one uses the live
resolution. Current data is unchanged until launch.

The backup owner tells confirmed absence from an entry it cannot read. Only
confirmed absence of a restore intent lets launch open without one; an unreadable
intent stops launch with the reason. An unreadable scope, catalog entry or restore
dependency stops the capture, cleanup or restore that met it and keeps every
byte. Capture never omits a scope it could not read, and catalog cleanup and
rewriting never drop an entry or a staged dependency they could not read.

Launch reads the data root's life record before anything else; if it cannot,
launch stops, and no restore can be withdrawn past it. Launch then finishes a
staged intent before it opens the stores. While the intent is `staged`, launch
keeps a safety backup of the current life: the one the intent names, while the
live captured scopes still hold exactly its files and links and none changed
after it was taken, otherwise a fresh one whose identity it saves on the staged
intent. It then checks, inspects and reads everything it can before any
replacement:

- The target and safety snapshots match their manifests and the safety backup
  is the one taken for this target. An unavailable safety backup prevents
  replacement.
- Transcript generations advance from the checked maximum across the target and
  safety indexes, their archives and the retained restore epoch. Missing required
  indexes, malformed generations and exhaustion stop the restore.
- Before replacing `workflows`, `ApprovalInbox` prepares approval decisions and
  spend fences from both snapshots. Unreadable evidence or conflicting approval
  identities keep the current scope as it was, and the receipt names why. When
  that scope's replacement may have begun, it is kept only if its files still
  match the safety backup by SHA-256; otherwise the restore stops.
- The clock merge reads the sealed safety clock and the approved target clock,
  or the retained live clock when the target omits the clock scope.
  `ClockRestoreFence` keeps delivery evidence for the same declaration, so its
  recorded occurrence stays consumed, and carries the union of both sides' owed
  instants, so an occurrence no owner had accepted is still offered. A pending
  occurrence at or before the recorded delivery is excluded. When both pending
  times share the declaration, rhythm and calendar day, the current zone decides
  which is later, and the chosen instant keeps its saved projection zone. A clock
  ID present only in the current state survives as an ended time if it has
  delivery evidence and stays out without it. An unreadable clock stops the
  restore.
- When the target captures memory, `MemoryStorage` merges forgotten IDs and
  anti-relearning tombstones from the safety copy into the target database and
  removes rows matching a forgotten ID or a Forget tombstone. It carries forward
  [presentation memory](MEMORY_SYSTEM_MAP.md#what-my-hands-learned) owner replacements
  and drops the retired answers and pending reflection lines. Unreadable
  forgetting evidence stops the restore.
- Each destination is inspected and every sealed Desk file is read.

The approved target supplies the saved work. Immediately before a scope's own
first mutation, the intent becomes `applying` and records that scope in `begun`;
a Desk file is recorded under the journal lock just before it is written or
removed. An older `applying` intent with no `begun` list keeps "everything may
have begun" for its whole life: no later checkpoint narrows it. Each replaced
scope is verified against the target's SHA-256 membership. Telegram then
validates the merged settings before saving them: a disconnected installation
stays disabled when the backup carries enabled settings, and a current credential
grant that cannot be read is not kept; if Telegram then does not connect, the
user enters the bot token again in the Telegram row. The prepared evidence is reapplied, the
intent's transaction begins the new data-root life, transcript generations are
re-stamped and the receipt `backups/restore-receipt-<transaction UUID>.json` is
written, with the raw reasons in `notCarried`.

Before the intent is removed, the finished restore is told once per transaction
UUID: a settled body happening to the agent and one Inbox row to the user, both
checked into the record. They are written by the restore owner over known scope
names only: restored, kept as it was (with the reason that its evidence could not
be merged) and not kept (with what the user does to set it up again). Raw errors
and identifiers stay in the receipt and the log. A crash before the intent is
removed tells them again from the receipt without repeating the replacement; the
same identity makes that a no-op. The Inbox row is plain when anything was kept
or not kept, never a failure; nothing is owed, because no work remains.

A restore that cannot finish stops launch before live state opens, and the alert
names the obstruction and the action. A `staged` intent with nothing in `begun`
has replaced nothing: the user can withdraw it there. Withdrawal is bound to the
transaction the alert showed, re-reads the intent and refuses if it changed,
tells the agent with a settled happening, removes only the intent and syncs the
backup folder, then launch opens on the current data. An `applying` intent only
goes forward: the next launch continues it from the verified target and never
puts the earlier life back. A readable receipt at the applying intent's
transaction UUID settles the intent with its saved result. An unreadable receipt
stops launch and keeps the intent. The older unkeyed
`backups/restore-receipt.json` remains a historical record.
