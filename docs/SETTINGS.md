# NativeAgent settings

Find the Mac and phone controls for model routes, permissions, connections,
preferences, and data. The Mac's `NativeAgentEngine` supplies these
readings and acts to the Face. [First setup](GETTING_STARTED.md) ·
[Where things are](WHERE_THINGS_ARE.md)

## Mac · Control → Settings

The Settings face draws the preference groups below. `SettingsActions`
declares the settings available to the face, and `BodySettingsPreferences`
reads and publishes the Mac preference values.

| Group | Controls |
| --- | --- |
| Where I reach you | Notification channels and delivery receipts |
| What I can read | Image understanding and PDF reading |
| Memory | Knowledge graph, recall across conversations, and related memory preferences |
| Inner life | Inner life, background work, reflection, and dream settings |
| How I look | Appearance, haze, view mode, sidebar visibility, and how the window follows |
| Shortcuts | Summon and Shotgun settings |
| Advanced | Daily reflection budget and Search service |
| Other | Settings outside the named groups, shown when any remain |

`NativeAgentEngine` puts ungrouped preference rows in **Other**.
`AppQuietSettingsHost` supplies **Show the tour**, which starts off and
returns to off after dismissal.

**Hide sidebar** is `settings.sidebar_hidden` in `setting.get` and `setting.set`.
It defaults to `false` and the main window follows it live, using the same
preference as Show sidebar and Hide sidebar.

On the Personality page, `personality.user_name` in `setting.get` and `setting.set`
reads and writes the name the agent should call the user. The profile owner
trims surrounding whitespace and requires 1 to 80 characters without control
characters. Desk retains earlier names for exact matches on existing waits.

`SettingsActions` defaults the phone, Telegram, and Mac notification
channels to on. **Delivery receipts recorded** is a readout.
`TrustMultimodalPolicy` defaults **Image understanding** and **Read PDFs**
to on. `TrustMemoryPolicy` defaults the graph, cross-conversation recall,
and recurring-memory proposals to on. **Memory in every reply** defaults
to `active` and can be set to `off`. **Meaning-based memory** switches
between local semantic and word matching. Changing it reindexes memory.

Every agent has its whole inner life from the start (User, 2026-12-06): `SettingsActions`
defaults **An inner life**, **Keep thinking in the background**, **Give me a thought
summary**, **Reflection between conversations** and **Moods, energy, and a clock of my
own** to on, the same values `NativeCognitionRuntime` reads for an unset preference and
writes when it initializes them. **My hour** and **Overnight revision** start on.
`TrustTrainingPolicy` defaults nightly dreams and weekly consolidation to on.
Set **Reflections in 24 hours** under **Advanced** to 0–8, with a default of
2. Zero disables budgeted waking reflections.
**An inner life** suspends and resumes: off holds every part of the inner life,
**My hour** and moods included, and rewrites none of them, so each switch and the
reflection budget, a chosen zero included, come back as they were set. A part
switched while suspended, **My hour** too, is saved and waits. The master in effect
is the saved switch or `NATIVE_AGENT_COGNITION_ENABLED=1`; the moods override
`NATIVE_AGENT_ORGANISM_KERNEL_ENABLED=1` never runs moods while it is off.
**Right now → Inner life now** names what is suspended, and lists parts the user
turned off as set, never as a warning; with reflection off or its budget at zero,
it does not ask for reflection's model route.

If an ordinary preference's saved value cannot be read, its row says so and offers
its valid choices with none selected; a damaged switch offers on and off. One
checked read tells an absent value, which takes its default, from a damaged one.
Reading, previewing or refusing a change touches nothing. Only the allowed write,
after the choice is checked, copies the damaged value aside under the same key with
`.unreadable` appended, then writes the choice; it reports done only when the copy
exists and the saved value reads back as chosen. The window's own preference
recovery works the same way, and for the view offers Simple, Advanced, Agent and
HUD. Trust and other authority-bearing stores keep their own recovery.

`SettingsActions` defaults **Dark appearance** and **The window follows me**
to on. `HazeColor` defaults to teal and `SimpleViewMode` defaults to Simple.
`AppQuietSettingsHost` supplies the Shotgun shortcut choices. The default is
Option–Space. Alternatives are Control–Option–Space, Shift–Command–Space,
and Off. If **About and help** reports **Shotgun shortcut
unavailable**, choose another shortcut or use **View → Show Shotgun**.

