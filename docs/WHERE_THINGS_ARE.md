# Where things are in NativeAgent

Where each page and control is on the Mac and the phone. `ShellSurface` and `SidebarItem` own the
names and grouping, `SurfaceLayout` the layout, and the tabs shown follow it.

## The Mac window

| Place | What opens there |
| --- | --- |
| **Chat** | Transcript and composer |
| **Table** in Simple, **Desk** in Advanced | Desk, Today, Inbox, and Helpers |
| **The agent's name** | Memories, Personality, Capabilities, and the agent's published pages |
| **Control** | Trust, Providers, Connectors, and Settings |
| **Diagnostics** | Diagnostics, Cognition, and Chat turn details |

Simple and Advanced are one window (`ShellWindow`) and differ only in the side column. A place with
more than one page shows them as tabs. **Agent** view shows the agent's own Home and rooms, to read
only. **HUD** has no window: the places are on the bar. [Settings](SETTINGS.md) ·
[User and agent guide](USER_GUIDE.md)

The main window can shrink to 820 × 560 points. The conversations column gives chat and Work
room as the window narrows. In a short window, account setup scrolls above its buttons, and
page sheets fit the window that opened them. The Table tools stack and then show icons as
space narrows. Select a card to see its actions inside the board.

Opening or restoring a window fits it to the usable part of the display, clear of the menu bar
and Dock. The main window, detached chats, the separate Table and HUD panes adjust when a
display goes away.

In the brain menu in the macOS menu bar, **Ask** brings up the chat over whatever is on screen.
Under it stands what waits on the user: how many, or that it could not be read; pressing it opens
the one matter, or the list of several. Then **Open NativeAgent**, and **Maintenance**: refresh
status, run health checks, show the browser, restart the app. The last line is the current status.
The Dock icon's menu has the same **Ask** and the same waiting line. While activity capture is
recording, a second menu offers **Stop recording** and **Activity settings…**.

### Navigation shortcuts

The **Navigate** menu numbers the first nine built-in pages in the order of the Advanced side
column, and shows which number is which. Inbox appears once. Its number and ⌘⇧I open the same page.

| Mac shortcut | Action |
| --- | --- |
| ⌘K | Search everywhere, including from Desk. The HUD also lists pane commands. The palette shows the first twelve results and the full count. It finds messages from the third character, or the first letter in writing without spaces. Each match opens at that message. Archived matches open the exact saved line inside the palette and leave the active chat in place. If that line changed, search again. |
| ⌘1–⌘9 | Open a numbered page in Navigate |
| ⌘⇧A | Open Approvals |
| ⌘⇧I | Open Inbox |
| ⌘R | Refresh status |
| ⌘Q | Quit NativeAgent |
| ⌘⌥B | Open the Browser window |

Desk’s **Find item** starts the same search with only active Desk items. Choose **Search everywhere** to keep the words and widen the search.
While choosing a character, the input method keeps the arrows, Return and Escape. Otherwise Return opens the marked item. To act on it, press **Note** (⌃⌘N), **Put off…** (⌃⌘P) or **Close** (⌃⌘C) on its row.
Escape leaves search with the previous Desk selection in place.

### Chat

The Work pane, beside the conversation in Advanced, has **Steps**, **Screen**, **Make** and
**Sense**, and `WorkPaneState` owns what it shows. While the agent works, the page or item it is on
stands there under its own name and leaves when the work is done. Pressing the Make tab shows the
wall of everything the agent made. To see or forget why Work stays closed, open **Memories → What my
hands learned**. The last of those tabs, and the Make piece and version, come back at the next
launch; a saved choice that cannot be read is kept and the pane says so.

Its **Pane** tab shows the pane the agent opened in this conversation (`ConversationPaneView`): a
live face drawn again as the user moves its controls and, while it is on screen, as its reads
change; **Send**, **Keep** and **Close** sit beneath it. In HUD mode, the previous conversation's
pane is hidden while a switch waits for confirmation. An accepted switch shows the selected
conversation's pane if available, or closes the pane. A refused switch keeps the previous pane.
Detached chat windows are restored independently of the conversation's pin.

| Mac shortcut | Action |
| --- | --- |
| ⌘, | Settings |
| ⌘N | Start a new conversation with **File → New chat** |
| ⌘↩ | Send a message |
| ⌘. | Stop the turn on screen |
| ⌘I | Add attachment |
| ⌘⇧M | Toggle voice input. The first words replace the selection or go at the caret. |
| ⌘L | Focus the composer |
| ⌘F | Find in the conversation; it goes to the newest place, and Esc closes it and leaves you there |
| ⌘G / ⌘⇧G | Find Next (older) / Find Previous (newer); in the find line, ↩ / ⇧↩ |
| ⌘E | Use the selection for Find |
| ⌘⇧\ | See the conversation from above, in its sittings; pinching out on it does the same. ↑ / ↓ go between them, ↩ opens one, and the key again or Esc goes back to the line you were reading |
| ⌘+ / ⌘− | **View → Bigger** / **Smaller**: the size of the conversation's words; **View → Actual size** goes back |
| ⌘0 | Show or hide the sidebar |
| ⌘⌥0 | Show or hide the Work pane in Advanced |
| ⌥Space by default | Show or hide Shotgun |
| ⌘⇧J by default | Tap to open NativeAgent. Hold for voice input, then release. |
| ⌃⌥⌘W by default | What is this? Brings up the chat holding the words selected in the app under the pointer, or what is there with a picture of that spot. In an empty field the question comes selected. Return asks it. Type to replace it, or dictate in the HUD. |
| **Services → Ask NativeAgent** in any app | Brings up the chat holding the selected words, or the selected picture or Finder files in its tray. |



With VoiceOver on, each message says who it is from as reading reaches it, and the rotor goes by
**Headings**, **Messages**, **Your messages** and **Waiting on you**. When an answer is whole,
VoiceOver announces its arrival once, naming the conversation if it is out of view. That announcement,
a new request and a notice wait their turn behind the current reading. The caret stays where the user
is writing. **Chat → Go to New Answer**
and **A new answer** on the HUD take VoiceOver to the first line of that reply, or to the first
readable attachment when the answer has no prose. Entering one answer leaves the next one waiting.
The transcript's VoiceOver actions offer **Read reply aloud** for saved replies with words in view,
numbered from top to bottom when several are visible, and **Stop reading** for the one playing.

## iPhone and iPad

The conversation is the whole screen. For the drawer, swipe right or tap the top left key.
With a right-to-left device language, swipe left or tap the top right key. The drawer holds
**Table** with Today and the Inbox, **Recent things**, **Conversations**, and the agent with
**Settings**. Search is at its foot. What waits on you sits above the composer. On an iPad the
drawer stays open when there’s room beside the conversation.

With a keyboard, ⌘K and ⌘F both search the drawer. ⌘1 through ⌘5 open the conversation,
Table, Memories, Trust and Diagnostics. ⌘N starts a chat, ⌘L focuses the composer, ⌘I attaches
a file, ⌘. stops, ⌘R refreshes and ⌘, opens Settings. For setup and connection repair, see [Mobile companion](mobile_companion.md).

Tap **Chat actions** (•••) for **Copy last reply**. With **Speak chat replies** on, the same menu
offers **Read last reply aloud** or **Stop reading**. To find or copy words in a text file,
open the file from the message, search results or **Recent things**.
