# NativeAgent settings

The Mac and phone controls for models, permissions, connections, preferences, and data. [First
setup](GETTING_STARTED.md) · [Where things are](WHERE_THINGS_ARE.md)

## Mac · Control → Settings

`SettingsActions` declares the settings and their defaults, `BodySettingsPreferences` reads and
publishes the Mac's values, and `SettingsFace.swift` places them in this order. The agent reads and
changes the same ones through `setting.get` and `setting.set`.

| Section | Controls |
| --- | --- |
| How I look | Dark appearance, haze, **Default look**, view, sidebar, and whether what the agent works on stands beside the talk |
| Where I reach you | **Raise things unasked**, then the phone, Telegram, and Mac channels, and **Notification history** |
| What I carry across chats | Recall across conversations, memory in every reply, meaning-based memory, facts, and the knowledge graph |
| My inner life | **An inner life**, **What I start on my own**, **What runs in it** and **What shapes my replies** |
| Reading and search | Image understanding, PDF reading, and Search service |
| Shortcuts | The enabled summon shortcut shows the keys to press for chat or hold for voice, alongside Shotgun and **What is this?** |
| This app | Updates, data limits, and the running build |

**Default look → Go back to it** (`settings.default_look`), shown once you have changed either,
clears the saved appearance and haze, which takes both back to dark with a teal haze. A setting this
page does not place stands under **This app**. A setting the agent changes also stands in the Mac's
chat as the row its page draws, live, with what it was before. **Hide sidebar**
(`settings.sidebar_hidden`) is off by default and is the same preference as the menu's Show sidebar
and Hide sidebar.

On the Personality page, `personality.user_name` is the name the agent calls the user, 1 to 80
characters. Desk keeps earlier names, so what already waits on the user still matches.

`SettingsActions` defaults the phone, Telegram, and Mac notification channels to on. What proves a
delivery on each is `notifications.delivery_receipts`, a readout the agent reads by its id; it has
no row. `TrustMultimodalPolicy` defaults **Image understanding** and **Read PDFs** to on.
`TrustMemoryPolicy` defaults the graph, cross-conversation recall, and recurring-memory proposals to
on. **Memory in every reply** defaults to `active`. Off leaves direct recall of relevant
memories available when **Remember across conversations** is on. **Meaning-based memory**
switches between local semantic and word matching. Changing it reindexes memory.
**Remember across conversations** controls automatic recall. Turning it off leaves saved
conversations, memory writes and explicit searches available.

### My inner life

**An inner life** starts on. After onboarding with Chat configured and no saved master,
`NativeCognitionRuntime` fills missing preferences, master last. `NativeContextFlowConfiguration`
activates an absent mode. Saved choices stand. Off suspends
the agent's own work, background thoughts, feelings and associations in replies, reflection,
energy and body clock, automatic nights, dreams, weekly consolidation and overnight revision.
The row names the suspended parts. Each keeps its own setting, including edits while paused.
**Think about news in the background** governs reactions to news. These switches all start on.
**Reflections in 24 hours** takes 0 to 8 and starts at 2. Zero or turning reflection off also
stops dream reflections. Dream reflections do not spend the waking allowance.

**What shapes my replies** has three choices, each on by default.

