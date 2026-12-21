# NativeAgent user and agent guide

Use NativeAgent for conversation, continuing work, memory, and actions across
the Mac and its connected surfaces. This guide gives each activity's entry point
and source owner. [Getting started](GETTING_STARTED.md) ·
[Where things are](WHERE_THINGS_ARE.md)

## One body across surfaces

`NativeAgentEngine` owns the running body. Surfaces admit a `Turn`.
`TurnRunner` and `TurnEngine` serve
conversation execution. `MacChatTurnRuntime` owns Mac chat admission and
lifecycle.
`ExperienceStore` holds the agent's record. A `Happening` carries a change
into that life, `OneClock` owns scheduled wakeups, and `OrganismKernel`
holds the body's state. The Mac renderer reads and acts through `FaceLink`.
The phone reads projections and sends signed requests to the same body.
[Turn anatomy](ANATOMY_OF_A_TURN.md) · [Experience](EXPERIENCE.md) ·
[Attention](SUBCONSCIOUS.md#attention) · [Organism](ORGANISM.md) ·
[Mobile transport](mobile_companion.md#transport-architecture)

## Chat

`ChatView` presents the selected conversation. Use the composer to send
text, attach a file, or speak. A dropped, pasted or chosen file sits in the draft
at once as Preparing; one that could not be read stays in the draft with why until
the user removes it. Send refuses while a file is preparing or failed and keeps the
draft, and the main and detached windows and Shotgun share one draft and one send
at a time. Use **Stop** to cancel ongoing work; it stops the turn on screen, a turn
that had already finished is left as it is, and nothing wider is stopped. The turn's
settlement follows the [Stop law](STOP.md). Under a sent message, the Mac says
**Waiting** while a turn is working and the message is saved and waits for its own,
and **Stopped partway** once its reply was stopped. A conversation left scrolled up
opens again in the same window at what was at the top, when that is still loaded and
shown; otherwise, and for one left at its end, it follows the end. The Mac composer's model, Think,
and Fast controls save the shared Chat group. [Chat routing](SETTINGS.md#mac--control--providers) ·
[Chat controls and shortcuts](WHERE_THINGS_ARE.md#chat)

`ChatSlashCommandRegistry` supplies the Mac composer's slash menu. Type
`/` to discover commands or send `/help` for the complete list in Chat.
Use **File → New chat** (⌘N), the chat sidebar's **New** button, or `/new` to
start another conversation. Use `/context`
to open the context reading, `/export` for a Markdown copy, or `/clear`
to request a confirmed clear. `ShellAskBar` submits a question from another
page with that page's context, follows the turn that received the question
(the running turn when the question joined it), and provides a way back to the
chat it used. **Continue from results** on a failed reply is offered and admitted
only while that failure is still the conversation's latest reply, as Restart is,
and its words are saved only if nothing newer arrived first. A failure notice that
was never saved to the conversation offers no Retry.

`ChatSlashCommandRouting` sends absolute paths such as `/tmp/file` as chat
text and reports unknown commands while preserving the draft. Slash commands
keep pending attachments. Detached Chat directs command use to the main
window; HUD chat runs `/new`, `/model`, `/think`, `/fast`, `/persona`, `/remember`,
`/note`, `/scratch` and `/help` itself and directs the rest to the main window.
`/new`, `/clear`, `/tools`, `/export`, `/help`, `/settings`, `/helpers`,
`/agents`, `/today`, `/desk`, `/forget`, `/voice`, and `/context` take no
arguments. Invalid arguments leave the draft in place. If `/context` cannot open the
receipt, Chat shows “Context receipt isn't available in this composer.”
**What I was given** labels the text as the last saved context and shows any
known save failure. If the app could not save the publication status, the
warning is available for the current app session.
`/connect slack` opens Slack setup. `/connect telegram` and `/connect iphone`
open Connectors, and an unsupported service name reports the setup limit.

## Home, Desk, Today, and notifications

`HomeFace` gives the agent its current rooms and places through `app`.
On the Mac, open **Desk** for work, dependencies, and schedules. **Today**
surfaces work and what needs the user. **Notifications** is the Inbox
surface for attention and decisions. `DeskFacade` owns Desk operations.
`AttentionRouter` routes notifications, and `ApprovalDecisionAction`
resolves reviewed approval decisions. [Desk vocabulary](DESK.md) ·
[Experience and delivery](EXPERIENCE.md#delivery-and-face) ·
[Notification actions](siri-notification-actions.md)

In **Desk**, use **New task** on the Mac to start a task. Open an existing
item to see its dependencies, notes, and progress. **On the table** shows
the work the agent laid on Desk items. `DeskFacade` serves those reads
and edits.

## Make, memory, and personality

Open **Work pane → Make** for the conversation's produced artifacts.
`WorkPaneMakeView` presents the selected artifact. Use **Memories** for
saved facts and the graph, and **Personality** for identity and dreams.
`MemoryStore` owns durable memory and [the self](AGENT_IS_THE_APP.md#the-self)
the agent holds in mind, and `PersonaFacade` serves its persona documents.
Personality's **Lately in mind** shows what lately arrived in the agent's self
or left it, by whom and why; a passage the agent rested still comes back when
memory recalls it.
Use **Forget this…** in Memories to remove a selected memory and any copies
that differ only in case or whitespace. Forget hides matching proposals from
review and history and refuses new matches. [Memory map](MEMORY_SYSTEM_MAP.md) ·
[Data and deletion](../PRIVACY.md#retention-and-deletion)

## Capabilities and the agent's door

The agent enters through `app`. `AppToolExecutor` dispatches the call,
and `AppActions` joins native and authored actions in one inventory.
Start with `app {}`, read a relevant page and its items, or use `find`
to locate the owner and signature before acting. `Parts` reads admitted
parts. A part can supply a face or verbs, with execution authority checked at
the door. [One-door contract](ONE_DOOR.md) · [Parts and abilities](skill_manifest_spec.md) ·
[Capabilities](CAPABILITIES.md)

## Helpers: standing bots

Use **Desk → Helpers** to view a helper's brief and results. `BotsFace`
publishes the Helpers controls. Choose **Run once** for an explicit run. **Paused**
stops scheduled and event-driven work. **Run once** and manual messages remain
available. A scheduled helper wakes through `OneClock`.

You can keep a helper on demand, give it a time limit or let it keep working
until you pause it. Try “Check every four hours for a month and brief yourself
each time.” Automatic starts end at the cutoff. Work underway can finish, and
you can still talk to the helper or run it once.

Ask for a private report to your agent, for example “Check every four hours
and brief yourself when something changes or you can't check.” Your agent
can also ask for every report. Private reports go to the agent's thoughts.
Your existing personal alerts keep their own destination.

Ask the agent in Chat to pin a connected provider and model for a helper, or
to have the helper follow Chat again. `BotChatContract` checks helper routing,
and the helper composer directs edits back to Chat. `BotRunConversation`
tracks the return address. The requesting conversation receives a status
line with a link to the full saved reply in the helper's conversation.
A run started on the helper page stays in that helper's conversation.
[Desk and schedules](DESK.md) · [Agent communication](agent-communication.md)

### Codex and Claude Code as specialist builders

`ClaudeBridgeRuntime` owns local agent bridge discovery.
`AgentHostDirectory` owns the paths. Connect a local coding agent as a
specialist and read its returned work in the requesting conversation. See the
[agent communication guide](agent-communication.md) for connection, authority,
and result delivery.

The standard Codex connection includes [local chat access](agent-communication.md#codex-sessions).
Find Codex in **Agents**, connect it if needed, then restart Codex if prompted
so it loads the return connection. You can ask your agent to find a project
chat, read the last reply, or continue that chat and bring back the answer.
If Codex is already working there, a queued message may have to wait until
its client opens the chat. Connecting does not start a supervision loop.

Connect or reconnect **Claude Code** in **Agents** to let the agent find,
read, and message [local Claude Code sessions](agent-communication.md#claude-code-sessions).
Sending into an open session requires Full Mac and contact elevation.
Connecting turns on `crossSessionInbound`
in the settings file the Connect card names (`~/.claude/settings.json` by default)
so every Claude Code session on this Mac can accept messages from other
sessions. Disconnecting restores the previous setting if NativeAgent
changed it and it still has the value NativeAgent wrote.

## Providers

Use **Control → Providers** to manage model accounts and the Chat, Work, and
Mind choices. `ProvidersFacade` owns account and routing changes.
[Provider settings](SETTINGS.md#mac--control--providers)

### Meta Model API

Choose **Meta** in the Mac's provider setup and enter its API key in protected
entry. `ProviderAPIKeyStore` holds the key. `ProviderRouter` checks
Meta's models endpoint, and `FirstPartyModelDiscovery` owns the account's
discovered model list. Choose from the models and controls that the app shows
for that account.

## Trust and approvals

The composer and **Control → Trust** expose the current standing. Review an
approval using its conversation card or the Inbox. `TrustCenter` and
`SecurityCenter` own policy admission. The
[authority contract](ONE_DOOR.md#authority-and-receipts) owns when actions
need a card, including what Full Mac grants.

### Turn on Mac computer control and the activity watcher

Open **Control → Trust → Mac access and control** and use **Set up Mac access**
when offered. Under **Trust → macOS grants**, check **Accessibility** for
desktop interaction, **Screen Recording** for capture, and the app-specific
**Automation** grant where needed. Use **Ask macOS** for an offered prompt and
**Open System Settings** for its privacy pane. `SystemPermissionPreflight`
specifies which grants are waiting for a restart. Restart once when the row
says the granted access takes effect on launch.

When a blocked action files a permission card, use **Allow** in the foreground
Mac window. `SystemPermissionPreflight` walks the in-place prompts first,
retaining any individual error, then opens the needed System Settings panes
one at a time. Return to NativeAgent after each pane. Use **Continue** if the
card is still waiting or **Not now** to end the request.
`InlineInteractionCoordinator` offers a restart and **Go through again**
when a grant needs a fresh launch. The Trust row **Ask for every prompt not
yet answered** starts or continues the grouped flow. The app's **Read** and
**Write** switches are separate.
[Authority and receipts](ONE_DOOR.md#authority-and-receipts) ·
[Activity capture](SETTINGS.md#mac--control--trust)

`MacChromiumAccessibilityState` holds renderer preparation for the target
process. Interactive AX reads and actions share that preparation. A complete
empty topology can justify opening Manual Accessibility. Enhanced mode
requires checked readback. Renderer readiness comes from observed content.
An incomplete probe leaves topology unknown, and passive observations leave
the flags alone. System UI and nonregular helpers are excluded from
preparation. [Senses](SENSES.md)

When a frontmost look reaches NativeAgent, `MacFourVerbs` offers its
in-process page and can name the on-screen app behind it in `behind_app`.
Use the named app for a separate look. `MacActClosedLoop` reports observed
effects. A contradicted destination can return `acted_mismatch`. An act whose
window was read after the input says what that read saw: the window changed,
nothing changed, or another window is in front. A declared expectation is
judged apart as met, unmet or unread. An act with no read after it stays
unknown, and so does typed text that reads unchanged or different and an
answer readout that is unreadable or unchanged; inspect the target before
repeating one of those. [Authority and receipts](ONE_DOOR.md#authority-and-receipts)

## Search, shared folders, and messaging

Set a SearXNG address under **Settings → Preferences → Advanced → Search
service**, or use **Find** there. `WebSearchRoutes` owns the search route.
Use **Control → Connectors** to share folders or connect a messaging
service. `TelegramFacade` owns Telegram setup and sender checks.
`SlackSocketModeLoop` admits Slack events into the Mac engine.
[Connector setup](SETTINGS.md#mac--control--connectors)

## Settings

See [Settings](SETTINGS.md) for the Mac and phone controls and
[Where things are](WHERE_THINGS_ARE.md) for navigation.

## iPhone and iPad

`ChatStore`, `PairedMacClient`, and `iCloudSyncEngine` connect the phone
interface to the Mac body. See [Mobile companion](mobile_companion.md).

### Pair with your Mac

Follow [Pair with the Mac](ios-device-pairing.md). That guide owns setup,
confirmation, and removal.

## Health and troubleshooting

Open **Diagnostics** to see Doctor's latest findings under **Needs attention**
and **Checks**. `DoctorFacade` owns the body's health reading. Check the
action's receipt for the specific outcome, and use [Support](../SUPPORT.md) to
investigate setup or delivery failures.
