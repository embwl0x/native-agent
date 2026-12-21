# Where things are in NativeAgent

Find the same conversation, work, and agent controls on the Mac and phone.
`ShellSurface`, `SidebarItem`, and `SurfaceLayout` own the names, grouping,
and layout. The visible tabs follow the active layout.

## The Mac window

| Place | What opens there |
| --- | --- |
| **Chat** | Transcript and composer. |
| **Table** in Simple, **Desk** in Advanced | Desk, Today, Notifications, and Helpers |
| **The agent's name** | Memories, Personality, Capabilities, and the agent's published pages |
| **Control** | Trust, Providers, Connectors, and Settings |
| **Diagnostics** | Diagnostics, Cognition, and Chat turn details |

`SimpleShellView` keeps the agent card alongside the current place.
`ShellSurfaceTabs` draws available tabs for the selected place. Agent view
opens the agent's Home and read-only rooms. Retained room previews come from
the selected conversation. Home checks the current Mail Read grant before
showing retained message previews or inbox counts. [Settings](SETTINGS.md) ·
[User and agent guide](USER_GUIDE.md)

The brain menu in the macOS menu bar is supplied by `NativeAgentApp`. It
opens the app or browser, refreshes status, runs health checks, and
restarts the app. It shows the current status and, when the Desk count is
available, the Desk items waiting on the user plus any phones waiting to pair,
with a badge for a positive total. The recording menu offers **Stop recording** and **Activity settings…**.

### Navigation shortcuts

`FaceWindowCommands` provides the **Navigate** menu. `NavigateMenuPresentation`
assigns the first nine built-in pages in the Advanced layout's rail order.
Read the menu for the current assignments.

| Mac shortcut | Action |
| --- | --- |
| ⌘K | Open the command palette |
| ⌘1–⌘9 | Open a numbered page in Navigate |
| ⌘⇧A | Open Approvals |
| ⌘⇧I | Open Inbox |
| ⌘R | Refresh status |
| ⌘Q | Quit NativeAgent |
| ⌘⌥B | Open the Browser window |

### Chat

`ChatView` owns the transcript and composer. The conversation list appears
when the active layout supplies chat content and the sidebar is visible.
Use the Work pane for **Steps**, **Screen**, **Make**, or **Sense**.
In Advanced Chat, a live preview can open Screen. To see or forget why the
window stays put or Work stays closed, open **Memories → What my hands learned**.
`WorkPaneState` owns pane visibility and selection. On relaunch it restores the
last Steps, Screen, Make, or Sense tab and the saved Make reference and versions.
If the saved selection is unreadable, the pane reports the failure, preserves
the record, and keeps tab and Make choices for the current launch. Look and Pane
depend on the current session. The Work pane mounts
outside Simple, and its View command is enabled only in Advanced. Its **Pane**
tab shows the pane the agent opened in this conversation (`ConversationPaneView`):
a live face drawn again as the user moves its controls and, while it is on
screen, as its reads change; **Send**, **Keep** and **Close** sit beneath it.
In HUD mode, the previous conversation's pane is hidden while a switch waits
for confirmation. An accepted switch shows the selected conversation's pane
if available, or closes the pane. A refused switch keeps the previous pane.
Detached chat windows are restored independently of the conversation's pin.

| Mac shortcut | Action |
| --- | --- |
| ⌘, | Settings |
| ⌘N | Start a new conversation with **File → New chat** |
| ⌘↩ | Send a message |
| ⌘I | Add attachment |
| ⌘⇧M | Toggle voice input |
| ⌘L | Focus the composer |
| ⌘F | Find in the conversation |
| ⌘G / ⌘⇧G | Find Next / Find Previous |
| ⌘0 | Show or hide the sidebar |
| ⌘⌥0 | Show or hide the Work pane in Advanced |
| ⌥Space by default | Show or hide Shotgun |
| ⌘⇧J by default | Tap to open NativeAgent. Hold for voice input, then release. |
| ⌃⌥⌘W by default | What is this? Ask in the selected conversation about whatever is under the pointer in another app, with a picture of that spot. |

`ChatFocusedCommands` binds the Chat menu to the focused composer and
transcript. Use **View** for the sidebar and Work pane.

## iPhone and iPad

`ContentView` draws **Chat**, **Table**, the agent's named tab, and
**Control**. **Control → Advanced** opens additional Mac pages when made
available by the active layout and the paired Mac. For setup and connection
repair, see [Mobile companion](mobile_companion.md).
