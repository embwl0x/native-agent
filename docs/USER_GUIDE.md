# NativeAgent user and agent guide

What the user can do with NativeAgent, activity by activity, with the owner of each in the code.
[Getting started](GETTING_STARTED.md) · [Where things are](WHERE_THINGS_ARE.md)

It is one agent on every surface: `NativeAgentEngine` is the running body, every surface hands it a
`Turn`, and the Mac window and the phone show and act through it. [Turn
anatomy](ANATOMY_OF_A_TURN.md) · [Experience](EXPERIENCE.md) · [Mobile
transport](mobile_companion.md#transport-architecture)

## Chat

`ChatView` presents the selected conversation. Use the composer to send text, speak or attach files and
folders. On Mac you can drop or choose a file of any size. The copy stays as it was when you chose
it, even if you change the original. A folder stays live on your Mac. You can point to that message
from your phone without uploading the folder. Use the × on a card to remove it from the draft.
A selection sits in the draft at once as Preparing. One that could not
be read stays in the draft with why until the user removes it. A conversation has one draft, shared
by the main and detached windows, the HUD and Shotgun, its files among it, and one ordered line of
messages on their way. When the words can't go yet (a file is preparing or failed, a picked model is
still being saved, the screen is being pictured) Send is off, the words stay in the field and the
reason stands under Send. While the input method is choosing a character, Return confirms the
candidate. Otherwise Return sends the message. One that did not go stays
where it was sent with why, **Send again**, **Edit** and **Remove**, even when its words were saved;
Send again keeps one copy. Once your agent has your message, you can send a correction straight away.
If your agent takes both messages together, reopening the window won’t start the work again.
Edit puts its words and attachments
back in an empty field, or trades places with the draft in it. Drafts and unsent messages keep their
attachments across a restart. **Show my screen** keeps the original resolution and fits the picture once
for the model receiving your message. If you leave the conversation before the picture is ready, nothing
is sent and the words stay in that draft with why. A conversation left scrolled up opens again in
the same window at what was at the top, when that is still loaded and shown; otherwise, and for one
left at its end, it follows the end.

Sending takes you to the newest message on the Mac and iPhone, even partway through an answer. In
the HUD, the chat then stays at the end and scrolls as the reply is written. Scroll up to hold your
place; scroll back down or press the down arrow in the message box to follow again.