| Choice | What the agent draws on |
| --- | --- |
| My own voice (`reply.voice`) | Personal writing, style and growth, even while inner activity is paused |
| How I feel (`reply.feelings`) | Current feelings, posture, shared phrasing and verbal habits |
| What comes to mind (`reply.associations`) | Personal associations, passing memories, [related names and pointers](MEMORY_SYSTEM_MAP.md#what-comes-at-the-opening), dream themes and news since the last conversation |

The previous summary switch set the last two together. A saved Off leaves both off and keeps
the agent's written voice. The switches leave the self, name, instructions, user preferences,
skills, history and promises intact. Style can still come through in conversation history.

**What I start on my own** (`settings.own_work`) replaces the **My hour** switch. A saved Off stays
off. On or no saved choice means **Whenever I like**. Setup, Settings and Cognition show the same choice.

| Level | What happens while the user is away |
| --- | --- |
| Off (`off`) | No own hours or new own queue steps. The agent’s own work rests on the Desk. |
| Once a day (`once`) | Up to one thought, round or fixed step. |
| A few times a day (`few`) | Up to three thoughts, rounds or fixed steps in all. |
| Whenever I like (`whenever`) | The agent can take or leave free hours. Rounds can follow each other. |

The user can choose here or ask in chat. The agent can lower any of these settings and **Raise things unasked** anytime and raise them only
in a turn the user opened. A refused increase explains where to change it without raising a card.
Trust still governs what the agent may do. Even under Full Mac, **Let me work unattended** points
here for frequency. The choice covers work begun in the agent's own thoughts, including ordinary queue
steps. User requests, command results, reminders and helpers keep their own timing even in a pursuit's conversation. See [the hour](SUBCONSCIOUS.md#the-hour) and [rounds](INTENTIONS.md#the-thing-in-hand).

### A value that cannot be read

If a preference's saved value cannot be read, its row says so and offers its valid choices with none
selected. An absent value takes its default and is not damage. Reading or refusing a change touches
nothing; only the allowed write copies the damaged value aside under the same key with `.unreadable`
appended, then writes the choice, and it reports done only when the copy exists and the saved value
reads back as chosen. Trust and other stores of authority keep their own recovery.

### Look, shortcuts and this app

`SettingsActions` defaults **Dark appearance** and **The window follows me** to on. `HazeColor`
defaults to teal and `SimpleViewMode` defaults to Simple. `AppQuietSettingsHost` supplies the
Shotgun shortcut choices. The default is Option–Space. Alternatives are Control–Option–Space,
Shift–Command–Space, and Off. **What is this?** is on by default (⌃⌥⌘W). When macOS refuses to
register a shortcut's keys, its own row says so, read from the registration; for Shotgun choose
another or use **View → Show Shotgun**.

**Raise things unasked** (`notifications.raise_unasked`) has three levels. Answers, reminders,
requested alerts and required decisions keep their routes at every level.

| Choice | Other news |
| --- | --- |
| Off (`off`) | Inbox only, with no alert or chat bubble |
| When I'm back (`later`) | Inbox and one grouped notice on return to the Mac or phone app |
| As it happens (`now`) | Normal delivery through enabled channels |

A saved Off stays off. On or no saved choice means **As it happens**. Raising the level does
not send old alerts. **Notification history** opens Inbox, where archived and
dismissed notes are under **Earlier**. **Updates** says whether checks are automatic, running or
have found a version. Use **NativeAgent → Check for updates…** or, for an offered version,
**Review update…** here. A saved notice that can’t be read stays in place until a new check
settles it. The agent can check and tell the user where to install. Only the user installs.
After an update, ask what changed. The agent gets the latest notes first, once, with the full
notes for each version in reach. **Show data limits** opens the bundled reference. Use **About → Copy build
identity** to copy the whole build readout; the row itself says the version. [Data
limits](data-bounds.md)

### Quiet hours

`TurnQuietHoursWindow` reads `quiet_hours` in `user_prefs.json` under the active data folder. Use
distinct local whole hours from 0 through 23. For example, `"quiet_hours": {"start": 22, "end": 7}`
spans midnight. The agent sets it with `quiet_hours.set {start, end}` when the user states their
hours, `quiet_hours.read` reads it back and `quiet_hours.clear` removes it. If the preference is
unreadable, setting or clearing it preserves the damaged file and saves the new choice.
`AttentionRouter` holds eligible notices until the window ends, then [lets
go](EXPERIENCE.md#delivery-and-face) an informational one already read, answered or replaced.
Failure notices, reminders and messages the user scheduled, and alerts they requested through a
named channel can surface during quiet hours.

### Automatic Doctor and Search service

`setting.get` and `setting.set` take `auto_doctor.enabled`, `auto_doctor.run_on_startup` and
`auto_doctor.interval_seconds`. The first two take Boolean values. The interval takes whole seconds,
with a minimum of 3,600 and a default of 604,800. The startup choice applies the next time the app
starts, the rest at once.

If a checked read reports damaged Doctor or Search service settings, use `setting.set` with the new
value. For Search service, use `research.search_url` and the SearXNG address. **Find on this Mac**
uses `auto` to find and save a local service. The write preserves
the damaged bytes beside the new configuration.

### Launch at login

After the first greeting, `AppDelegate` registers an eligible installed app once through
`SMAppService`. Manage it under macOS **System Settings → General → Login Items & Extensions**.
Removing it there survives relaunches and updates.

## Mac · Control → Providers

`ProvidersFacade` owns provider setup, connection checking, model lists, and routing settings. Use
**Accounts** to connect a provider, **Catalog** to inspect the model reading, and **Chat**,
**Work**, and **Mind** to choose the routes offered for those groups. The Mac composer's model,
Think, and Fast controls save the shared Chat group. The model's name opens one searchable list of
every model with its provider beside it; a pick shows at once, marked until it is saved. Where the
row has no room, Shotgun, context, Fast, Trust and Think leave it in that order and stay in that
list's lower half. In a helper's conversation, whose model is the helper's own, they refuse. The
controls offered are the ones the selected model has. `provider.choose` with `setting: "model"`
takes one whole choice: the model with optional `thinking` and `fast`, checked against that model
and saved in one write; left out, the model's default thinking applies and Fast is off. A `thinking`
or `fast` the model does not take is refused before anything is saved, never changed to something
else; a model change that carries the group's earlier thinking and Fast keeps fitting them to the
new model. Every `provider.choose` returns the group's committed model, account, thinking and Fast.

Telegram shares Chat with the Mac, iPhone and Slack. The verified owner's `/model`, `/think` and `/fast` commands use
`provider.choose` for Chat. They leave Telegram polling, credentials and allowlists alone. If an older Telegram choice
differs, Chat stands and the Chat section explains the change once. Saving Chat retires the old Telegram entry.

A turn takes one model choice when it opens. Work (`desk`) runs independent returns, looks,
making and carried rounds in a Desk item's own room. Conversations with the user or another agent
keep their own surface even there. Explicit choices and helper models stand. Mind covers memory,
reflection and nights. My hour (`studio_wander`) follows Mind unless set separately. The agent's
own thoughts in the `mind` conversation use Chat. The model choice leaves the audience, prompt,
access and reply route alone. Tool rounds, arrivals joining the turn and restarts keep that
choice, so a settings change applies to the next turn. Only a turn
[waiting for its account](TURN_RESILIENCE.md#provider-liveness) goes on with a new choice made meanwhile.
The model row shows the same reason and time as the waiting line, naming the affected activities when
only some of the group are held. A spent plan window follows the same ChatGPT sign-in across ChatGPT and Codex.
An iPhone Chat edit carries the control, the displayed choice and its routing revision. A new
revision clears pending model, thinking and speed picks. File access stays local. The Mac
checks both under the same lock as a composer edit. If the choice changed, both screens show the
saved choice and the refusal. Earlier phone builds send only the resulting values. The Mac accepts
a single change against the current choice and refuses mixed changes or edits stamped before the
second of the last save. A stale edit that looks like a single new pick can be indistinguishable.

The models to choose are the connected accounts' offered models, the same list in setup and the
Providers picker. Chat can begin when Chat's saved account is connected and its saved model is one
of them, or is a model the account no longer lists that Chat keeps from before, which is said as
such. A model known to be gone does not count. `ProviderSettingsSnapshot.readiness` is that one
answer for setup, the empty Chat room and the first greeting: ready, ready on a kept model, a Chat
model to choose, or an account to connect. Setup asks for a model only when a freshly read,
connected account offers models, and **Start without an account** is always there.

**Accounts** comes before the model choices. Opening Providers asks the connected accounts for a
dated reading. ChatGPT uses the Codex app server, Claude uses the signed-in account, DeepSeek gives
balances by currency and OpenRouter separates credits from key limits. The same reading takes in
usage reported on calls, including Anthropic and OpenAI API limits. There is no polling. Each account
shows what is left and any known reset or grant deadline in the user's local date and time.
An unavailable figure stays unknown. When only the reset count changes, grant details keep their original date.
Buying credits and using a reset are the user's decisions
and actions on the provider's side.

**Accounts** lists the accounts by the names the user knows (`ProviderInfo.shownName`; the agent's
account list keeps the runtime names), each with its kind or, in trouble, what to do on its own
line, and one status: Ready, Check failed, Rejected, Can't read or Not connected, coloured only for
trouble; one not checked yet has none. Every provider stands in **Accounts** once and keeps its row:
one not yet connected shows only **Sign in** or **Add key** there.

`ProviderConfigSheet` opens protected entry on the Mac, one sheet for every account
(`ProviderSetupWords`): a sentence saying where the credential comes from, then the one field or
Sign in button. A browser sign-in (ChatGPT, Codex CLI, Claude, xAI Grok) is one **Sign in with …**;
a key account takes its key and **Save**. Setup, Chat and Providers share one browser sign-in per
account. Leaving the sheet keeps it going. VoiceOver announces the result once for the account.
**Cancel sign-in** asks to stop the attempt. If the
save already started, the account shows the result or explains what could not be confirmed.
**Sign out** also removes the saved connection, including the app’s Codex copy for ChatGPT. The way to connect is inferred; any other way sits under
**Other ways to connect**, with an eligible Codex CLI sign-in's **Use it** and **Ignore** and, for
Claude, **Paste a setup token instead**, which shows `claude setup-token` to copy and takes the
token it prints. Switching the way with a pasted key asks before clearing it, and nothing changes
until **Save**. The one primary action sits at the bottom trailing edge, Return runs it, and it
becomes **Done** once the account is connected. **Test connection** is a quiet check, never needed
before Done. A pasted key is checked without saving it. Clear the field to check the saved key.
When Chat has no model the sheet shows **Model for Chat** directly. Otherwise **Use for Chat (optional)**
lets the user switch accounts. Long vendor lists group by vendor in setup, Accounts and the phone's
Chat choices. **Text only** marks models without picture input. For a selected OpenRouter model with
both rates listed, the sheet and Providers show input and output credits per million tokens.
These are list prices. [Reported costs](ANATOMY_OF_A_TURN.md#4-the-provider-request-is-assembled)
belong to individual calls. DeepSeek's Think choices come from the selected model. A model whose default is **Off**
starts with thinking disabled. Adding an account does not change Chat, except that when Chat has no
usable account the first working one is taken up (`adoptProviderForBlankSurfaces`). Pasting a Claude setup token
keeps the chosen default model. **Manage this
account** appears whenever something is saved, in any state, and holds **Sign in again**, **Sign out
of …** and **Remove key** or **Remove sign-in**. While a save or test is in flight, Cancel, Escape
and closing wait for it. Back in **Accounts**, **Test the connection** checks the saved account.
**Disconnect**, in the row's **…** menu whenever anything is saved, clears the saved connection;
**Sign in** or **Add key** replaces a rejected credential. `ProviderAPIKeyStore` owns key storage.
In **Catalog → Models**, **Refresh** fetches the model choices; first-party lists show when they
were fetched.

## Mac · Control → Trust

`NativeAgentEngine` draws Trust from checked policy and readings. `SecurityCenter` checks action
admission and `MacIntegrationPermissionStore` owns per-integration switches. The [authority
contract](ONE_DOOR.md#authority-and-receipts) owns standing, card, and Full Mac behavior.

Each part reads its own owner, so one that cannot be read says so at its place with **Try again**
and the rest stand. Security's logs, the privacy map and the copies are read when opened, and an
open one is read again when its source changes. A row shows what holds now, and a saved grant is
always there to turn off: with Mac control off its row says it is waiting for that, and under Full
Mac the saved switches stand under **Your own switches, for a narrower standing**. Standing, the Mac
control presets, the master and each kind ask before they change anything, and `TrustChange` words
each question from the policy before and after it: what comes on, what a saved switch brings back,
what goes off, and what starts asking differently.

| Section | What the user can do |
| --- | --- |
| What I may do | Choose **Standing** (Safe, Work mode, Builder or Full Mac), see files and backups, **Let me work unattended**, **Pause everything** |
| This Mac | Choose how the agent controls the Mac, its kinds of control, Chrome control, and open the workbench |
| In chat | Allow screen capture and image generation, read replies aloud |
| Apps and features | Set available Read and Write switches |
| macOS grants | Ask for a system grant, open its System Settings pane, or check that it works |
| Background watches | See the watches made for the user |
| Activity capture | Control recording, titles, access for answers, history length, and exclusions |
| Connected agents | Set authority for eligible saved contacts |
| Security | Inspect how a request is checked, what needed the user, and the logs |
| Your data | See data placement, back up now, and go back to a copy |

Reading aloud on the Mac uses a Mac voice by default. The optional cloud voice needs OpenAI API
as the Chat account and a separate key. With only a ChatGPT or Claude sign-in, ask the agent to
use the Mac voice if cloud reading was switched on.

See [Control your Mac](USER_GUIDE.md#control-your-mac) before changing **Standing** or
**Controlling your Mac**. It explains which actions need Full Mac and how to grant macOS access.

**In chat → Read replies aloud automatically** controls new answers on the Mac. Ask the agent
to turn on **Quiet mode** (`chat.quiet_mode`) to silence speech, including on request. The change
stops Mac playback and goes to the phone through the regular snapshot, immediately requested
for an active phone. It takes effect there on receipt. Dictation stays available.

In **Activity capture**, recording and access for answers start off. Under **Full Mac**, turning
on **Record which apps you use** also lets your agent answer from that history. **Let me answer
from activity history** shows the status in place of a switch. Your earlier choice of Off
doesn’t block access under Full Mac.
[What happens when you stop recording](../PRIVACY.md#mac-activity-and-access)

**Window titles** defaults to **App names only**, with **Window titles** and **Window and browser titles** as
alternatives. **Keep history for** offers 7, 14, 30, or 90 days and defaults to 30. Use **Exclude an
app → Choose an app on this Mac** to exclude it and request deletion of its prior activity. **Delete
all recorded activity → Delete everything** clears the activity database and keeps the settings.
A query discards its result if the recording policy changed during the read.
**Window titles** excludes known browsers and checks the Mac’s registered web handlers when
an app comes to the front and when answering from history.
Live readings still follow [access to the Mac](SENSES.md#body-joints).

**Your data → Copies of me** says when the last copy was made and where it stands, and holds **Back
up now**. The copy goes to iCloud Drive → NativeAgent-Backups while iCloud Drive is on, and stays on
this Mac, saying so, when it is off. Open the row for every copy, newest first. Older local
restore points say whether memories go back too. Backups made before each Mac had a folder
appear under **Earlier backups in iCloud Drive** until they move into the agent’s folder.
Other Macs’ folders appear under their own names. Open a copy for which Mac and version made it, what it holds, what
was left out and why, and what stays on this Mac. The row gives the copy date. When the agent
can't check requests to forget and settled tasks up to now, it says how far it can, or that it can't.
For a local restore point, only copies available on this Mac count. If a check is still
incomplete after restart, the Inbox says so. The agent reads the same with
`app {"page":"trust","item":"copies"}`.

**Go back to this** asks first, then gets the copy ready while the agent keeps working and shows how
far it is. Space is checked before offering a restart and again when the app opens.
A shortage says how much more is needed. **Stop** or **Not now** deletes what was prepared. **Restart now** uses the prepared
copy even if the original is offline. Otherwise it finishes the next time the app opens. Everything since is set aside on this Mac as one more copy,
permissions and sign-ins stay as they are, and work under way then stays stopped. One Inbox row gives
the copy date and how far the checks reached. For a copy from another Mac’s folder, it opens
Providers and points to [moving the phone](ios-device-pairing.md#move-to-another-mac). For this
Mac’s own copy, it opens the life from before. If it cannot be done, nothing changes, the app opens as
usual and an Inbox row says why ([going back](canonical_data_paths.md#going-back)).

## Mac · Control → Connectors

`ConnectorReadiness` gives each connection one row that keeps its place: Telegram, the iPhone, then
accounts and agents by name, kept secrets, and shared folders. A row says nothing more while it
works; when something is wrong it says the one thing and holds the act that fixes it.

When a saved Telegram message or its index cannot be read, the failure names its repair,
`telegram.repair`. It keeps the damaged bytes, reports what it set aside, and leaves an index in
place that it cannot account for whole. What was set aside stays of unknown delivery, so it is never
sent again by itself, and `/retry` in Telegram works from what can be read once the repair is done.

- **Telegram**. Choose **Enter bot token** in the Telegram row and use protected entry in Chat.
  While Telegram is off, message the bot and choose **Check sender**. Someone the agent turned away
  is a row with **Allow**; an allowed chat or user is a row with **Remove**; **Allow a chat** and
  **Allow a user** take a numeric ID. Allowing a group says that everyone in it can reach the agent,
  and a change that moves who can answer approvals on Telegram asks first and names them. Then
  switch Telegram on. **Bot token → Disconnect Telegram** deletes the token from the Keychain and
  turns Telegram off. `SettingsActions` owns the switches and allowlists. **Only answer when
  mentioned in a group** starts off. **Send a test reply** requires an enabled bot and an allowed
  destination.
- **Slack**. Choose **Connect**, enter **Bot token** and **App token** in `ConnectorWizardView`, and
  add at least one allowed channel or user ID. **Only answer channel messages when @mentioned**
  applies to channels. Choose **Save** to set up the Socket Mode connection.
- **Folders I may open**. Choose **Share a folder** and select a local folder. The
  `NativePanelPresentation` picker accepts an optional name and **Let me write to it**, which starts
  off. Choose **Share Folder** and check the path and access shown on the connector row.

The iPhone connection follows the [pairing contract](ios-device-pairing.md). Agent contacts follow
the [agent communication contract](agent-communication.md).

## iPhone · Settings

`SettingsViewFull` presents Appearance, Connection, Mac health, Places, Phone senses and About.
Connection shares [Chat’s next step](mobile_companion.md#transport-architecture), including
**Get the Mac update** when iCloud can’t find the paired conversation. **Refresh connection**
checks pairing and Mac readings in iCloud. **Repair connection** reopens pairing. Mac health
shows the Mac’s Doctor verdict and its reason when reported. **On your Mac** links to **Trust**,
**Connectors** and **Providers**, and **How I work** to **Knowledge Graph**, **Turn Inspector**,
**Mac Tools** and **Diagnostics**. Open it from the foot of the drawer. Use the Mac updater for the Mac app.
Get companion updates in the App Store. [Upgrade notes](release-notes/0.6.36.md#updating-from-0635) · [Pairing and repair](ios-device-pairing.md#repair-connection) · [Phone
senses](mobile_companion.md#where-the-user-is)

`NativeAgentAppearance` defaults **iPhone color scheme** to **System**, with **Light** and **Dark**
overrides. `HazeColor` defaults **iPhone haze** to **Teal**, saved independently of the Mac.
`PhoneLook` holds both choices and puts the color scheme on every window, so each page and sheet
follows it at once. What waits for the user shows in the [widget](mobile_companion.md#one-glance), which never carries the
words.

## Where is my data?

Use **Control → Trust → Your data → Privacy map** to find the active path, the recorded iCloud
folder when known, export options and removal steps. Monthly copies follow iCloud Drive for this
Mac. Disabling it affects all apps and leaves earlier copies in place. `PrivacyMap` supplies the
inventory. The `defaultDataRoot()` resolver honors `NATIVE_AGENT_DATA_ROOT`. `CopyLaw` says what a
copy of the agent holds. [Canonical data paths](canonical_data_paths.md#root-resolution) ·
[Retention and deletion](../PRIVACY.md#retention-and-deletion)
