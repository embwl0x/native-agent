# Canonical data paths

Which root an operation belongs to, where its durable record is, and what going back
to a copy carries into the next data-root life.

## Durable replacement

`DurableFiles.writeDataAtomicDurable` flushes the replacement
file with checked `F_FULLFSYNC`, renames it, then checks `fsync` on the parent
directory. A directory-sync failure after rename can leave the replacement
visible with durability unproven. The writing owner reconciles that exact
destination before retrying.

### A kept value

A small value that only the app writes, whole, is a `Kept<Value>` at its path, one for
each path in the process. It is read from the file once and from memory after that. Edits
run one at a time, and one that leaves the value as it was writes nothing. A missing file
is the empty value. Damaged bytes are never remembered or written over: the owner either
refuses them, and reads the file again next time, or starts over, and its next write keeps
them beside it as `<name>.damaged-<unix seconds>`. A change made to the file from outside
is seen at the next start, so a file the user, the agent or another program edits is not
kept this way. `changes()` hands each new value to whoever listens.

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

### One app holds a root

One running NativeAgent holds a data root. `RootHold` takes an exclusive lock on the folder
itself before anything in it is opened, and the kernel lets it go when that process ends, so
an update's new version starts as soon as the old one has settled and exited. A NativeAgent
that is quitting turns its lock into a shared one: the next launch sees that, waits without a
word, and opens when it is gone. One that finds the root held by a NativeAgent that is staying
says so, offers Quit, and opens by itself when the other one ends. A build that is not the
public release asks before it starts on a root that is missing, and nothing is made until then.
Going back to a copy holds the life it brings in before the two folders change places.
Inside the held root `DurableFiles.withFileLock` and `CredentialFileLock` are one line per
file in memory, in order of arrival, and write no lock file. A file outside the root, such as a
sign-in another program shares, still gets a `.lock` file beside it.
The window writes its own log and presentation journal, the browser relay its refusal note, and
the installer helper its audit and one experience; none of them uses a lock file in the root.

### Persona and workspace

