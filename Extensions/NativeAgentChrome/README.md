# NativeAgent Chrome surface

The agent's own tabs in the user's Chrome: what the extension reads there, what it presses, and what stays the user's.
This page holds the laws; the actions, payloads, receipts and events on the wire are in
[protocol/PROTOCOL.md](protocol/PROTOCOL.md), and the native-messaging registration in
[native-host/README.md](native-host/README.md).

## Whose tab it is

The Chrome `NativeAgent` tab group is the agent's workspace. Every other tab is the user's, and every read or act checks
the group in Chrome first.

- **A group is the agent's by the extension's own record** of making or adopting it (local storage), never by its title.
  The first start without a record adopts the titled groups once. Chrome gives groups new ids when it restarts, so groups
  it restores then are the user's.
- **The user takes a tab by touching it.** Selecting it, trusted pointer, keyboard, wheel or touch input, or an
  address-bar navigation ungroups it at once and stops what was pending there. A refusal is `tab_not_owned` and names why
  (`tab_active`, `outside_group`, `group_changed`, `tab_missing`). `chrome.status` keeps the last eight released tabs of
  this app run as evidence; only group membership decides.
- **Nothing closes a tab but** an explicit close of the agent's own, or the end of the request that was making one: a tab
  that never got its address, or one `web.read` opened and will not read now, unless the user has touched it.
- **New tabs are inactive.** No existing tab or focus moves. A new window is made only after a successful, empty inventory
  of normal windows.

Each conversation has one current tab, kept by `ChromeConversationTabs`. A navigation or an act makes its tab current; a
read, look, wait, scroll, media call or preview never does, and says so when its tab is another. `chrome.navigate` reuses
the current tab; with `new_tab:true` it opens another. An explicit lost tab refuses without creating one, and a
disconnected channel forgets no tab. An unexpected disconnect prompts one immediate reconnect. An unsent request waits
for attach and rechecks the same tab, group and user sequence. Once writing starts it never repeats.

Chrome's tab strip locks while a tab drag is unfinished in any window: `tab_strip_locked`. Repeating the call does not
clear it; finishing the drag or restarting Chrome does.

## When a page has arrived

A document arrives through the first of two facts (`page-load.js`): readable prose in its main, feed or article regions,
or Chrome reporting it loaded. Only the reader’s own signal or reply for the current owned document establishes
reader readiness. The reader signals again when Chrome restores the document from history.

- Prose is three blocks of at least 30 characters, or, once the document is complete, one block or a content control.
  Headings, navigation, page chrome and control labels do not count, and a visible progress bar in the content keeps the
  page busy. Arrival means content is present, never that a feed has finished.
- The reader checks a new history or fragment occurrence as soon as it is observed. While content is pending,
  document events and mutations wake the reader. Only passive change notices are gathered over 250 ms.
- A route with no new prose can arrive as `same_document_route` when the document is ready and shows no loading indicator.
  The content may still be the old one.
- Navigation follows redirects to arrival. A read without a named document, address or cursor follows a pending navigation
  through commit, including after a press. If it ends without committing, the standing page carries Chrome’s reason.
  No clock decides arrival. Repeated replacement can end a read with `page_changed`.
- `still_arriving` gives the reader’s missing content, separate from `rendering.loaded`. Removal, takeover, another
  navigation request, Stop, disconnect or a blocked reader ends the wait.