While a turn runs, **Stop** stands beside Send; the two never change places. It stops the turn on
screen and nothing wider ([the Stop law](STOP.md)). Under a sent message, the Mac says **Waiting**
while a turn is working and the message is saved and waits for its own, and **Stopped partway** once
its reply was stopped. On the Mac, speech goes at the caret or replaces what you selected when the
first words appear. When you dictate into Japanese text, the Mac leaves the words together.
Discard brings back the selection if you haven’t edited the spoken words.
If dictation picks up no words, your draft and attachments stay in place even if you pressed Send.
While you write, Page Up and Page Down
turn the conversation and Up in an empty field brings back the last thing you sent, from here or
your phone, Telegram or Slack. The Mac composer's model, Think, and Fast controls save the shared
Chat group. In Telegram, `/model` shows that same choice. Choosing there changes Chat on the Mac,
iPhone, Telegram and Slack. [Chat routing](SETTINGS.md#mac--control--providers) · [Chat controls and
shortcuts](WHERE_THINGS_ARE.md#chat)

### When you only want answers

Open **/settings** on the Mac or ask in chat. For example, “Turn off An inner life, Raise things
unasked and Remember across conversations. Stop recording my activity and turn on Quiet mode.”
These [settings](SETTINGS.md) pause the agent’s own work, leave other news in Inbox, stop
automatic recall across chats and silence speech once the phone syncs. Existing reminders,
scheduled work and required decisions keep their own timing.

In **Trust → Activity capture** check live access separately. Full Mac still allows live readings.
Review **Apps and features** for sources you want the agent to stop following. Chat and memory
are still saved. Use **/forget** to choose one memory, **/clear** to clear the current chat and
[Privacy map](../PRIVACY.md#retention-and-deletion) to find earlier copies.

### What stands in a reply

- **A table.** On the Mac, a header sorts, reverses, then restores the written order. Both devices
  read dates, times and numbers from the whole column, including month names and AM or PM in your
  language, full-width digits and decimal digits in other scripts. Your date order and thousands
  separator break ties. When only the order is clear you can sort, with no scale to chart. If the
  order is uncertain the rows stay as written.
  Copy hands other apps the cells as written. On the Mac a row's right-click menu has **Copy row**.
  VoiceOver reads a cell with its column heading and the first value in the row. On the Mac you can
  also reach the row's actions through VoiceOver.
  A finished table that names three or more things and holds their amounts has **Show as chart** beside Copy and in its right-click
  menu (in the table's corner on the phone): the same rows as a line over dates or times, else as
  bars in the order the table stands in, saying the amounts as written. **Show as table** turns it
  back. It stays as it was left, in every window, until the app quits, and the message itself never
  changes; Find shows the table while it stands at a match in it. A total or an average stays in the
  table only. Only unambiguous amounts are plotted, and they share a scale only when their units agree.
- **A picture or file** stands right where it was shown, and the next words come below it. A movie,
  a document, a page or a 3D file shows itself, whoever sent it, once the Mac has the message.
  Pictures sent together fit across the conversation and wrap into rows. Click one to look and use the arrow keys to go
  through them. Drag any picture or file out to Finder or another app. An opened work fold shows the
  screens, pictures and files each step saw or made while they are still on disk.
- **A setting the agent changed** stands as its own row: the same switch or choice its page has,
  showing what the setting is now and saying what it was. Move it there and it moves on its page
  too; its name opens that page. A setting no page has a row for, and any setting on the phone,
  stands as a line with its old and new value.
- **A live view**: drag its title onto the desktop in the HUD, or pick Take out from its menu, and
  Close puts it back. Once it is over a still of it stays, and an export carries its words.
- **A link** says where it goes when its words don't, while you point at it on the Mac.

### From another app

Select words, a picture or Finder files and pick **Services → Ask NativeAgent**, or press ⌃⌥⌘W over
anything. The chat comes up over that app with what you handed me on the line above the field, or in
the tray, and nothing goes until you send it. [All shortcuts](WHERE_THINGS_ARE.md#chat)

### Commands

Type `/` to find a command, or send `/help` for the list (`ChatSlashCommandRegistry`). Start another
conversation with **File → New chat** (⌘N), the sidebar's **New** button, or `/new`. `/context`
opens the context reading, `/export` saves a Markdown copy, `/clear` asks and then clears,
`/connect slack` opens Slack setup, and `/connect telegram` and `/connect iphone` open Connectors.

On the Mac or in your Telegram DM, `/persona` shows the current choice and available personas.
Use `/persona name` to choose one for all conversations, even if the old choice is unavailable.
The name you give the agent in Settings is separate.

A path such as `/tmp/file` goes as chat text; an unknown command, or a wrong argument, leaves the
field as it was with the reason. Commands keep pending attachments. A detached window sends you to
the main window for commands; the HUD chat runs `/new`, `/model`, `/think`, `/fast`, `/persona`,
`/remember`, `/note`, `/scratch` and `/help` itself.

The bar at the bottom of a page keeps a separate draft for each item you open. Its title appears
above your words. Open another item and come back to find your words and files where you left them.
Close the item to write about the page or use **Drafts** to pick an unfinished draft by title,
even if the item is gone. **Back to page** returns to the page draft.
Return sends your question to the selected conversation. **Open question** takes you to your
message. **Open answer** takes you to the saved reply. Reopening the window while the agent works
resumes that view without sending your question again.
**Continue from results** and Restart on a failed reply are there only while that failure is still
the conversation's latest reply. **What I was given** shows the last saved context, and any failure
to save it.

## Home, Desk, Today, and notifications

`HomeFace` gives the agent its current rooms and places through `app`. On the Mac, open
**Table** in Simple or **Desk** in Advanced for work, dependencies and schedules.
**Today** is what the user doesn't know yet: what waits on them,
the answers they haven't read, what changed (other agents' sessions that ended while they were
away included), then their day from calendar, reminders and what they said they would do ("I'm
calling the bank tomorrow"). What they have read leaves by itself, and the agent's own day is one
folded row, which also says what its own time came to (what it found out, made or can now do) and
opens it. Plans they mention never nudge: a reminder is made when they ask for one. **Inbox** holds
what needs the user's answer, what went wrong, and news. `DeskFacade` owns Desk operations.
`AttentionRouter` routes notifications, and `ApprovalDecisionAction` resolves reviewed approval
decisions. [Desk vocabulary](DESK.md) · [Experience and delivery](EXPERIENCE.md#delivery-and-face) ·
[Notification actions](siri-notification-actions.md)

When the agent finishes a Make piece on a project the user picked back up, **What changed**
keeps the chosen version across midnight on Mac and iPhone. The row says whether the agent
checked that version. After the user sees it, the link stays in **Inbox** and **Desk**.

In **Desk**, use **New task** on the Mac to start a task. Open an existing item to see its
dependencies, notes, and progress. **What I made** shows the agent's newest pieces, and an item
draws the pieces laid on it. **Reply** answers the question on an item from the page's own line at
the bottom. **What's over** holds closed items and finished jobs by day. `DeskFacade` serves those
reads and edits.

## Make, memory, and personality

Open **Work pane → Make** for everything the agent has made: a wall of pictures, newest first. Press
one and it opens in place; the left and right arrow keys go to the next piece, up and down through
its versions, and Escape puts it back. Pinch or double-click to zoom, drag it out to Finder or into
the chat, or press **Ask about this** and type. To ask about one spot, press and hold on the opened
picture and drag over it; in a movie that stops it at that moment. Your next message is about that
area, and the next version opens on it. A click lets it go. It works the same on the iPhone.
A film the agent makes of places plays whole at once, a place without its picture showing its words.
In the strip under it, press a place to play from there, drag it to another turn, drag its edge for
its length, or press its words to change them; sounds lie below. **Save as…** writes one video.
**Compare** lays two versions over each other. Drag the divider or focus it and use the left and
right arrows or the VoiceOver adjustment. A document saves as Word or
PDF with its pictures, a page as PDF. **Save to** your project's folder, by its name, or **Save
as…** anywhere you like; **Copy** puts it on the clipboard. Each takes the version you are looking
**Compare** lays two versions over each other with a divider you drag. A document saves as Word or
PDF, a page as PDF. The save notice names the destination and warns if pictures are missing or could not be verified.
If the save is uncertain, check the destination before saving again. The picture warning still appears.
**Variations** asks about the selected version of a picture.
Choose **Save as…** to pick a folder. In a project, **Save to** names its folder.
**Copy** puts the piece on the clipboard. Each takes the version you are looking
at, with your last change in it, and only the piece: **What was asked for** has **Copy the words**.
**Find** in a table looks in every row and column and brings you to the cell. On the Mac, Tab to
the table and use the arrows to move between cells. Press Return to edit a cell in the latest version.
Return saves the edit and Escape cancels it. Both take you back to the table. Use **Memories** for
saved facts and the graph, and **Personality** for identity and dreams. `MemoryStore` owns durable
memory and [the self](AGENT_IS_THE_APP.md#the-self) the agent holds in mind, and `PersonaFacade`
serves its persona documents. Personality's **Lately in mind** shows what lately arrived in the
agent's self or left it, by whom and why; a passage the agent rested still comes back when memory
recalls it. In Memories, open the memory and choose **Forget…**. This removes matching memories and
proposals even when case or spacing differs. Chats and existing backups stay separate. [Memory map](MEMORY_SYSTEM_MAP.md) · [Data and
deletion](../PRIVACY.md#retention-and-deletion)

## Capabilities and the agent's door

The agent reads and acts through one door, `app`, which holds the native actions and the abilities
it wrote in one inventory. The user sees both on **Capabilities**, and Trust decides at the door
what may run. [One-door contract](ONE_DOOR.md) · [Parts and abilities](skill_manifest_spec.md) ·
[Capabilities](CAPABILITIES.md)

## Helpers: standing bots

Use **Desk → Helpers** to view a helper's brief and results. `BotsFace` publishes the Helpers
controls. Choose **Run once** for an explicit run. **Paused** stops scheduled and event-driven work.
**Run once** and manual messages remain available. A scheduled helper wakes through `OneClock`.

You can keep a helper on demand, give it a time limit or let it keep working until you pause it. Try
“Check every four hours for a month and brief yourself each time.” Automatic starts end at the
cutoff. Work underway can finish, and you can still talk to the helper or run it once.

Ask for a private report to your agent, for example “Check every four hours and brief yourself when
something changes or you can't check.” Your agent can also ask for every report. Private reports go
to the agent's thoughts. Your existing personal alerts keep their own destination.

Ask the agent in Chat to pin a connected provider and model for a helper, or to have the helper
follow Chat again. `BotChatContract` checks helper routing, and the helper composer directs edits
back to Chat. `BotRunConversation` tracks the return address. The requesting conversation receives a
status line with a link to the full saved reply in the helper's conversation. A run started on the
helper page stays in that helper's conversation. [Desk and schedules](DESK.md) · [Agent
communication](agent-communication.md)

### Codex and Claude Code as specialist builders

Connect a local coding agent as a specialist and read its returned work in the requesting
conversation. See the [agent communication guide](agent-communication.md) for connection, authority,
and result delivery.

The standard Codex connection includes [local chat access](agent-communication.md#codex-sessions).
Find Codex in **Agents**, connect it if needed, then restart Codex if prompted so it loads the
return connection. You can ask your agent to find a project chat, read the last reply, or continue
that chat and bring back the answer. If Codex is already working there, a queued message may have to
wait until its client opens the chat. Connecting does not start a supervision loop.

Connect or reconnect **Claude Code** in **Agents** to let the agent find, read, and message [local
Claude Code sessions](agent-communication.md#claude-code-sessions). Sending into an open session
requires Full Mac and contact elevation. Connecting turns on `crossSessionInbound` in the settings
file the Connect card names (`~/.claude/settings.json` by default) so every Claude Code session on
this Mac can accept messages from other sessions. Disconnecting restores the previous setting if
NativeAgent changed it and it still has the value NativeAgent wrote.

## Providers

Use **Control → Providers** to manage model accounts and the Chat, Work, and Mind choices. [Provider
settings](SETTINGS.md#mac--control--providers)

If an account hits a limit, needs a new sign-in or is missing, the agent keeps your request. The chat and
Providers show the reason when the provider gives one. A time can mean a reset, a pause the provider
requested or the agent's next try. The turn continues when it can, including if you choose another model.
Stop ends it. ChatGPT and Codex share the same plan limit. If the account gives a reset time,
you can see it even when the limit arrives partway through a reply.

## Trust and approvals

The composer and **Control → Trust** expose the current standing. Review an approval using its
conversation card or the Inbox. `TrustCenter` and `SecurityCenter` own policy admission. The
[authority contract](ONE_DOOR.md#authority-and-receipts) owns when actions need a card, including
what Full Mac grants.

### Control your Mac

To let your agent read controls, click or type, open **Control → Trust → What I may do →
Standing**. Those actions, clipboard access and desktop document reads require **Full Mac**.
Review the whole grant before you choose it.
Your agent can also send things out, delete files for good and reset macOS privacy permissions
without asking again. Explicit blocks still apply. Choosing **Assistant** under **This Mac →
Controlling your Mac** changes your standing and turns off that desktop access.

macOS decides each system permission separately. Under **Trust → macOS grants**, check
**Accessibility** for desktop interaction, **Screen Recording** for capture,
and the app-specific **Automation** grant where needed. Use **Ask macOS** for an offered prompt and
**Open System Settings** for its privacy pane. `SystemPermissionPreflight` specifies which grants
are waiting for a restart. Restart once when the row says the granted access takes effect on launch.

With Full Mac and screen access, your agent can capture unmasked pictures, including any
visible password or key. They can reach your model provider. [Local working copies](data-bounds.md)
are eligible for cleanup after seven days. Backups of your agent and phone sync leave these
working copies out. Saved text keeps its redaction.

In **macOS grants**, choose one permission to ask for just that access. **Ask for every prompt
not yet answered** groups unanswered prompts when several remain. A closed app has its own
Automation check. If you decline a prompt, the card moves on. Use **Open System Settings** on
that row to change your mind. Calendar can allow adding events only. Photos and Contacts can
allow just your selection. The receipt shows these limits. The app's **Read** and **Write**
switches are separate. Calendar and Reminders offer a read here only when macOS allows it
and **Read** is on under **Apps and features**.

When a blocked action files a permission card, use **Allow** in the foreground Mac window.
`SystemPermissionPreflight` walks the prompts first, then the switches in System Settings one
at a time. Drag the guide's NativeAgent tile into the list or turn on the existing switch.
The **Window** menu can show the app in Finder or close the guide. When macOS confirms access,
the guide says so. Use **Continue** to resume after quitting or revisit a missing permission.
Choose **Not now** to end the request. If newly granted access takes effect at launch, the card offers one restart and
**Go through again**. Leaving a switch off requires no restart. [Authority and
receipts](ONE_DOOR.md#authority-and-receipts) · [Activity capture](SETTINGS.md#mac--control--trust)

After it acts in an app, the agent says in one sentence what was seen: done, not done or not known.
It does not repeat an act blind, and at the end it says once whether your front window or pointer
moved because of it. [What an act answers](ONE_DOOR.md#authority-and-receipts)

## Search, shared folders, and messaging

You can give the agent links to compare or [watch for changes](INTENTIONS.md#watching-a-read).
For web search, open **Settings → Reading and search → Search service**. Choose **Find on this Mac**
to look for a local service. Without a service, search uses Chrome. If neither is available,
search reports that it has no route.

To work in a page you already have open, name the browser and tab. Chrome tries to reconnect on its own.
If it stays disconnected, choose **Reconnect Chrome**. Using another browser through [Mac control](#control-your-mac)
requires its own permissions.

Use **Control → Connectors** to share folders or connect a messaging service.
`TelegramFacade` owns Telegram setup and sender checks. `SlackSocketModeLoop` admits Slack events
into the Mac engine. [Connector setup](SETTINGS.md#mac--control--connectors)

## Settings

See [Settings](SETTINGS.md) for the Mac and phone controls and [Where things
are](WHERE_THINGS_ARE.md) for navigation.

## iPhone and iPad

[Pair with the Mac](ios-device-pairing.md) adds the phone, and [Mobile
companion](mobile_companion.md) says what it shows and how it reaches the Mac.

## Health and troubleshooting

Open **Diagnostics** to see Doctor's latest findings under **Checks**, each once with its repair;
its field finds one by a word. **How I'm running** says how much is left of a sign-in's plan and
until when, once the provider has said so, and why the app was gone stands under **Wrong elsewhere**
while the build macOS ended is the one running. `DoctorFacade` owns the body's health reading. Check
the action's receipt for the specific outcome, and use [Support](../SUPPORT.md) to investigate setup
or delivery failures.
