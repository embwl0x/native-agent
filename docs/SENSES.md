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
source evidence. Anatomy checks the full URL declaration list before applying
its display limits. A malformed declaration makes `url_schemes` unavailable.

Browser scope and seek distinguish a completed miss from an incomplete
accessibility search. Scope gives the reason for the incomplete search.
Seek reports `seek_found: null` with `seek_reason` when the search is incomplete
or the matched path cannot be read again.
Navigation can be verified by a window title change when both observations
have readable, nonempty titles. A newly readable title that contradicts the
requested destination still stops the action batch.

### A pictured surface

A look pictures a window when the agent asks for pixels or the window's
accessibility is thin. Its main pictured surface is the image, canvas or empty
web area with the largest area visible inside the window, at least 3% of it.
That surface is judged on its own. When the agent asked for pixels, the picture
was delivered and decodes, and no words or named controls from the
accessibility tree lie inside the surface, the look compiles that surface
visually, however well the controls around it are described
(`MacScreenViewBuilder.describesInterior`). Only what lies inside the surface
is added: recognized words and indicators outside it are left out. A capture
made only for the preview, or a picture that was not delivered, adds nothing
and leaves the structural look as it was. This adds no capture. What visual
compilation dropped or could not run reaches the look as `vision_notes`.
Pixels collected only for an act result do not add surface recognition.

## Body joints

`BodyField` reads the foreground app and its window (`front`), admitted
Chrome tabs (`browser`), the open document (`files`), opened processes and
working places (`threads`), and console and physical state (`somatic`).
Clipboard metadata is part of the somatic reading. Its `audio_out` is unknown
if Core Audio cannot report the running state of a listed process. Read a
joint by its `body:<joint>` address through `context.expand`.
The `front` joint's `focus` carries the focused element's `role` and, while
the user has text selected in it, the `selection_range` (`location`, `length`,
`unit: utf16`) in the form a look's focus carries it, so two selections of
equal length differ. No selected text is read; a caret with nothing selected
carries no range.

`MacBodyNerve` carries workspace, console and foreground AX edges to the body
and activity capture. `ChromeControlRuntime` supplies tabs for the matching
foreground browser process. `BodyField` checks the calling turn and live console
before disclosure. Full Mac can admit a reading while the user is away.
The activity model-access path requires the user's presence. An obstructed
console can withhold the reading. With NativeAgent's own window in front,
only the somatic joint is available. The agent's looks never show NativeAgent's
own windows, with one exception: `pane.look` hands the agent a drawing of its own
pane (or a page it keeps) made apart from every window, holding nothing else
([ONE_DOOR.md](ONE_DOOR.md)). In HUD the panes float beside the user's
work, so while one of them has the keyboard the front the body reads is the app
the user was last in (`MacBodyNerve.frontmostApplication`), under the same
admission as any front app (User, 2026-12-07). Structural changes can wake parts through
`body.changed:<joint>`; admitted place changes can post a world happening.
Published readings carry their observation time and generation where available.

When `mac.act` leaves an opened menu in front, the turn holds the prior
foreground. A later act can restore it once the menu closes. `mac.look` and
background `mac.go` can leave the menu's app in front until settlement. A
foreground `mac.go` that moves focus to a different process supersedes the hold.
Another turn's temporary raise is refused while the hold is active.
Settlement releases any remaining hold, even on Stop or with the menu still open.
Restoration checks current Trust, the original driver lease and the front process.
An unreadable front process leaves restoration unconfirmed. The Mac sight owner
reads back the foreground and focused window. The restore verdict is separate
from the target act's effect. Documents and autosaves remain unknown when the
foreground read supplies no identities for them. See [receipt evidence](ONE_DOOR.md#authority-and-receipts).

A scoped `mac.act` batch waits for flow settlement when it has stopped step outcomes to keep or an open flow to close.
A failed save accompanies the observed step outcomes so the agent can inspect the app before sending more steps.
A cleanup error after commit is reported separately. The saved batch outcome still stands.
Before posting input for a captured window, `mac.act` requires the focused
window or the sole window in a verified inventory to match the native identity
from the original observation. A queued Workspace activation rechecks the
driver lease before taking focus. The pointer path check retains overlapping
foreign windows from the stack even when a center hit reaches the target.
Menu validation and settlement report an unavailable Accessibility menu bar
separately from an exited app or a changed menu path. An act's post-input
observation is the act's answer: the result says what it saw (the window
changed, nothing changed, or another window is in front), and a declared
expectation is judged apart as met, unmet or unread. Input that may not have
gone out, input after which nothing could be read, typed text that reads
unchanged or different, and an answer readout that is unreadable or unchanged
leave the outcome unknown. That observation can also supply a masked result crop and the next
act's current view.
Key bursts keep one observation through live input checks and observe the
result once when they finish or stop. The [Mac action contract](ONE_DOOR.md)
describes the result fields and when visual evidence is available.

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
current view address. Failed navigation and WebKit process termination appear
in the Sense pane and fail any active capture. `HelperSenseRunner` caps the
encoded event at 16 KiB and checks that the view revision and source slot still match.
`SenseHelperProcess` checks the request ID and increasing callback IDs and
echoes both on callback replies. It handles source, state, app-read and act
callbacks under the entry's authority. Only live senses can subscribe and
only admitted act entries can issue act callbacks. `done` settles the entry.
A read publishes one page before `done`; if it publishes again, the last page
is kept. A page published during `changed` is acknowledged without being
decoded. A successful `changed()` callback adds no synthesized change news;
absence, recovery and skipped links are still announced. An app or file sense must complete
its `watch()` entry with a live subscription to start following. A subscription
opened in `read()` can satisfy that requirement. `entry_failed` reports an
entry failure. `source_copy` requests another independent copy of the admitted
file snapshot for the same entry.
File watch startup checks the source subscription in the same call and returns
a startup refusal there with the cause and accepted input. The watch entry can
subscribe before requesting file or document-package bytes.