The watch is armed before the navigation is sent. `timings` in the receipt measure stages and decide nothing. Chrome
throttles hidden tabs ([its policy](https://developer.chrome.com/blog/background_tabs)), so a site's own late rendering can
stay late.

Navigation takes HTTP(S), `chrome://`, `about:`, `file://` and `view-source:`. Other schemes and browser commands such as
`chrome://crash` refuse before any tab is made or moved.

## Reading

The reader (`page-agent.js` and the files beside it) is an isolated content script that exists only in the agent's tabs,
from the moment a tab becomes the agent's until that ends. The extension never runs code in a page's own JavaScript
world.

- **One walk, one answer.** Whether an element is visible, protected, covering or page chrome is settled once per read, and
  everything else is a pass over those answers. A walk takes at most 50,000 elements (`walk_limit`) in slices of 40 ms, so
  the tab stays alive. A page that moved meanwhile is said to have (`reading.pageMoved`) and is not read again.
- **It never scrolls.** It starts at the viewport and goes outward, through open and closed shadow roots and frames.
  Columns are read one at a time, most prose first. Navigation follows content, each bar, menu and list together.
  Dialogs and fixed covers come last, labelled `overlay`. Layout and landmarks determine order.
- **Limits are pages, not gaps.** `has_more` and `next` carry the exact place to go on, following an element that moved.
  Parts that could not be read are named in `summary.gaps` and make the answer `partial`. A window with nothing readable is
  `empty_window` and proves nothing about the page.
- **`find`** starts at the first matching element anywhere on the page, content first, without scrolling.
- **`main_content`** is the page's declared main regions, else its articles, else the body, without navigation; `page`
  includes it.
- **A cover** is a dialog, or a fixed element with page content under it that takes at least 15% of the viewport, a
  half-width bar of 24 px or a half-height rail of 80 px. It changes the order of reading and explains refused rows; nothing
  is dismissed.
- **Protected text never leaves the page**, in text, receipts, choices or pictures: password, card and one-time code
  fields, by the rule in `page-agent+fields.js`. A field seen protected once stays so while its document stands.
- **After a scroll** a row is left out only when that same element was already read with the same words.
- **A watched tab** follows [the agent’s work](../../docs/SENSES.md#live-news-and-provenance). Covers and page load
  alone bring no news.

Pictures (`chrome.look`, and what `chrome.snapshot` returns for a PDF, an image or a page that allows no reader) are the
tab as Chrome renders it, without activating, focusing or scrolling it. Protected fields and frames that cannot be asked
are painted out, or the picture is `picture_withheld`. A hidden tab Chrome will not paint is `tab_not_painted`. The kind of
document is decided from its content type before the picture is taken, never from its address or a failed read. A PDF's
text is not in its picture; the extension has no permission for `file:`, so a local file is a picture only, and the note
names `files.read`. Chrome's internal pages give their address and title and no reading at all.

The user sees the agent's tab work in **Work → Screen** through the
[local preview](protocol/PROTOCOL.md#local-screen-preview), made after the answer has gone back, so no call waits for it.

## Acting

Click, fill, select or press a key by row or whole name, optionally with its role and nearby words.
The control must still match in the agent's tab and document, even after a redraw. HTML takes a DOM click,
SVG a bubbling event. Chrome sends trusted keys. A fill can use the field’s setter.

- **What a press sets off is known before it goes** where the posture asks
  ([a press on a page](../../docs/ONE_DOOR.md#a-press-on-a-page)); `onlyInside` keeps it to what the page's own structure
  shows stays inside.
- **A form is held from its first field to its send** (`page.form.hold`). The page is read again only when its structure
  changed, and everything asked is read back right before the send; a field that did not keep its value stops the rest.
- **Text says what the field kept:** exactly, reformatted, in part, changed by the page, never sent, or a field that is
  gone. A count of sent characters is no proof of kept text.
- No unique match means no press. A refusal names nearby choices where available. A refused or unconfirmed
  press, including a submit, never repeats automatically.
- Password and one-time code fields are never typed into or pressed in, and a file input can only be cleared: the user
  chooses the file.
- Chrome shows its debugging bar while a session is attached. Navigation, reads, waits and scrolls keep one for 60 idle
  seconds. If the user cancels the bar, nothing holds one again until the extension restarts.

## A page only the user can answer

A page whose own words are few and whose controls ask for a sign-in, a one-time code, a check that the visitor is a person
or consent carries `access: {kind, site, name}` (`page-agent+access.js`). The app reports it `blocked`, never as the page
that was asked for.

`chrome.hand_over` gives such a tab to the user, puts up one card and lets the errand wait on that card on the Desk.
`background+walls.js` keeps, across restarts, the address the errand needs and every tab left for it, and reads nothing but
those tabs' addresses. The page is past when one of them reaches the needed origin and path with every query part and
fragment the address itself has, when the last of them is closed, or when the user dismisses the card. When a tab is let go
the workspace forgets its title, address and views.

## `web.read` through Chrome

On a Mac with no Chrome a thin URL read stays partial with the HTTP evidence and `used_browser:false`.
If Chrome stays disconnected the read stays partial with the HTTP evidence and Chrome's Reconnect card.
With a connection a successful URL fetch that is thin or gated on JavaScript opens the page in a background tab of the read's own, through
the same gates, and says `used_browser:true`. With several questions, the HTTP passages stay together and `browser_read`
holds the separate rendered page or blocker. With one question, the read that holds the words supplies the text.
Otherwise the longer source text wins. Chrome counts source rows alone. When Chrome supplies the text, the read
gives the text, title, URL and continuation at the top level. `page` holds the remaining snapshot evidence and
`http_read` holds the HTTP evidence. Searching an HTTP receipt by `source_id` never opens a tab.
Only a live action view includes the control guide. `not_covered` says what
was not read and `next` is the exact call that goes on. A read with nothing further to give closes its tab unless something
was done in it; any other names it as `tab_left_open`. An HTTP failure never selects Chrome.

## `web.search` through Chrome

Without a configured search service, the extension reads the user's search engine in a background tab.
On a Mac with no Chrome, the agent gets `no_search_route` and a separate Mac window read to try. The built-in reader
follows the continuations of that results document with the same tab and user sequence, then closes the tab if still
held. Paging uses captured rows and links, with each destination once. A page can answer in words alone. An access wall
is blocked. A window with no words, lost coverage, movement or a takeover makes the read incomplete.

## `chrome.history`

Answered by the bundled part `native-chrome-history` from a private read-only copy of the Default profile's `History` file,
with or without the extension, which has no `history` permission. Missing history reads as `status: "absent"`; no other
profile is tried.

## Source

From the repository root, `script/show readFrame` follows a capture on both sides of the message.
The worker's `dispatch` sends a read through `readStructuredSnapshot` to the document reader.
`publishedRows` gives the frame's structural paths their shared prefix before `ChromeControlChannel` receives
the page on the Mac. `ChromePageText.project` supplies both the visible rows and their action references.

`src/page-reader.json` orders the injected factories and document entry point. Both code digests cover that list,
its files and the worker's static imports. Screen preview loads just the field protections.

## Loading and reloading

NativeAgent registers the native host and copies the extension to a folder the user loads in Chrome as an unpacked
extension. A change to these sources raises the manifest version, which makes Chrome take it by itself; a change under the
same version takes effect only through `chrome.reload_extension`.

A reload navigates no page. Listener repair keeps its deadline. The extension stores the ID, attempts and 30-second
bound locally and reloads once more after 10 seconds without contact. `chrome.status.extension_code_matches_folder` compares digests of the running
code and the folder: equal is true, different false, either one missing null. A reload is confirmed only by a tab-ready
connection whose code matches the folder and whose version is the shipped one; one that was waiting when the app restarted
settles as `unconfirmed`. Failures to listen, or to remove the native host, stay in `chrome.status` as
`app_listener_error`.
