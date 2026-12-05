# Senses

This map answers how a place becomes a readable page, how its changes reach
the agent, and how to find the owner of a read or verb.

## The native world

`SenseDoor` opens a `SenseCorner` for a Mac app, file kind or site. Discover
the corner with `app` find. `FileSenseRegistry` supplies the inventory.
`SenseDoor.selectedRecord` checks an exact enabled record, then an exact
unavailable record. An exact off record blocks the generic reader. Otherwise
an enabled or unavailable generic reader can match. An explicit `raw` read
uses the source's ordinary admission. For app reads, `SenseDoor` returns a
successful source observation of a stopped app or zero windows before checking
for an unavailable sense. That check returns the selected sense's cause and
repair.

`NativePage` carries a title, text, address, `NativeThing` entries and optional
continuation. Use stable addresses, fold secondary text and expose it through
`more`. `SenseWire` checks the address and the 40,000-byte text bound. A
served thing can declare verbs. A turn invokes a verb under its ordinary
[door authority](ONE_DOOR.md#authority-and-receipts), using the served view
and address. A watch reads changes and publishes news.

For installed app metadata, call `app.anatomy`. `MacAppAnatomy` resolves
the installed bundle without launching it. Its sections are `bundle`,
`url_schemes`, `scripting`, `app_intents`, `app_map` and `permissions`.
Omitting the section list requests all six. Treat the returned words as
source evidence.

## Body joints

`BodyField` reads the foreground app and its window (`front`), admitted
Chrome tabs (`browser`), the open document (`files`), opened processes and
working places (`threads`), and console and physical state (`somatic`).
Clipboard metadata is part of the somatic reading. Read a joint by its
`body:<joint>` address through `context.expand`.

`MacBodyNerve` carries workspace, console and foreground AX edges to the body
and activity capture. `ChromeControlRuntime` supplies tabs for the matching
foreground browser process. `BodyField` checks the calling turn and live console
before disclosure. Full Mac can admit a reading while the user is away.
The activity model-access path requires the user's presence. An obstructed
console can withhold the reading. With NativeAgent's own window in front,
only the somatic joint is available. Structural changes can wake parts through
`body.changed:<joint>`; admitted place changes can post a world happening.
Published readings carry their observation time and generation where available.

When `mac.act` puts back the prior foreground, the Mac sight owner reads
the front process and focused window under the existing driver lease. The
restore verdict is separate from the target act's effect. Documents and
autosaves remain unknown when the foreground read supplies no identities
for them. See [receipt evidence](ONE_DOOR.md#authority-and-receipts).

### Append observation

`FileSystemActions` checks the append's unchanged mode and verifies the
SHA-256 of the original bytes plus payload against the resulting file. A
nonempty append needs matching change and content modification times. An
empty append needs an unchanged generation. When the write's identity cannot
be observed, `PhysiologySelfWriteRegistry` reports `write_observation: unavailable`.
The bytes can already be saved and the watcher can still deliver the change.
See the [self-write rule](INTENTIONS.md#intention-readiness) for suppression.

## Making a sense

`AppActions` exposes `sense.make`. Read the place first, supply the complete
`sense.js`, inspect the returned page, then keep the exact trial with its
`trial_id` and `digest`. `FileSenseRegistry` owns selection and retention.
See the [authoring kit](../Resources/Senses/AUTHORING.md) and
[execution contract](skill_manifest_spec.md#execution-and-ownership) for
declared reach and host calls.

When an admitted raw reading is inadequate, `SenseDoor` can return sense
authoring guidance for `wrong:true`. If the existing file reader can read
the file, rejecting its text view does not make a new file-kind corner.

## The plug protocol (helper ⇄ app)

`SensesAssembly` installs the app's registry, source and runner.
`HelperSenseRunner` owns helper leases and live watches. `SenseHelperProcess`
binds each request and callback to the admitted source and
`SenseReadOperation`. The helper sends `ready` before accepting requests.
`JavaScriptProgramRuntime` binds each `run` or `changed` entry to its request
ID and source. A Work pane event enters through `run` as an `event` request.
`WorkPaneSenseView` accepts `senseEvent` only from the main frame at the
current view address. `HelperSenseRunner` caps the encoded event at 16 KiB
and checks that the view revision and source slot still match.
`SenseHelperProcess` checks the request ID and increasing callback IDs and
echoes both on callback replies. It handles source, state, app-read and act
callbacks under the entry's authority. Only live senses can subscribe and
only admitted act entries can issue act callbacks. `done` settles the entry.
A read must publish a page before `done`. `entry_failed` reports an entry
failure. `source_copy` requests another independent copy of the admitted
file snapshot for the same entry.

`PlugFrame` encodes a ten-byte header prefix: version, flags and two
big-endian 32-bit lengths for the JSON header and attachment. Version is 1.
Flags 0, 1 and 2 denote no payload, file bytes and JSON payload. Flag 2
carries helper call arguments and host replies.
The header and attachment share a 24 MiB limit. `PlugIO` reads the frame
inside the helper. EOF between frames ends input. A truncated frame is a
framing failure. A background source read carries no turn's write authority.

## Live news and provenance

`SenseNewsBoard` commits bounded, deduplicated `SenseNews` before projection.
Its `post` path also emits a world `Happening`. Its `keep` path retains
watch availability for the turn. [Cognition wiring](COGNITION_WIRING.md#attention-into-circulation)
owns its path into a thought. `SenseTurnReads` retains served `SenseProvenance`
including origin and use and correction counts. `MemorySenseProvenance`
stamps only the sense ID and version onto the memory and unions references on
repeat writes. When `SensesHub` marks a version wrong, `MemoryStorage` saves
that version durably and adds warning metadata to dependent rows. Later
insertions referencing that version get the same warning. The remembered
content stays intact.

On the phone, `PhoneSenses` queues opted-in readings against the pairing.
The Mac's `iCloudBridge` admits the event and saves it to `PhoneSenseHistory`.
Eligible changed observations post a world happening. An unreadable save
returns failure to the bridge so delivery can be reconciled.