**Notifications** contains **Raise things unasked**, on by default, and a
link to Inbox history. Use **Earlier** in Inbox for archived and dismissed
notes. **Right now** shows runtime readings. `MacSettingsFaceSnapshot` supplies
**Updates**, with its explanation under the row, and the build and data-limit rows under **About and help**.
Both sections start folded; expand one to read its rows. **Updates** opens on its own while a check is in
progress or when the app reports a warning, and **About and help** opens on its own when the app reports a warning. **Show data limits** opens the
bundled reference. Use **About → Copy build identity** to copy the build
readout. [Data limits](data-bounds.md)

### Quiet hours

`TurnQuietHoursWindow` reads `quiet_hours` in `user_prefs.json` under the
active data folder. Use distinct local whole hours from 0 through 23.
For example, `"quiet_hours": {"start": 22, "end": 7}` spans midnight.
The agent sets it with `quiet_hours.set {start, end}` when the user states their hours,
`quiet_hours.read` reads it back and `quiet_hours.clear` removes it. A checked read of a valid or unset window
settles any open quiet-hours repair. If the preference is unreadable, setting or clearing it
preserves the damaged file and saves the new choice.
`AttentionRouter` holds eligible notices until the window ends.
Failure notices and delivery the user requested through a named channel
can surface during quiet hours.

### Automatic Doctor and Search service

`setting.get` and `setting.set` take `auto_doctor.enabled`, `auto_doctor.run_on_startup`
and `auto_doctor.interval_seconds`. The first two take Boolean values. The interval takes whole
seconds, with a minimum of 3,600 and a default of 604,800. On the running Mac app, saving
reconfigures the existing Doctor loop. The startup choice applies the next time the app starts.

If a checked read reports damaged Doctor or Search service settings, use `setting.set` with
the new value. For Search service, use `research.search_url` and the SearXNG address. The write
preserves the damaged bytes beside the new configuration.

### Launch at login

`AppDelegate` uses `SMAppService` to register eligible installed copies.
Manage the registration under macOS **System Settings → General → Login
Items & Extensions**.

## Mac · Control → Providers

`ProvidersFacade` owns provider setup, connection checking, model lists,
and routing settings. Use **Accounts** to connect a provider, **Catalog**
to inspect the model reading, and **Chat**, **Work**, and **Mind** to
choose the routes offered for those groups. The Mac composer's model, Think,
and Fast controls save the shared Chat group. `FaceActRouter` uses the
conversation ID to read the composer's route and refuse edits to a
helper-owned model. It writes to `ProviderSurfaceGroups.chat` and refreshes
sessions after commit. Think and Fast change only their own routing fields.
Model controls follow the selected model's capability evidence.
`provider.choose` with `setting: "model"` takes one whole choice: the model with
optional `thinking` and `fast`, checked against that model and saved in one
write; left out, the model's default thinking applies and Fast is off. A
`thinking` or `fast` the model does not take is refused before anything is
saved, never changed to something else; a model change that carries the group's
earlier thinking and Fast keeps fitting them to the new model. Every
`provider.choose` returns the group's committed model, account, thinking and Fast.

The models to choose are the connected accounts' offered models, the same list in
setup and the Providers picker. Chat can begin when Chat's saved account is
connected and its saved model is one of them, or is a model the account no longer
lists that Chat keeps from before, which is said as such. A model known to be gone
does not count. `ProviderSettingsSnapshot.readiness` is that one answer for setup,
the empty Chat room and the first greeting: ready, ready on a kept model, a Chat
model to choose, or an account to connect. Setup asks for a model only when a
freshly read, connected account offers models; a failed read never holds **Skip
for now**.

