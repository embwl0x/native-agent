# NativeAgent settings

Find the Mac and phone controls for model routes, permissions, connections,
preferences, and data. The Mac's `NativeAgentEngine` supplies these
readings and acts to the Face. [First setup](GETTING_STARTED.md) ·
[Where things are](WHERE_THINGS_ARE.md)

## Mac · Control → Settings

The Settings face draws the preference groups below. `QuietSettings`
declares the settings available to the face, and `BodySettingsPreferences`
reads and publishes the Mac preference values.

| Group | Controls |
| --- | --- |
| Where I reach you | Notification channels and delivery receipts |
| What I can read | Image understanding and PDF reading |
| Memory | Knowledge graph, recall across conversations, and related memory preferences |
| Inner life | Inner life, background work, reflection, and dream settings |
| How I look | Appearance, haze, view mode, and how the window follows |
| Shortcuts | Summon and Shotgun settings |
| Advanced | Daily reflection budget and Search service |
| Other | Settings outside the named groups, shown when any remain |

`NativeAgentEngine` puts ungrouped preference rows in **Other**.
`AppQuietSettingsHost` supplies **Show the tour**, which starts off and
returns to off after dismissal.

`QuietSettings` defaults the phone, Telegram, and Mac notification
channels to on. **Delivery receipts recorded** is a readout.
`TrustMultimodalPolicy` defaults **Image understanding** and **Read PDFs**
to on. `TrustMemoryPolicy` defaults the graph, cross-conversation recall,
and recurring-memory proposals to on. **Memory in every reply** defaults
to `active` and can be set to `off`. **Meaning-based memory** switches
between local semantic and word matching. Changing it reindexes memory.

`QuietSettings` defaults **An inner life**, **Keep thinking in the
background**, and **Give me a thought summary** to on, and **Reflection
between conversations** and **Moods, energy, and a clock of my own** to off.
**My hour** and **Overnight revision** start on. `TrustTrainingPolicy` defaults
nightly dreams and weekly consolidation to on.
Set **Reflections in 24 hours** under **Advanced** to 0–8, with a default of
2. Zero disables budgeted waking reflections.

`QuietSettings` defaults **Dark appearance** and **The window follows me**
to on. `HazeColor` defaults to teal and `SimpleViewMode` defaults to Simple.
`AppQuietSettingsHost` supplies the Shotgun shortcut choices. The default is
Option–Space. Alternatives are Control–Option–Space, Shift–Command–Space,
and Off. If **Updates and help** reports **Shotgun shortcut
unavailable**, choose another shortcut or use **View → Show Shotgun**.

**Notifications** contains **Raise things unasked**, on by default, and a
link to Inbox history. Use **Earlier** in Inbox for archived and dismissed
notes. **Right now** shows runtime readings. `MacSettingsFaceSnapshot` supplies
the update, build, and data-limit rows. **Show data limits** opens the
bundled reference. Use **About → Copy build identity** to copy the build
readout. [Data limits](data-bounds.md)

### Quiet hours

`TurnQuietHoursWindow` reads `quiet_hours` in `user_prefs.json` under the
active data folder. Use distinct local whole hours from 0 through 23.
For example, `"quiet_hours": {"start": 22, "end": 7}` spans midnight.
Remove the entry to clear the window. An unreadable preference has its own
failure. `AttentionRouter` holds eligible notices until the window ends.
Failure notices and delivery the user requested through a named channel
can surface during quiet hours.

### Launch at login

`AppDelegate` uses `SMAppService` to register eligible installed copies.
Manage the registration under macOS **System Settings → General → Login
Items & Extensions**.

## Mac · Control → Providers

`ProvidersFacade` owns provider setup, connection checking, model lists,
and routing settings. Use **Accounts** to connect a provider, **Catalog**
to inspect the model reading, and **Chat**, **Work**, and **Mind** to
choose the routes offered for those groups. The Mac composer's model, Think,
and Fast controls save the shared Chat group. `EngineFaceActs` uses the
conversation ID to read the composer's route and refuse edits to a
helper-owned model. It writes to `ProviderSurfaceGroups.chat` and refreshes
sessions after commit. Think and Fast change only their own routing fields.
Model controls follow the selected model's capability evidence.

In **Accounts**, open the account or **Add a provider**, then choose **Sign
in** or **Add key**. `ProviderConfigSheet` opens protected Mac entry. For a
key, choose **A key** if offered, enter the key, and use **Save**. **Test
connection** or **Test API key** checks the form's credential. **Read account
again** reloads its saved state. **Remove sign-in** clears the credential.
**Default model for Chat** updates the Chat group when the account offers a
choice. Back in **Accounts**, **Test the connection** checks the saved
account through `SwiftNativeProviderRouting`. **Disconnect** clears the
saved connection. Use **Re-authenticate** where offered for a rejected
sign-in, or **Add key** for a replacement key. Eligible Codex CLI sign-ins
offer **Use it** and **Ignore**. `ProviderAPIKeyStore` owns key storage.
In **Catalog → Models**, use **Refresh** to reread model choices. Use
**Cancel** while that refresh is running.

## Mac · Control → Trust

`NativeAgentEngine` draws Trust from checked policy and readings.
`SwiftNativeSecurityCenter` checks action admission and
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
until resumed.

## Mac · Control → Connectors

`ConnectorReadiness` presents **Where I reach**, **Kept secrets**, and
**Folders I may open**. Use the relevant row to manage the connection or
permission.

- **Telegram**. Choose **Enter bot token** in the Telegram row and use
  protected entry in Chat. While Telegram is off, message the bot and choose
  **Find your chat ID → Check sender**. Enter comma-separated numeric IDs
  under **Allowed chat IDs** and **Allowed user IDs**, then enable Telegram.
  `QuietSettings` owns the switches and allowlists. **Only answer when
  mentioned in a group** starts off. **Send a test reply** requires an enabled
  bot and an allowed destination.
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
refresh the readings or start repair. **Check for Mac updates** refreshes
pairing and Mac readings from iCloud. **Advanced** opens additional pages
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
