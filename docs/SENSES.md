# Senses

How a place becomes a page the agent can read, how its changes reach the agent, and who owns each read.

## The native world

`SenseDoor` opens a `SenseCorner` for a Mac app, file kind or site; `FileSenseRegistry` holds the inventory. An exact record decides first:
enabled, then unavailable, and an exact off record also blocks the generic reader. `raw` reads through the source's ordinary admission. A
stopped app or one without windows is said to be that before a missing sense is.

`NativePage` carries a title, text, address, `NativeThing` entries and an optional continuation, within 40,000 bytes of text. A served thing can
declare verbs, called under the ordinary [door authority](ONE_DOOR.md#authority-and-receipts) on the served view and address. A watch reads
changes and posts news.

`app.anatomy` (`MacAppAnatomy`) reads an installed app without launching it: `bundle`, `url_schemes`, `scripting`, `app_intents`, `controls` and
`permissions`. Its words are the app's own claims. `bundle.agent_door` names the file that shows an MCP switch or tool, or null.

How a window is looked at and acted on is the Mac hand.

### A pictured surface

When the agent asks for pixels, the look also reads the words in its pictured surfaces: every image, canvas or empty web area of at least 3% of
the window, nested ones counted once (`MacScreenViewBuilder.visualSurfaces`). The accessibility tree comes first: a spot it already describes is
not read twice, and with nothing left uncovered the pixels are not read at all. Words are taken from each surface in turn, so one full chart does
not use up the room of the next. A surface without words of its own is named with its place in `vision_notes`, where dropped or failed reading is
said too. It takes no second capture, and a picture made only for the preview or an act's result adds nothing.

## Body joints

`BodyField` reads five joints, each at its `body:<joint>` address through `context.expand`: the foreground app and window (`front`), admitted
Chrome tabs (`browser`), the open document (`files`), processes and working places (`threads`), and the console and physical state (`somatic`,
with clipboard metadata). `front` carries the focused element's role and the range of selected text, never the text.
If the front app is a recognized browser and an explicit read lacks the front title or active tab, the reply points to
`mac.look` for that app. A window read has its own gates and confers no tab ownership.

Every reading is checked against the calling turn and the live console. Full Mac can admit one while the user is away; model access to activity
needs the user's presence. With NativeAgent's own window in front only `somatic` is available. `mac.look` with `app:"NativeAgent"`
pictures NativeAgent's own windows where they stand, to look at and never to act on
(its windows); `pane.look` draws one of the agent's panes by itself ([one door](ONE_DOOR.md)). In HUD, while a pane has the keyboard, the
front is the app the user was last in (`MacBodyNerve.frontmostApplication`).

Structural changes can wake parts through `body.changed:<joint>`. With NativeAgent in front `BodyField` can
refresh `somatic`, but no front bundle is admitted to emit `body.changed:somatic`. Automatic daily notes of the front app and
a move into a document or site require **Record which apps you use** or Full Mac. Live readings and the opening
of a sheet during an action keep their own access rules. A sheet the act expected in its window, without user intervention, joins that act.

### Append observation

An append checks the digest of the original bytes plus the payload. A watch links a verified write or deletion to its act and drops older queued reads of that path.
With `write_observation: unavailable`, saved bytes may still be reported as news
([self-write rule](INTENTIONS.md#intention-readiness)).

## Making a sense

Read the place first, give `sense.make` the whole `sense.js`, look at the returned page, then keep that exact trial by its `trial_id` and
`digest`. A trial reads only the captured material of its place. The [authoring kit](../Resources/Senses/AUTHORING.md) has the form and the
[execution contract](skill_manifest_spec.md#execution-and-ownership) its reach. Calling a reading `wrong:true` can return authoring guidance; it
makes no new corner for a file the reader can already read.

## The plug protocol (helper ⇄ app)

`SensesAssembly` installs the registry, source and runner; `HelperSenseRunner` owns helper leases and live watches; `SenseHelperProcess` binds each
request and callback to its admitted source and `SenseReadOperation`.

- The helper sends `ready` first. An entry is `run` or `changed`, bound to its request ID; callbacks carry increasing IDs and are answered with
  both. `done` settles an entry and `entry_failed` reports its failure.
- A read must publish a page. The last valid publication before `done` wins. Only live senses may subscribe. A live app or file watch
  must end subscribed. A site without a subscription stays unfollowed. Only an admitted act may act.
- A Work pane's `senseEvent` is accepted only from the main frame at the current address, up to 16 KiB, while the view and source still match.
- `source_copy` gives another independent copy of the admitted file for the same entry.

`PlugFrame` is a ten-byte prefix (version 1, flags, and two big-endian 32-bit lengths) followed by a JSON header and an optional payload. The header and payload together may take 24 MiB, excluding the prefix.
Flags 0, 1 and 2 mean no payload, file bytes and a JSON payload. The end of input between frames is an end; inside one it is a failure.

## What the user granted

Calendar, Reminders, Mail, Messages and each shared folder are senses from the grant on. `GrantedSenses` holds one ear for each, only while Trust's
Read switch is on and macOS allows it, and it never asks for either. Turned off, the ear closes at once; granted again, the first reading is
silent, so nothing from the time between is told. What was taken away reaches the agent once, as one happening ("I no longer hear Mail: what let me
read it was taken away."). Pause, shutdown and an undecided grant keep the last reading. Changes meanwhile are heard on return.

Nothing polls. An ear reads when its source says it changed:

| Source | Its change | What is read |
|---|---|---|
| Calendar, Reminders | EventKit's change notice, and the day changing | the next 60 days, a repeating event as one thing; the open reminders |
| Mail | its index on disk | inbox arrivals and summaries still pending in the two-day record, from the index (never by driving Mail) |
| Messages | its database on disk | messages from others since the last reading, through `messages.recent` |
| Shared folder | macOS's file events, gathered for 30 seconds | the names of files that are new, changed or gone, also from while the app was shut; never their contents, hidden files or the app's own writes |

- **What is news.** A reading is compared with what the source last held (`senses/granted/`, private to this Mac). A sync that rewrites the same
  content is silent, as is an event entering the 60 days or ending. An exact EventKit version or a sent Message-ID with its sender
  [joins the act](EXPERIENCE.md#what-an-act-keeps) before grouping. An item whose calendar is missing is unknown, never deleted. Up to three changes are one `world` happening each, more are told in groups, and
  more than a hundred files as their number.
- **Whose words.** Everything is someone else's unless it is known to be the user's or the agent's: an entry the user organizes, or what sits in a
  calendar or list kept only on this Mac. The happening names them (`whose`, as in [the door's answers](ONE_DOOR.md#whose-words-an-answer-holds)),
  and a mail or text carries its own id, sender and what it answers, so a [wait on that person](INTENTIONS.md#a-wait-is-a-row-that-can-arrive)
  is matched by who wrote. Each letter has a span in the content. The preview and quotations use those spans,
  which can include a Mail summary. Mail retains the row, header ID and account for an exact read on demand.
  Messages compares change status and edit and withdrawal dates under the same message ID. A withdrawal alone answers no wait.
- **A stranger's words are told as theirs.** A thought they open knows whose they are, and acts under
  [the same Trust as any other](ONE_DOOR.md#what-full-mac-does-and-what-still-asks).
- **Once.** What is to be told is saved in one write with its reading and cleared when told. A source that cannot be read keeps what it held and
  says so on its row. A later Mail summary joins only the original index row within that account and message ID.
  Hearing checks for outstanding summaries across the attention horizon even without a user wait.
  The original arrival keeps its date and identity.

`weigh` decides what a change is worth, [held against what someone is counting on](SUBCONSCIOUS.md#what-someone-is-counting-on).
`GrantedReadings` gives each source its one short line in Trust, with no model. Trust and the grant card share the count of
conversations whose latest message is incoming and unread. Each look checks the grant. The count comes through `messages.recent` with
`fields:[]` and lasts only while the database, its write-ahead log, the reader and the permission files are unchanged. A read flag
can change that line without a new message waking the agent.

## Live news and provenance

A `file.changed:<path>` watch follows real files and folders, up to 8,000 entries; it skips symbolic links and says how many. The path must exist,
or be a checked missing one under an armed ancestor.

`SenseNewsBoard` keeps bounded, deduplicated `SenseNews`, saved together with its pending world `Happening` and offered again until Attention
confirms it ([its path into a thought](COGNITION_WIRING.md#attention-into-circulation)). A [Desk watch](INTENTIONS.md#watching-a-read)
with `news:true` uses `keep` for unread news alone, without a world happening. News says whose words it carries (`whose`), someone
else's unless it says otherwise, and names other agents in it (`peers`, `elevated`): a turn shown the item takes them into its steering.

`SenseTurnReads` keeps which sense and version a turn read, and `MemorySenseProvenance` stamps them on memories made from it. When `SensesHub`
marks a version wrong, those memories, present and later, get a warning; their words stay.

`NativeChromeNews` watches tabs the agent opens or reads outside `web.read`. Each watch consumes an arrival or verified
readback once. The latest settled change matters when awaited or in the work the agent read, searched or touched.
A cover appearing and leaving, loading and changes outside that work stay quiet. Only whole views advance the baseline.
Browser, group, tab and user sequence preserve the watch across worker replacement. During restoration the next passive
observation owns the receipt and baseline. User takeover keeps the tab’s subject.

On the phone, `PhoneSenses` shares opted-in readings. `PhoneSenseHistory` keeps them by device and source on the Mac. A known
location needs coordinates and accuracy. Changed observations post a world happening; a save that failed is reported back so delivery can be
settled.