`defaultPersonaRoot(dataRoot:)` puts checkout persona beside checkout data
and other persona inside their supplied data root.
[The self the agent holds in mind](AGENT_IS_THE_APP.md#the-self) lives only in
`memory/memory.sqlite`; persona documents left in that folder are taken in once, at Arrival, and
no file there is read as the self or as guidance. A copy of the agent, export and the privacy map carry the folder as files.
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
a recoverable move, the action reports the cause and stops. The saved chat step
pairs the original path with the destination macOS returned and the entry's identity.
Put back checks that entry again, moves it without replacement and verifies the result.
It never searches the Trash by name. Without verified identity there is no Put back.

## Conversation transcripts

`ChatSessionIndexFile` owns `chat/sessions.json`; [session conversations](session-conversations.md)
owns the meaning of its rows. `ContactThread` adds to the JSONL
transcripts in `chat/messages/<sessionId>.jsonl`. New empty rows start with
generation zero; transcript transactions advance the stored generation.

### Saved Stop intent

`ChatCancelFlag` writes the UTF-8 session ID to `chat/sessions/.stop/<digest>` for each
named run. The digest is the SHA-256 hex of the UTF-8 run ID. A different session cannot
overwrite it. An empty or unsafe session ID is corrupt. A URL fragment naming the run
is only a live locator.

The old `chat/sessions/<sessionId>/cancelled.flag` still reads as newline-separated run IDs.
Only here does empty content after trimming stop the whole session. See
[Stop](STOP.md#stop-the-identified-run) for precedence and settlement.

### Archiving a conversation

A conversation goes through one door, `NativeAgentEngine.letGo`, whether the user
archives it or `ChatSessionRetention` says it is past its time, so its panes, its views'
stills and its standing transcript go with it. `ChatSessionRetention` saves the archived transcript and its locator before
removing the hot index row, then removes hot bytes. Every archival reason reads
the transcript through the same check: an index that records messages with
missing or empty bytes prevents archival and keeps the hot row, and a manual archive
also fails. A line that does not read is archived and restored byte for byte. An indexed empty conversation can be archived with an empty transcript. An interrupted manual archive can reuse
its matching archive row and identical cold bytes before removing the hot
index row.

`DataRootPaths` supplies the live transcript and its relative evidence name.
`SessionHistoryReader` defaults to that file and checks a supplied
transcript URL against the resolved `chat/messages` and `chat/archive/messages`
directories. `ChatSessionRetention` owns the archive locators that callers
resolve before passing an archived URL. Exact `chat.message` coverage reports a
gap when an indexed archive transcript is missing. A readable matching row can
still be returned with incomplete coverage. The stills of the views shown in a
conversation are `chat/views/<conversation>/<showing>.json`, moved one by one to
`chat/archive/views/<archived transcript stem>` when it is archived, copied back when it is
reopened (regular files of that name and at most 2 MB only) and deleted when it is cleared.

`ChatHistoryIndex` owns the derived
SQLite history projection in `chat/index/history.sqlite`. The projection keeps
each message’s recorded attribution with its searchable words, files what was said under those
words, and holds where every row of a transcript ends. Each line keeps its visible text when different,
the recorded action and outcome, and references to attachments, files in receipts and things shown.
The file revision binds the lines to their opening and closing reply. Membership, new rows,
receipts, places, words and file revision land in one commit. The index's version is a fingerprint of its
tables, its projector, and what the word and passage rules make of a fixed sample. When that differs,
or any read or write finds the file damaged, the app deletes the index, builds it again from the unchanged transcripts,
and says so in the launch pulse (`history_index`). Change `ChatHistorySearchRow.projectionRevision`
for projection changes the sample misses. Only tool rows need the action catalogue. After committing an append or replacement, `TurnRunner`
queues that transcript for indexing. It asks for the conversation [as it stands](conversation-context-history.md#a-conversation-stands),
its notes laid on their rows, keeps the rows whose line and notes are the ones it has and projects the rest; a note
that changes words changes what is found. A conversation nobody holds is read whole for this. A revision is the
file's device, inode, size, modification time and change time. At launch the
session and history indexes share one inventory of hot files and archive
locators, and only files whose revision differs are read. Paths absent from
the inventory release their references; shared rows remain until the
last reference goes, and their words go with them. The Doctor's chat checks read the same rows
instead of the transcripts. The index tells apart a row that does not read, an empty one, a blank one and
a last line without its end. The launch pulse counts rows projected, bytes hashed and words
counted; a launch with nothing changed counts none.

The [context history contract](conversation-context-history.md) owns replay
selection; the [Face](../Modules/NativeAgentCore/FACE_LINK.md) draws bounded
transcript readings without changing the stored conversation.

### Conversation scratch

`ChatSessionScratch` owns `chat/sessions/<sessionId>/scratch.json` under a writer
lock. A missing file reads empty. A malformed file fails its read. The private
`__private_working_memory` field holds up to 1,200 characters for the serving
conversation and is omitted by public scratch reads. Empty text explicitly
releases it. A copy of the agent includes scratch; production export
and phone transcript sync skip it.

## Other durable owners

All paths below are relative to the selected data root.

| Path | Owner and purpose |
|---|---|
| `life-id` | `DataRootLife`, the restore boundary for resumable work |
| `chat/pinned_session_ids.json` | `ChatSessionRetention`, ordered conversation pins |
| `chat/unsent_speech.json` | `UnsentSpeech`, spoken messages that could not be sent, each with its conversation, recording, reason, corrections and the identity it is sent with, until the user sends or discards it. Removed when none are left. One that cannot be read is moved to `chat/unsent_speech.unreadable-<time>.json`. |
| `chat/proactive_speech.json` | `ProactiveSpeechState`, [proactive speech claims](#proactive-speech-claims) |
| `chat/hand.json` | `AppToolExecutor.Hand`, the drawn hand kept across launches: its data root and life, its verbs, the IDs with answer forms, the drawn `app` schema's digest, each ability's file stamp and the authored actions at the drawing, and its use stamp. Unreadable, foreign or of another form means the next launch draws afresh; see [when the hand survives relaunch](ONE_DOOR.md#finding-and-the-hand). |
| `memory/memory.sqlite` | `MemoryV2`, [durable memory](MEMORY_SYSTEM_MAP.md) including optional presentation choices, [the self](AGENT_IS_THE_APP.md#the-self) with its history, and [the agent's dreams](AGENT_IS_THE_APP.md#dreams-in-mind) with the night's boundary |
| `dream_diary/work/*.json`, `dream_diary/.dream_run.lock` | `DreamCycleRunner`, the dream reservation and journals. After delivery they keep settlement facts, diary identities and presented marks and drop completed payloads. [Dreams are not here](AGENT_IS_THE_APP.md#dreams-in-mind). |
| `presentation-pending.json` | Face answers awaiting a committed memory receipt. |
| `memory/profile.json` | `PersonaCompiler`, saved identity. `persona.recheck_profile` checks the saved values, preserves damaged bytes beside the live file and refuses repair that would require choosing profile content. |
| `her_screen/names.json` | `AgentScreen`, stable workspace slugs and numbers. A page resolves aliases together. When issuing item numbers, keep the current page and its aliases alongside the newest 200. A changed save retires titles for evicted numbers. `workspace.repair_names` keeps readable entries and reports those set aside. A damaged numbering counter makes repair preserve the file and refuse the rewrite, because retained rows cannot establish every number already assigned. |
| `window_picture/` | The window (`HeldPicture`), what it last held, drawn as it opens; the body removes a cleared or archived conversation's file. Nothing else reads it, and a damaged file is not drawn. |
| `chat/held/<id>/` | `MacChatFiles` keeps the file selected on this Mac and its source location, or the clean screen capture and any pointer fractions, until the last draft or message lets go. |
| `chat/folders/<id>/` | `MacChatFiles` keeps only a local folder reference. Its grant stays on this Mac, outside life copies. |
| `window_words/` | The window (`HeldPicture`), what the user has not sent, one folder a place, until the user sends or removes it; an archived conversation keeps its own. |
| `agents/jobs.json` | `AgentJobStore`, retained jobs. `agent.repair_jobs` keeps readable records and reports those set aside. |
| `agents/commands/` | `BodyCommands`, one file per command handed back as `running`. Holds the interruption notice until replaced by the actual ending. Removed once posted. |
| `agents/commands/` | `BodyCommands`, one file for each command still running after its call: an unknown ending while it runs, then its actual ending, quiet on Stop. Removed once that end is told. |
| `experiences/experiences.sqlite` | `ExperienceStore`, [what happened, its evidence and obligations](EXPERIENCE.md#storage). Its storage owner reports the file's size and its reusable free pages, both from page counts; Clean Up keeps it. |
| `llm/provider_holds.json` | `ProviderHolds`, [what each account waits on](TURN_RESILIENCE.md#provider-liveness), which models it covers and when it is asked again. An answer clears the hold for that model. A timed plan limit follows the account across model choices. Damaged or missing, the accounts are asked. |
| `clock/times.json` | `OneClock`, declarations, civil projection, delivery and end records, exact owed and accepted instants, zones of accepted local queue rhythms and cancellation by declaration, EventKit bindings and baselines, Calendar window entry. Use `schedule.create` to redeclare a watch or scan after damage. |
| `experiences/owed_writes.jsonl` | `ExperienceStore`, [queued writes storage refused, owed until they land](EXPERIENCE.md#storage) |
| `experiences/owed_writes.held.jsonl` | `ExperienceStore`, [writes waiting behind an unreadable owed file](EXPERIENCE.md#storage) |
| `desk/desk_ops.jsonl`, `desk/desk_ops_base.json`, `desk/desk_archive.jsonl` | `DeskStore`, active work and archive |
| `desk/desk_ops_base.prev.json`, `desk/desk_ops.prev.jsonl`, `desk/desk_ops.prev.pending.jsonl`, `desk/desk_compaction_pending`, `desk/desk_ops.jsonl.damaged-*` | `DeskStore`, [compaction, damaged rows and copies](DESK.md#items-and-evidence) |
| `desk/holds.json` | `DeskStore` checks [reservations](DESK.md#my-queue-and-waits) against retained part runs under the journal lock. |
| `desk/nag_config.json` | `DeskNagConfigStore`, reminder settings and delivery ledger. Use `desk.nag` with enable, disable or mute to set reminders again after damage. |
| `agents/peers.json` | `AgentPeerStore`, contact identity |
| `agents/conversations.sqlite` | `AgentConversationStore`, one row for each conversation, exchange and fetched reply. Made once from `agents/conversations.json`, `agents/conversations-dropped.jsonl`, `agents/conversation-live.json` and `agents/reply-reads.json`, which stay where they were and are never read or written again. |
| `workflows/approvals/requests.json` | `ApprovalInbox`, [approval authority and outcomes](approval-schema.md) |
| `body/sound_abilities.json` | `Parts`, the abilities this build was found to have everything for, each with its file's stamp, so a launch reads only the others against it. Derived: missing, damaged or of another build means every standing ability is read again. |
| `abilities/` | `AbilityStore`, [authored source and accounting](skill_manifest_spec.md#storage-and-package-metadata) |
| `abilities/state.sqlite` | `AbilityStore`, run accounting, one row for each ability. `abilities.restore_state` without arguments returns the readable rows and checked digest when row boundaries can be checked. Restore takes recovered state and that digest, keeps readable rows intact and reports damaged records. Uncheckable boundaries, or a file without its table, make repair refuse the rewrite. |
| `asked/asked.sqlite` | `Asked`, one row per request, including contacts' messages and tasks, replies owed, the phone's messages and actions, and requests of the phone with their pairing, origin, steering, delivery state and answer. The answer of something finished goes 30 days after its row was last written, when the table is next written; the row stays. It belongs to this Mac and is in no copy. |
| `mobile/sense-events.json`, `mobile/sense-setup-check.json` | `PhoneSenseHistory` keeps [bounded readings and setup reports](data-bounds.md), including shared coordinates, and when the phone confirmed the setup. Trust lists both files. |
| `mobile/place-events.json` | `PhonePlaceHistory` keeps up to 64 arrivals and departures at named places. Trust lists this history separately from location readings. |
| `icloud/chat_delivery_receipts.sqlite` | `PhoneReceipts`, one row for each message or alert to or from a phone. |
| `telegram/update_inbox/<update-id>.json`, `telegram/bots/*/*.inbox/<update-id>.json`, sibling `claims_index.json` | `TelegramUpdateInbox`, durable claims and admission index. Each index entry carries its claim's runs, conversation and chat, so reply recovery, session delivery and `/retry` read only the claim files that match; an entry without those keys is read until recovery backfills them. A claim is read per claim: one that is malformed or missing is set aside in the index, keeping its run, conversation and chat keys, and names its repair; one that cannot be read right now (permission, I/O) stays as it is. A lookup returns the readable claims and whether it is complete. It is incomplete when it sets a matching claim aside itself, while a matching set-aside claim's file is still present unrepaired, or when a matching claim cannot be read right now; once repair has archived the file, that entry no longer makes it incomplete. While incomplete, `/retry` gives its unreadable answer and reply recovery creates no new claim; unrelated lookups keep working. Recovery saves its backfilled keys even when one entry is unreadable. `telegram.repair` takes the inbox path, keeps readable claims and preserves their admission fences. It quarantines named unavailable claims and refuses a rewrite if it cannot identify every index entry it fences. A set-aside claim blocks a new reply claim unless it is known to belong to a different conversation and chat. |
| `cognition/cognition.sqlite` | `CognitiveSQLiteStore`, including the lived-moment journal. A moment row that does not read is marked `refused` with its payload kept, and the readable ones go on. |
| `mac_control/trusted_remote_nodes.json` | `TrustedRemoteEffectNodeStore`, user-provisioned execution authority. A damaged file disables remote execution. The door directs the user to Finder to preserve the damaged declaration and restore a verified copy or redeclare the nodes they trust. |
| `senses/<id>/state.json` | `AbilityStore`, [the part's notebook](skill_manifest_spec.md#part-notebook) |
| `attention/notebook.json` | `AttentionNotebook`, the turn program's values and measured trial changes, read together (older objects contain values alone) |
| `user_prefs.json` | `TurnQuietHoursWindow`, quiet-hours policy. Use `quiet_hours.set` or `quiet_hours.clear`. |
| `jev/credential.json` | The Jev credential. `MacControlSensitivePathFence` and `FileSystemActions` keep it from the file and Mac actions. Anything else under `jev/` can hold the user's words: treat it as private. |
| `research/config.json` | `ResearchClient`, optional SearXNG base URL. Use `setting.set` for `research.search_url`. Without an address, `web.search` uses Chrome; a Mac without Chrome reports `no_search_route`. |
| `auto_doctor/config.json` | `DoctorReadout`, [Automatic Doctor settings](SETTINGS.md#automatic-doctor-and-search-service). |
| `cognition/user_turn.json` | `UserTurnStamp`, latest verified user turn and its preceding timestamp. The next verified user turn repairs a damaged stamp. |
| `logs/lives.log` | `AppLife`, one line for each start and each goodbye of the app. A run with no goodbye is read beside the reports macOS keeps in `~/Library/Logs/DiagnosticReports` and `/Library/Logs/DiagnosticReports`, which stay macOS's. |
| `mind/body_said.json`, `mind/body_nerve.json` | `BodyFelt` and `BodyNerve`, what the agent's turns were told and what its body has felt. A delivered body line and a body beat respectively repair damage. |
| `mind/rhythm.json` | `PersonRhythm`, [the user's day](RHYTHM.md). Use `mind.rhythm` to refresh it. |
| `mind/self.json` | `CognitiveSelfKnowledge`, the self reading. Use `mind.sleep` to run the next nightly write. |
| `research/` | `ResearchClient` keeps the newest 200 mixed fetch receipts by checked file metadata, across UUID and `source-` JSON files. |
| `backups/copies.json` | `CopyHome`, which iCloud Drive folder holds this root's copies and which copies at the top of NativeAgent-Backups are not its own. Unreadable bytes stop a capture; copies on this Mac still list. |
| `<data root>.next/next-life.json` | `NextLife`, the copy being made ready, whether it is whole, and why the last try failed. It is removed once the earlier life is put away and told. |
| `<data root> Earlier/<date>/` | `EarlierLives`, each life set aside when the agent went back, whole |
| `tool_results/` and `diagnostics/` | [Runtime storage limits](runtime-storage-limits.md) names the result and diagnostic owners |

Store repairs preserve original bytes in sibling `<name>.damaged-<unix seconds>`
files before changing live records.

`PrivacyMap` inventories data by scope, and Trust adds what `CopyLaw` says a copy holds.
Privacy inventory and phone projection have their own readers. Use each path's owner when interpreting
missing, unreadable or partially published state.

Small settings and state files follow [a kept value](#a-kept-value). Where the owner refuses
damage, checked reads report the unreadable file until it is repaired or replaced.

`ChatSessionRetention` reads the pin list with checked decoding. A missing
file reads empty. A failed read blocks retention and `TranscriptsFacade`
keeps the last published pins. A copy of the agent includes the pin file. Export
and raw phone sync exclude it. See [phone pins](mobile_companion.md#what-the-mobile-app-exposes).

## Proactive speech claims

`TurnRunner` holds the claim lock across reconciliation
and append. A duplicate requires an exact assistant row at the recorded
session and run, with the caller source and idempotency key. Under the transcript
lock `chat.post` meets new words before claiming that conversation. Checked absence
lets a pending claim finish at its destination and run. A damaged read
without that positive match, or a claim without a recorded destination,
leaves the outcome unknown and blocks another append.

## Restore law

`DataRootLife` records the life in which resumable work began. Only current-life
work may resume. An unstamped record belongs to the first life. Old-life work
reads stopped with reason `restored`. Approval continuations and sealed part
checkpoints with a malformed life stamp read stopped with reason
`malformed_life_stamp`. Resume refuses such a checkpoint before passing Desk
holds or replaying the journal. An explicit new run starts in the new life.

### A copy of the agent

#### What it holds, and who may touch it

A copy is the agent's whole life at one moment, without keys. `CopyLaw` is the one
answer to what a copy holds, what stays on this Mac (`trust/`, approvals, keys and
sign-ins, paired phones, trusted remote nodes, what it allows each contact, the claims and
task evidence that a peer's request was already done, logs, caches), what is rebuilt, and which logs alone may stay
behind when the agent goes back. `CopyMaker` is the only writer, `CopyShelf` the only reader,
`CopyStanding` the only word on whether a copy can be used, and `GoingBack` the only
way back. **Back up now** works even before the first chat or memory. Monthly copies wait for one. While
a user waits on a turn (`UserWaiting`) the monthly copy is not started, packed or moved into iCloud
Drive, where macOS begins to upload it, and it goes on from where it was when nobody waits.
**Back up now** never waits, and a monthly copy it stands behind stops giving way.

#### Where copies are

With iCloud Drive on, a data root keeps its copies in its own folder,
iCloud Drive → NativeAgent-Backups → `<agent's name> <short id>`. `backups/copies.json`
in the data root records which folder that is, and `about.json` in the folder says which
agent, Mac and copy it holds last. Freshness and retention look only inside that folder. A new copy leans only on packs
from the same history there. Folders of other roots are listed under their own names
and never changed. A folder in NativeAgent-Backups without `about.json` is the user's.
Each other folder lists independently. Its copy ID is a stable UUID from the folder name and
copy name separated by a slash (empty folder name for loose copies). The same timestamp in two
folders names two choices. A bare copy name still identifies a local copy or a unique match
elsewhere only after a complete scan. Folder-specific IDs still work if another folder cannot be read.
Manifest dates and pack references use the physical copy name.
With iCloud Drive off, **Back up now** makes the copy in `backups/` and says it is only
on this Mac; the monthly copy waits.

Copies standing at the top of NativeAgent-Backups are read at each capture, while this root is in its first
data-root life. One belongs to this root when its own manifest is of the first life and
it names conversations, at least half of them here. Going back before the first capture
uses that same check on the chosen manifest, respecting a copy already identified as
belonging elsewhere. It moves into the root's folder only
together with every copy it leans on and every copy that leans on it, so one bound to a copy
that is not this root's, or that could not be read, stays with it. While any packed copy there
gives no record of what it needs, none move.

#### How one is taken

`copy-history.json` at the data root names a history, a branch and the last published snapshot.
The first capture uses the existing nonzero life UUID or starts a unique history and branch.
The copy records both and its parent in
the manifest and `completion.json`. Publication advances the parent under the capture lock.
A move keeps the chosen history, starts a new branch and makes the chosen snapshot the parent.
A set-aside life retains its own record. A partial restore keeps the history of the mind that
stays. The initial, all-zero life ID cannot establish kinship across roots.

`LifeCapture` takes the experience record, `owed_writes.jsonl`, `owed_writes.held.jsonl`
and cognition together. `ExperienceStore` retries debt and holds writes while checking
the exact ordered replay files and opening SQLite snapshots. Unsaved debt stops capture.
The agent keeps writing while both are copied from their snapshots. The record's copy
keeps experiences with their events and addresses, what was met and served, how far the user has caught up, and the
attention records retained during pruning; other detail rows stay on the Mac. Conversations, agent jobs, the clock, the Desk and Make
are each read under their owner's lock. The chat index lock is held only while
`chat/sessions.json`, `chat/messages/` and `chat/archive/` are cloned. Saved rows after edits
and turn checkpoints name the only `chat/held` pairs taken. Each revision keeps those IDs
in its manifest row. Drafts and intake stay here. Hashing follows the locks.

The contacts go as who they are: `agents/people.json`, in the copy only, holds each one's name,
address and how it is reached. What this Mac approved, proved or trusts, and the keys in its
Keychain, stay with `agents/peers.json` on this Mac.

Each file's row in the manifest carries its size, SHA-256, mode, stamp (inode, size,
modification and change time) and, when an earlier copy already holds its bytes, that
copy's folder in `pack`. A matching stamp in a verified pack from the same history lets capture
skip reading and staging that file. When present, `memory/profile.json` travels in each new
copy so the name and identity come from the captured profile. Databases and what was held at one instant have no stamp
and are read every time. A file outside the core stores that cannot be read, or a database that
does not pass its own check, is left out with its reason in `withheld`, and the page lists
it, as is one whose name a manifest cannot carry. Outside the core stores a folder its own tools
make again (`node_modules`, `.venv`, `.build`, `DerivedData` and their like, one marked with
`CACHEDIR.TAG`, or a Python environment by what it holds) is left out as one line, so a big project
cannot carry a manifest past its 512 MiB. Memory, chat, cognition, experiences, the
clock or the Desk failing to read stops the copy, as does running out of staging space.
The reader checks the manifest before publication.

#### Packs, and how many stay

`completion.json` names the archive's digest, the manifest's digest, the packs the copy
needs and what the page shows. A pack is leaned on only while the current files in it come to
at least the size of its archive; otherwise they are sent again and the pack can retire. The
newest copy's archive is brought down from iCloud first when it is not on this Mac. NativeAgent builds the archive
outside iCloud Drive, streams every file in it back through SHA-256 against the manifest,
reads the completion record back, and publishes both by one rename. The completion record
says in `daily` whether the app made it by itself. A missing field counts as yes.
Keep the newest three confirmed monthly uploads, anything made since the third, pending and
requested copies and every pack they need. Automatic copies older than the third retire directly.
An attachment that does not read is named in `withheld`; the rest of the copy goes on.
Unexpected files stay untouched. A missing or unreadable receipt stops retirement.

#### Its standing

Confirmation requires upload of `about.json`, the receipt and archive, and both files of
every required pack. A usable capture can still be uploading or show an upload error.
Missing or damaged parts and records still away are distinct. Verified means every
digest checked this launch. Doctor, `backup_now` and Copies of me share this reading.

Launch and daily upkeep check outstanding automatic uploads and republish failed files.
The newest automatic upload waits for confirmation before another capture. Damaged
copies do not count. Daily `backup-cadence` still allows 30 days from the newest usable
capture, including a requested copy or one whose record is away.

Two other forms load: an `auto-…` folder with `manifest.json` and `data/`, and a local
restore point `backups/<id>/`. A restore point covers only the scopes in its `copied`
list. It keeps the current cognition and experience records, but can replace memory and
the clock. For the stores it replaces, the point’s saved life ID identifies the running or
set-aside life in this root. Even the first life can be identified within this root because
local points stay here through a move. Its history supplies evidence for forgets and settled
work independently of the history the agent keeps. The list counts only continuations
available on disk. Preparation verifies them without downloading archives and restart checks
the running branch if it belongs to that history. The Inbox reports any branch still
unchecked, even when another branch was checked. Other stores carry across unchanged.
When an update interrupts a restore, the Inbox links to the requested point
before replacement began, or to the safety copy once it began, only if the manifest
matches the saved request. `backups/index.json` is read only by the disk clean-up:
a point it pins or does not name is never offered, and none are while it cannot be read.

### Going back

Going back never edits the running life. `GoingBack.prepare` checks that the volume can
exchange two folders in one rename. `CrossingPlan` charges downloads where they land, the
prepared files and local carry on the data volume, temporary extraction on its own volume,
and space for the database journal, changes and atomic rewrites. It groups by device and
keeps a margin of five percent plus 256 MiB per volume. It checks each stage before writing,
checks what remains before offering restart and measures again at launch. A shortage says
how much more room is needed. After a write runs out of space, the reader measures again
after removing the partial preparation or carry. Downloads already on disk cost no further
space in that estimate. The local carry uses the same walk for sizing and writing.

The copy is prepared in `<data root>.next` beside the data root. Each file is checked against
the manifest. For a set-aside life the walk skips excluded trees at their source.
`next-life.json` says which copy is being prepared, how far later evidence reaches and
whether it is whole. Once whole, the matching ID selects the prepared copy even if the source
is no longer available. A failure during preparation or **Stop** removes this folder.

The reader seeks the newest verified evidence on each branch of the same history across
local and iCloud folders. Only the chosen branch uses the copy date as a cutoff. Another
Mac can hold a forget or settlement that predates the chosen copy and never reached it.
A packed continuation must pass the archive checks and its manifest must agree with the
receipt. Only memory and clock files are extracted for the check. A set-aside life supplies
those stores directly. The running branch is read at restart.

Older copies still open. One without ancestry in this root's own folders is this root's own
history. Elsewhere its manifest can name the life that made it by an exact nonzero life UUID,
or else only that snapshot's own UUID can anchor a new history. The list of copies opens no
archive: its row says something only when the checks can't reach the present. The arrival uses
the stores actually checked.
When evidence ends at different times, the earlier date gives the extent common to the
checked branches. Missing stores are named. Without a match the dates bound the unchecked interval.

At the next launch, before any owner opens a store, `GoingBack.takeUpAtLaunch`:

- checks for newer evidence available on disk and brings across local files as they stand
  at restart. Drafts and unconfirmed sends carry their originals once. Identical staged
  pairs are shared. Conflicts stop exchange, as does failed carry except for named logs,
  traces and picture caches. Retry clears only the previous local additions.
- refuses a link where a store belongs or above one, so nothing below writes outside the
  prepared life; a copy whose manifest holds such a link is refused when it is read;
- applies evidence to the prepared life alone. `MemoryStorage` reads forgotten IDs, deleted-memory
  tombstones and [presentation memory](MEMORY_SYSTEM_MAP.md#what-my-hands-learned) owner
  replacements in a read-only transaction. It removes covered memories. A presentation
  owner changes only when that owner's ID was forgotten. `ClockRestoreFence` matches
  declarations from the chosen clock and the staged Desk before any reminder can ring.
  It combines delivery progress and outstanding instants, subtracting explicit acceptances
  and cancellations even after an ID was reused. Later conversations, preferences and
  new schedules stay out. Conversation versions rise above any a phone has seen, and an
  acknowledgment for the same transcript bytes stands.
- begins the new data-root life and exchanges the two folders with one `RENAME_SWAP`;
- takes `agents/people.json` into `agents/peers.json` and removes it: on a new Mac the copy's
  contact holds a route, and going back on the same Mac keeps each present contact and adds only
  those missing. One taken in is trusted with nothing and asks for its own sign-in when first
  needed; one that cannot be read or placed is named to the user;
- moves the life from before, whole, into `<data root> Earlier/<date>`.

A failure before the exchange leaves the current life as it was: the app opens as usual, the
reason is kept in `next-life.json`, one Inbox row says it, and Copies of me offers to try
again or let it go. It is not tried again on its own. After the exchange the marker stays
until the earlier life is put away and the agent and the user are told once; a crash between
those steps finishes them at the next launch. The user and the agent see the copy date and the
last date both checks reached. A missing source store is named and the other still counts for
its own purpose. An error reading a matched store or writing the result stops the exchange.

The life from before is itself a copy to go back to. The newest two stay; older ones, and
restore points past the newest two that `backups/index.json` names and nobody pinned, are
offered by the disk clean-up, which moves them to the Trash. `.next` and `Earlier` are
fenced like the data root, because they hold its keys.

Fresh setup reads copies again when the user returns to it. It offers the newest candidate in
each folder, says when newer copies cannot be used and shows a folder with no usable copy.
A record still in iCloud can be fetched during preparation. The same checks apply before restart.
The setup form stays out of the way until restart or Stop.

Bringing a copy here follows the same exchange. The destination keeps its own permissions,
sign-ins and pairing. Links under the recorded data root point into the new root. External
projects stay outside the copy and saved absolute paths still name the same locations. Watches
and helper schedules can run independently on both Macs. [Moving Macs](GETTING_STARTED.md#bring-your-agent-to-another-mac)

### Off-disk recovery

To open a copy without the app, use fully downloaded copies. Run this in the copy's own
folder; the packs it needs stand beside it. It checks the digest of every archive the copy
needs, stops on a mismatch, and extracts them oldest first, this copy's own last, into a
new local directory outside the active data root. macOS supplies the tools.

```sh
destination="$(mktemp -d)"
for folder in $(/usr/bin/plutil -extract packs json -o - completion.json 2>/dev/null | /usr/bin/tr ',' '\n' | /usr/bin/tr -d '[]"') "$(basename "$PWD")"; do
  wanted="$(/usr/bin/plutil -extract archiveSHA256 raw -o - "../$folder/completion.json")"
  [ -n "$wanted" ] && [ "$(/usr/bin/shasum -a 256 "../$folder/snapshot.aar" | /usr/bin/cut -d' ' -f1)" = "$wanted" ] || { echo "mismatch: $folder"; break; }
  /usr/bin/aa extract -i "../$folder/snapshot.aar" -d "$destination" || break
done
printf '%s\n' "$destination"
```

The result holds every file the manifest lists, and can also hold files an earlier
copy had and this one does not. The manifest is the authority on what belongs.

For a folder with `manifest.json` and `data/`, use those directly.
In either case check the manifest's SHA-256 against `manifestSHA256` in
`completion.json` and verify the required files against `files` before
moving any live state. Links are recorded separately under `links`, and what was left
out under `withheld`.