`PlugFrame` encodes a ten-byte header prefix: version, flags and two
big-endian 32-bit lengths for the JSON header and attachment. Version is 1.
Flags 0, 1 and 2 denote no payload, file bytes and JSON payload. Flag 2
carries helper call arguments and host replies.
The header and attachment share a 24 MiB limit. `PlugIO` reads the prefix
inside the helper using `PlugFrame.prefixWidth`, which the host also uses to
account for framing overhead in its input queue. EOF between frames ends input.
A truncated frame is a framing failure. A background source read carries no
turn's write authority.

## Live news and provenance

A `file.changed:<path>` folder watch observes real files and directories. It skips symbolic links
without opening their targets and reports the number skipped. Folder watches inspect up to 8,000 entries.
The watched path itself must be a real file or folder, or a checked missing path with an armed ancestor.
Document-package material still rejects symbolic links when assembling bytes for a sense helper.

`SenseNewsBoard` commits bounded, deduplicated `SenseNews` before projection.
`post` saves the pending world `Happening` with the notice. Launch and subsequent
news submissions retry pending happenings by stable ID until Attention confirms
the commit. Submissions during a drain request another pass for anything still
pending. Quit joins the board's drain before joining Attention's posts and closes
the drain once resident producers retire. A full pending queue refuses another
world happening until space opens. `keep` retains watch availability for the turn.
[Cognition wiring](COGNITION_WIRING.md#attention-into-circulation)
owns its path into a thought. `SenseTurnReads` retains served `SenseProvenance`
including origin and use and correction counts. When a JavaScript sense's read
cannot record its use, the page is still served and its provenance line ends
"use count could not be confirmed"; the detail stays with the owed repair.
`MemorySenseProvenance`
stamps only the sense ID and version onto the memory and unions references on
repeat writes. When `SensesHub` marks a version wrong, `MemoryStorage` saves
that version durably and adds warning metadata to dependent rows. Later
insertions referencing that version get the same warning. The remembered
content stays intact.

A Chrome tab the agent navigates or reads itself is watched for news
(`NativeChromeNews`). A navigation made inside `web.read` carries that read as
its occasion (`ChatToolInvocation.readOccasion`) and opens no watch: a source
cannot appoint itself a continuing interest, so the read settles with its
answer while the tab and its readings stay reachable. A watch the tab already
has stays. A watch compares content without the random element and anchor
identities a read carries for continuation (`ChromePageText.contentVersion`),
and counts its unreadable parts: a change in those alone is news that says
how many there were before and after.

When the user takes a Chrome tab the agent held, its world happening keeps the
`chrome` door and uses the subject the agent's news of that tab uses
(`SenseNewsBoard.subject`), so the handoff lands on the attention node that news built.

On the phone, `PhoneSenses` queues opted-in readings against the pairing.
The Mac's `iCloudBridge` admits the event and saves it to `PhoneSenseHistory`.
Location events declare their typed format. A known fix requires coordinates and
accuracy, and setup requires authorization that agrees with the compatibility
permission label. The phone keeps the existing coordinate precision and derives
the display words from that evidence. The shared decoder reads unversioned signed
and saved records in their original format.
Eligible changed observations post a world happening. An unreadable save
returns failure to the bridge so delivery can be reconciled.
