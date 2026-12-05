# Canonical data paths

This answers which root an operation belongs to, where to find its durable
record, and what a local restore carries into the next data-root life.

## Durable replacement

`SwiftNativePersistenceCore.writeDataAtomicDurable` flushes the replacement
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

`defaultPersonaRoot(dataRoot:)` puts checkout persona beside checkout data
and other persona inside their supplied data root. `NativeAgentWorkspaceRoot`
resolves the workspace from a trimmed, tilde-expanded
`NATIVE_AGENT_WORKSPACE_ROOT`, checkout `workspace/`, or data-root
`workspace/`, in that order. Relative file paths start in the workspace
when the file route uses that base. A leading slash is absolute.
`NativeAgentWorkspaceRoot` preserves literal percent characters in path
spelling and decodes URL escapes for an explicit `file:` URL. Move and
trash resolve the parent and act on the named entry, including a symlink
itself. [The threat model](threat-model.md#files-and-processes) owns the
authority and path fences.

## Conversation transcripts

`ChatSessionIndexFile` owns `chat/sessions.json`; [session conversations](session-conversations.md)
owns the meaning of its rows. `ContactThread` appends or replaces JSONL
transcripts in `chat/messages/<sessionId>.jsonl`. New empty rows start with
generation zero; transcript transactions advance the stored generation.
`ChatSessionRetention` saves the archived transcript and its locator before
removing the hot index row, then removes hot bytes. Known nonempty history with
unavailable bytes prevents archival. An indexed empty conversation can be
archived with an empty transcript. An interrupted manual archive can reuse
its matching archive row and identical cold bytes before removing the hot
index row. On restore, a locator-free row with `messageCount: 0` contributes
no cold bytes and preserves any hot transcript. Other locator-free rows
require repair before opening.

`SessionHistoryReader` defaults to the hot transcript and checks a supplied
transcript URL against the resolved `chat/messages` and `chat/archive/messages`
directories. `ChatSessionRetention` owns the archive locators that callers
resolve before passing an archived URL. `ChatHistoryIndex`
owns the derived SQLite history projection in `chat/index/history.sqlite`.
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
| `chat/pinned_session_ids.json` | `ChatSessionRetention`, ordered conversation pins |
| `chat/proactive_speech.json` | `ProactiveSpeechState`, [proactive speech claims](#proactive-speech-claims) |
| `memory/memory.sqlite` | `MemoryV2`, [durable memory](MEMORY_SYSTEM_MAP.md) |
| `experiences/experiences.sqlite` | `ExperienceStore`, [what happened, its evidence and obligations](EXPERIENCE.md#storage) |
| `clock/times.json` | `OneClock`, declarations and recorded consumption, including ended times, EventKit watch bindings and baselines, and Calendar's next window entry |
| `desk/desk_ops.jsonl`, `desk/desk_ops_base.json`, `desk/desk_archive.jsonl` | `DeskStore`, active work and archive |
| `agents/peers.json`, `agents/conversations.json` | `AgentPeerStore` and `AgentConversationStore`, contact identity and retained exchanges |
| `workflows/approvals/requests.json` | `SwiftNativeApprovalInbox`, [approval authority and outcomes](approval-schema.md) |
| `abilities/` | `AbilityStore`, [authored source and accounting](skill_manifest_spec.md#storage-and-package-metadata) |
| `senses/<id>/state.json` | `AbilityStore`, [the part's notebook](skill_manifest_spec.md#part-notebook) |
| `attention/notebook.json` | `AttentionNotebook`, the turn program's notebook |
| `user_prefs.json` | `TurnQuietHoursWindow` reads quiet-hours policy |
| `research/config.json` | `SwiftNativeResearchClient` reads an optional string `searxng_base_url`. Missing configuration leaves search unconfigured. Malformed or unreadable configuration fails the checked read. |
| `research/` | `SwiftNativeResearchClient` keeps the newest 200 mixed fetch receipts by checked file metadata, across UUID and `source-` JSON files. |
| `backups/index.json` | `TrustBackupPersistence`, the checked array catalog with optional row pins. `createdAt` is capture start and `completedAt`, when recorded, is when the snapshot finished capture and validation. Absence starts empty. Malformed or unreadable bytes block catalog operations. |
| `backups/restore-receipt.json` | `TrustBackupPersistence`, the durable completion receipt with restored scopes and `notCarried` notes, written before removing the restore intent. |
| `tool_results/` and `diagnostics/` | [Runtime storage limits](runtime-storage-limits.md) names the result and diagnostic owners |

`PrivacyMap` inventories data by scope. Backup scope, privacy inventory and
phone projection have their own readers. Use each path's owner when interpreting
missing, unreadable or partially published state.

`ChatSessionRetention` reads the pin list with checked decoding. A missing
file reads empty. A failed read blocks retention and `TranscriptsFacade`
keeps the last published pins. Off-disk capture includes the pin file. Local
backup, export and raw phone sync exclude it. See [phone pins](mobile_companion.md#what-the-mobile-app-exposes).

## Proactive speech claims

`SwiftNativeChatOrchestrationClient` holds the claim lock across reconciliation
and append. A duplicate requires an exact assistant row at the recorded
session and run, with the caller source and idempotency key. Checked absence
lets a pending claim finish at the same destination and run. A damaged read
without that positive match, or a legacy claim without a recorded destination,
leaves the outcome unknown and blocks another append.

## Restore law

`DataRootLife` records the life in which resumable work began. Only current-life
work may resume. An unstamped record belongs to the first life. Old-life work
reads stopped with reason `restored`; an explicit new run starts in the new
life.

`TrustBackupPersistence` checks the selected backup and captures a safety
backup before replacing validated copied scopes. An unavailable safety backup
prevents replacement. Capture checks each scope's bytes and is sequential.
It holds the conversation index lock across the index, hot transcripts and
archive, and uses SQLite's read-only backup path for live memory. Local capture
records the resolved persona destination for validation. Off-disk recovery
copies exclude credential stores. For `experiences/experiences.sqlite`,
`TrustBackupPersistence` copies `experience`, `event` and `experience_address`
through a read-only attach, leaving detail rows behind. Local backup, export
and raw phone sync exclude the record.

Before staging, `TrustBackupPersistence` checks `integrityVersion: 2`,
`scopeVersion: 4`, canonical `lifeID`, declared links, file membership and
SHA-256. The saved `personaRoot` must match the live canonical
destination. The snapshot must include persona with a regular `SOUL.md`,
current abilities and a checked `chat/sessions.json`. Staging validates the
captured Trust policy, capability authority and transcript generations, and
checks the live transcript generation floor.

The staged restore intent owns the new life and is consumed on launch, including
after an interruption. Transcript generations advance from the checked maximum
across the target and safety indexes, their archives and the retained restore
epoch. Missing required indexes, malformed generations and exhaustion stop the
restore. The approved target supplies the saved work. `ClockRestoreFence`
preserves consumption evidence so restore cannot make an already-consumed
occurrence due again. Current-only delivered times survive as ended times.
Current-only pending times without delivery stay out. An unreadable clock
fails the merge.