**Accounts** lists the accounts by the names the user knows (Claude
subscription, ChatGPT, Anthropic API, OpenAI API, xAI Grok, Google Gemini, DeepSeek, from
`ProviderInfo.shownName`; the agent's account list keeps the runtime names), each
with its kind or, in trouble, what to do on its own line, and one status: Ready,
Not checked, Check failed, Rejected, Can't read or Not connected, coloured only
for trouble. A row's actions sit in their own place, never over its words: on
hover they take the status's place, or beside or under the row when there is no
status. While no account is eligible the section is titled **Add a provider**
and lists every provider with what it needs and **Sign in** or **Add key**;
once one is, **Add a provider** folds at the end of Accounts, naming what can
be added. `ProviderConfigSheet` opens protected Mac entry, one sheet
for every account filled by its `ProviderSetupWords`: one short sentence saying
where the credential comes from and at most a quiet second line, then the one
field or Sign in button; the window is titled with the account's name and is as
tall as what it shows, growing as a fold opens or a result line appears. A browser
sign-in (ChatGPT, Codex CLI, xAI Grok) is one **Sign in with …**; a key account
takes its key and **Save**; the Claude subscription shows
`claude setup-token` to copy and takes the token it prints. The way to connect is
inferred (the saved one, else a key where one is offered); any other way sits
under **Other ways to connect**, with an eligible Codex CLI sign-in's **Use it**
and **Ignore** and **Sign in with Claude in the browser**; switching the way with
a pasted key asks before clearing it, and nothing changes until **Save**. The one primary action sits at the
bottom trailing edge, Return runs it, and it becomes **Done** once the account is
connected; **Cancel** (Escape) sits beside it. **Test connection** is the one
quiet check, never needed before Done, and its result is one line in the sheet.
**Use for Chat (optional)** is folded: picking a model there switches Chat to
this account. DeepSeek's Think choices come from the selected model. A model
whose default is **Off** starts with thinking disabled. Adding an account does
not change Chat, except that when Chat has no usable account the first working
one is taken up (`adoptProviderForBlankSurfaces`).
**Manage this account** appears whenever something is saved, in any state, and
holds **Sign in again**, **Sign out of …** and **Remove key** or **Remove
sign-in**. A missing saved setup is read again when the sheet opens; after a
sign-in or a setup token is saved the sheet reads the account again, and a Test
refused for a changed account reads it and tries once more, then offers **Read
account again** beside the error. While a save or test is in flight or
unconfirmed, Cancel, Escape and closing wait for it. Back in
**Accounts**, **Test the connection** checks the saved account through
`ProviderRouter`. A supported API-key test with an empty draft and no saved key
asks for a key before it can check the connection. **Disconnect**, in the row's
**…** menu whenever anything is saved, clears the saved connection; **Sign in** or **Add key** replaces a rejected credential.
`ProviderAPIKeyStore` owns key storage.
In **Catalog → Models**, use **Refresh** to fetch model choices and read back the
account list. First-party model lists show their recorded fetch time. Account
connection-check evidence has its own time. Use **Cancel** while the refresh is running.

## Mac · Control → Trust

`NativeAgentEngine` draws Trust from checked policy and readings.
`SecurityCenter` checks action admission and
`MacIntegrationPermissionStore` owns per-integration switches.
The [authority contract](ONE_DOOR.md#authority-and-receipts) owns standing,
card, and Full Mac behavior.

| Section | What the user can do |
| --- | --- |
| Standing and Features | Choose Safe, Work mode, Builder, or Full Mac and inspect feature controls |
| Mac access and control | Set an access preset, open the workbench, or use the setup action when offered |
| Security | Inspect decisions and set **Pause everything** |
| Connected agents | Set authority for eligible saved contacts |
| Apps and features | Set available Read and Write switches |
| macOS grants | Ask for a supported system grant or open its System Settings pane |
| Activity capture | Control recording, titles, access for answers, history length, and exclusions |
| Privacy map and Backups | See data placement and inspect or create a backup |

See [Mac grant recovery](USER_GUIDE.md#turn-on-mac-computer-control-and-the-activity-watcher)
for system prompts, privacy panes, and restart guidance.

In **Activity capture**, `ActivityPolicy` defaults recording and access for
answers to off. **Window titles** defaults to **App names only**, with **Window
titles** and **Window and browser titles** as alternatives. **Keep history
for** offers 7, 14, 30, or 90 days and defaults to 30. Use **Exclude an app →
Choose an app on this Mac** to exclude it and request deletion of its prior
activity. **Delete all recorded activity → Delete everything** clears the
local record and keeps the settings.

**Backups** shows NativeAgent's local backup start and completion times under
**Restore points**, with the time of day for each. When the catalog lacks a
valid completion timestamp, the completion time is unknown.
The agent reads the same section with `app {"page":"trust","item":"backups"}`.
Choose **App backup → Back up now** to create one. To restore, choose a point
and select **Restore backup**. `TrustBackupPersistence` makes a
safety backup before replacing data on restart. Restored work stays stopped
until resumed. A short summary in the inbox says what was restored, what was
kept as it was and what was not kept, with what to do about it: when the
Telegram bot token this Mac held is not kept and Telegram does not connect,
choose **Enter bot token** in its row, then enable Telegram. The agent is told too. A restore that cannot finish stops
launch with the reason; one that has replaced nothing can be withdrawn from that
alert ([restore law](canonical_data_paths.md#restore-law)).
Local points include the Desk's six-path membership, captured under the Desk
journal lock: the base, the journal, their two retained previous files, the
staged previous journal and the pending compaction marker. A restore with a
captured Desk uses the file membership from that point.

## Mac · Control → Connectors

`ConnectorReadiness` presents **Where I reach**, **Kept secrets**, and
**Folders I may open**. Use the relevant row to manage the connection or
permission.

For a damaged Telegram admission index or claim, `telegram.repair` takes the
inbox named in the failure. A claim that a lookup cannot read owes this repair;
claims that do not match it keep working. Repair preserves the damaged bytes and
readable admission fences and reports claims set aside. Their delivery remains
unknown, so reply recovery cannot create a new claim while a set-aside claim
could share its conversation or chat. `/retry` answers that it cannot read the
saved delivery while a claim that could match is being set aside, cannot be read
right now, or is set aside with its file still unrepaired; once repair has
archived that file, its outcome stays unknown and `/retry` works again from the
readable claims. If the index cannot identify every fenced entry, repair
leaves it in place.

- **Telegram**. Choose **Enter bot token** in the Telegram row and use
  protected entry in Chat. While Telegram is off, message the bot and choose
  **Find your chat ID → Check sender**. Enter comma-separated numeric IDs
  under **Allowed chat IDs** and **Allowed user IDs**, then enable Telegram.
  `SettingsActions` owns the switches and allowlists. **Only answer when
  mentioned in a group** starts off. **Send a test reply** requires an enabled
  bot and an allowed destination. When the test is ready to send, Telegram
  checks that the bot is still enabled, the same token is saved, and the
  destination is still allowed.
- **Slack**. Choose **Connect**, enter **Bot token** and **App token** in
  `ConnectorWizardView`, and add at least one allowed channel or user ID.
  **Only answer channel messages when @mentioned** applies to channels.
  Choose **Save** to set up the Socket Mode connection.
- **Folders I may open**. Choose **Share a folder** and select a local folder.
  The `NativePanelPresentation` picker accepts an optional name and **Let me
  write to it**, which starts off. Choose **Share Folder** and check the path
  and access shown on the connector row.

The iPhone connection follows the
[pairing contract](ios-device-pairing.md). Agent contacts follow the
[agent communication contract](agent-communication.md).

## iPhone · Control

`SettingsViewFull` presents Appearance, Live Activities, Mac health,
Connection, Places, Phone senses, and About. The connection controls can
refresh the readings or start repair. Mac health shows the Mac's Doctor
verdict and its reason when reported. **Check for Mac updates** refreshes
pairing and Mac readings from iCloud and reports failures from either read.
**Advanced** opens additional pages
supplied by the Mac. The root also links to **Trust**, **Providers**, and
**Connectors**. Use the updater on the Mac for new app versions.
[Pairing and repair](ios-device-pairing.md#repair-connection) ·
[Phone senses](mobile_companion.md#where-the-user-is)

`NativeAgentAppearance` defaults **iPhone color scheme** to **System**,
with **Light** and **Dark** overrides. `HazeColor` defaults **iPhone haze**
to **Teal**, saved independently of the Mac. `PhoneTurnActivity` defaults
**Show task names on the iPhone Lock Screen** to off. Enabling it allows
work Live Activities when iOS permits them. See [optional direct APNS](apns-push.md#optional-direct-apns-configuration)
for remote starts and updates.

## Where is my data?

Use **Control → Trust → Privacy map** to find the active path.
`PrivacyMap` supplies the inventory. The `defaultDataRoot()` resolver
honors `NATIVE_AGENT_DATA_ROOT`. `TrustBackupPersistence` supplies the
backup manifest. [Canonical data paths](canonical_data_paths.md#root-resolution) ·
[Retention and deletion](../PRIVACY.md#retention-and-deletion)
