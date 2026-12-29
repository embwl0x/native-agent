# Chrome control protocol v1

The wire between the extension and the app. The laws behind it (whose tab it is, when a page has arrived, how it is read)
are in the [Chrome surface](../README.md).

Native messaging host: `com.nativeagent.chrome`. Messages are JSON objects with `version: 1`, `type` and a bounded, stable
request `id`. A request supplies `action` and `payload`; its response repeats `id` and `action`, supplies `ok`, and holds
either `result` or `{code, message, details?}` in `error`. Events supply `event`, `occurredAt` and `payload`.

## Actions

`expectedUserSequence` guards every action against the user's own use of the tab. The `reads.document` capability
means navigation and reading end on document evidence or cancellation. Until reload, 0.4.88 still requires
`deadlineAtMs` (Unix milliseconds) and applies its own stage limits.

| Action | Payload | Behavior |
| --- | --- | --- |
| `attach` | Optional `clientName`, `clientVersion`, `confirmAttach` | Returns `connected: true`, host, protocol and extension identity, `capabilities` (every action, plus `receipts.observed`, `forms.held`, `presses.inside_only`, `reads.document` and `attach.accepted`), optional `returningFrom`, `lastExtensionError`, and `tabs` with `tabId`, `windowId`, `groupId`, `title`, `url`, `userSequence`. An extension missing any of the first three capabilities still reads, and the app refuses every act on a page with `extension_upgrade`. Puts the reader back into grouped tabs without waiting for it. |
| `extension.reload` | `reloadId` | Acknowledges with `beforeVersion`, lets accepted requests finish, then reloads; new ones refuse `extension_reloading`. The next attach reports `reloadEvidence: {reloadId, attempts, runningVersion}`. |
| `navigate` | Either `url` or `search` (words, up to 2,048 characters); optional `tabId`, `newTab`, `forRead`, `expectedUserSequence` | Uses the exact owned tab, or makes an inactive grouped one when `tabId` is omitted. `newTab:true` needs a destination and takes no `tabId`; `back` and `forward` need an owned tab and reach the exact neighboring history entry. `search` opens the user's own search engine through `chrome.search`. `forRead` says the tab exists only to be read, so it is closed if it never arrives. Returns at arrival. A blocked reader after commit is named in `missing`. Loss of the document after dispatch leaves the outcome unknown. |
| `tab.close` | `tabId`; optional `expectedUserSequence` | Closes an owned tab. |
| `tab.hand_over` | `tabId`, `wallId`, `url` (the address the errand needs); optional `expectedUserSequence` | Gives the tab to the user (reason `handed_over`) and keeps it under `wallId` until that is past; another tab under the same `wallId` joins it. A tab that shows no http(s) page is `not_a_wall`. |
| `page.snapshot.read` | `tabId`; optional `expectedUserSequence`, `readCursor`, `maxNodes`, `maxTextChars`, `scope`, `find`; private `expectedDocumentId`, `expectedURL`, `navigationStartedAtMs` | Without a document, URL or cursor, follows pending navigation. A noncommit leaves `reading.navigationEnded` on the standing page. Named documents and URLs stay exact. `reading.arrival` is `{by, missing}` and `timings` holds `arrivalMs`, `readerMs` and `readMs`. A PDF or image returns a picture with `reading: {mode: "picture", domAccessible: false, reason}`; an internal page returns `mode: "none"`. |
| `page.look` | `tabId`; optional `expectedUserSequence` | Returns `tabId`, `url`, `title`, `userSequence`, `width`, `height`, `format: "jpeg"` and base64 `data`, [covered](#pictures-of-a-page). |
| `page.preview` | `tabId`, `maxWidth` (1–4,096); optional `expectedUserSequence` | A private [Screen preview](#local-screen-preview): tab identity plus `state: frame\|background\|unavailable`, with the picture or a `reason`. |
| `page.form.hold` | `tabId`, `expectedUserSequence`, `frameId`, `documentId`, `holdId`, `fields: [{id, element, label, act, value \| checked \| choices}]`; optional `submit` with `act: "click"` | [Holds a form](#a-held-form). Changes nothing on the page. |
| `page.form.release` | `tabId`, `expectedUserSequence`, `holdId` | Lets that hold go. Releasing one that is gone is no error. |
| `page.element.click` | `tabId`, `expectedUserSequence`, `snapshotId`, `nodeId`; optional `button`, `onlyInside` | Clicks the control the read identified. |
| `page.element.double_click` | The same identity; optional `onlyInside` | One double click, with the target and dialogs checked before each click. |
| `page.element.fill` | The same identity plus `value` | Replaces the text, by trusted input or a cancellable atomic setter. A file input can only be cleared. A missing `value` is refused; an empty string clears. |
| `page.element.type` | The same identity plus `text`; optional `delayMs` | Sequential text controls only: puts the caret at the end, inserts and reads back. |
| `page.element.select` | The same identity plus `values` | Chooses native options by value, label or `label=value`. |
| `page.element.keypress` | The same identity plus `key`; optional `onlyInside` | One real key down and up. |
| `page.element.set_checked` | The same identity plus `checked` | Activates the control once if its state differs, then reads it. |
| `page.element.drag` | Same identity plus `targetNodeId` | One frame and snapshot. Both endpoints carry their form when present. |
| `page.wait` | `tabId`, `expectedUserSequence`, `condition`; optional `timeoutMs`, `settleMs`, `text`, `snapshot` | [One wait](#waits), and with `snapshot` the page that ended it. |
| `page.scroll` | `tabId`, `expectedUserSequence`, `deltaX`, `deltaY`; optional `snapshotId`, `targetNodeId` | Scrolls the page or an observed element and returns a `viewportObservationId` for the read after it. |
| `page.media` | `tabId`, `expectedUserSequence`, `operation: play\|pause\|seek`; seek needs `seconds` | Controls the first eligible audio or video of the main frame. Play needs the clock to advance and seek a `seeked` event within 0.1 s of the asked place, each within 5 s; pause answers on the player's own event. |
| `action.cancel` | `{requestId}` | A transport event that stops one request in flight and keeps the group's ownership. |

`chrome.history` is an app action outside this protocol ([README](../README.md#chromehistory)).

Chrome's "Tabs cannot be edited right now (user may be dragging a tab)" becomes `tab_strip_locked`; every other error keeps
its own code, or `internal_error` with its message. An ownership refusal is `tab_not_owned` with its cause in
`error.details.reason`.

## Reading a page

Defaults belong here: `maxNodes` 400 (1 to 2,000), `maxTextChars` 32,000 (1 to 200,000), within 1,000,000 UTF-8 bytes a
snapshot. Callers that omit a limit get these. An omitted `scope` uses the tab's saved one, else `page`; the other is
`main_content`.

- **A snapshot** holds `tabId`, `userSequence`, `capturedAt`, address, title, language, viewport, summary, nodes and frames.
  Snapshot and node ids are proofs for an act, never selectors. A node's `elementIdentity` is stable for that element while
  its document stands. Embedded nodes carry `frameOrigin`. A control can carry `near` and an opaque, document-local
  `accountContext` for comparing reads. Account evidence itself stays in the reader.
- **A cursor** (`readCursor`, from `readMore` or a node's `more`) carries `tabId`, top `documentId`, `readLayer` (`content` or
  `overlay`), `url`, `frameURL`, `frameId`, `frameDocumentId` and optionally `position` (`scrollX`, `scrollY`, `distance`, `y`, `x`,
  `ordinal`, `flow`). The optional `textOffset` and `optionOffset` sit beside `position`. A position without its layout
  order or an offset without a position is `invalid_payload`. An `anchor: {identity, key}` follows an unchanged element
  that moved. A replaced top document, changed address or changed scroll offset starts again from the current view
  and reports movement. A cursor describes reading and never authorizes an act. A viewport alone names the whole view.
- **`find`** is text of up to 2,048 characters and excludes `readCursor`. `reading.find` says the text, whether it was
  matched and whether the walk was limited; an unmatched search goes on in the next cursor, across frames.
- **Gaps** in `summary.gaps` name a frame, address, code and message. A frame whose embedding element cannot be found is
  `frame_overlay_unavailable`, never taken as uncovered. Malformed gap evidence makes a readable window `partial` with
  unknown coverage.
- **Frames.** Each read covers up to 64 frames including gaps. All frames’ content is read before any overlay, and overlays spend only what content left. A frame that could
  not be read is not asked twice. A committed subframe invalidates only its own routes; only a new top document fences the
  whole read. An embedded page finds its embedding element through a nonce-bound message between the two windows, never by
  address.
- **A split** keeps a prose fragment with every link proof it names. Names, text, options and proofs spend one
  `maxTextChars` allowance across frames and layers. An identity-only read spends none. If the remaining allowance
  cannot fit the first group, `readMore` names its frame and layer. A group too large for a fresh window gives
  `read_budget_too_small`. The encoded byte limit applies separately.
- **A refused row** keeps its observed cause: `modal_target_required`, `node_not_visible`, `node_disabled`,
  `node_not_actionable`. `no_such_row` means only that this read did not show it.
- Click, fill, select and keypress resolve the read’s control live. Optional `byName` requires one role/name match,
  narrowed by `near` (up to 240 surrounding characters). A redraw must preserve address, account evidence, dialogs,
  nearby words, row, state and form. `exact`, submitters, form actions, `data-method` and `data-confirm` pin the
  original target and marked control, including links.
  Submits check even hidden and associated values.
  Only verified edits advance them. Refusals keep [choices](../../../docs/ONE_DOOR.md#a-press-on-a-page) or the cause.

Navigation `timings` are `startedAtMs` and, relative to it, `dispatchedMs`, `committedMs`, `contentPresentMs`,
`documentLoadedMs` and `readReturnedMs`. A stage not observed is null.

The top document supplies `reading.arrival` with its rows. A visible loading indicator in the content gives `missing` even
after load. A same-document route waits for the reader to see that occurrence without a loading indicator.
`status`, `verified` and `rendering.loaded` say whether Chrome finished loading, apart from arrival. An HTTP(S) document
known by its PDF or image type arrives as `non_dom_committed`.

## Waits

`page.wait` takes `navigation_settled`, `text` with the words to appear in any readable frame, or `element_state` with a node
and a `state`: `visible`, `hidden`, `enabled`, `disabled`, `changed` or `settled`. `timeoutMs` defaults to 5 seconds and
reaches 10; `settleMs` is the quiet interval (none by default, 500 for `settled`). Waits wake on the page's own changes and
read once more at the bound; nothing polls.

With `snapshot` (the fields of `page.snapshot.read`) the answer carries `page`, read once as the wait ended, or its error.
What the wait saw counts only if that page still shows it; otherwise it is `not_settled`, with `ended` `gone_from_page` or
`page_not_read`.

An element wait holds one element: `ended` is `state_reached`, `deadline`, `gone`, `replaced`, `became_another` (its tag,
role, input type or address changed) or `document_replaced`. `gone` satisfies `hidden` and nothing else, and a wait never
moves to another element by itself. A changed label is the same control: the answer carries `nameBefore` and `nameNow`.

## Acts

A mutation receipt holds `id`, `action`, `tabId`, `userSequence`, snapshot and node identity, `outcome`, `verification`,
`retry`, `startedAt` and `completedAt`. `outcome` is `succeeded`, `refused`, `partially_completed`, `value_mismatch` or
`outcome_unknown`; a node wait can also end `timed_out` or `target_changed`. Only `succeeded` lets a batch of fields go on. A
lost reply is never replayed; an act no reader was there to receive is `refused`.

**`onlyInside: true`** on a click, double click or key press sends it only when the page's own structure shows that nothing
leaves the page: a plain http(s) link with no request method on it, a link to a place that is there, a field, choice,
checkbox or tab, a control that says it unfolds something, the button or Enter of a form that only searches (its method is
get, it holds no password or file and it says so), a key that moves, a character typed into a field. Everything else is
`refused` with `effect_not_shown` before anything is sent. No words of any language are read.

**What a click or key did** is checked against the same connected control and already open dialogs at dispatch: `state_changed` (with
`targetChange`), `dialog_opened`, `target_gone` or `none_seen`. The worker, watching from before the act, adds
`destination_reached`, `other_destination`, `navigated`, `redirected`, `form_sent`, `navigation_started` or `tab_opened`. Only
`state_changed`, `dialog_opened`, `form_sent`, `tab_opened` and `destination_reached` are `verified`; the rest are `page_acknowledged`. A
link's `destination` is left out past 2,048 characters, since a cut address proves nothing. A tab the page opened is named in
`opened` and never becomes the agent's; a link that opens in another tab answers `opens_another_tab` with `openIn`, and the
app opens that address as the agent's own. The first snapshot after an act carries `followed`, the same verdict for later changes in that frame and document under the same custody.

**Checkable controls** whose state does not come out as asked are `refused` with the state seen; a changed identity or an
unreadable state is `outcome_unknown`. HTML controls take one native click, SVG controls one bubbling click event. Losing
admission after a click is `outcome_unknown`.

### A held form

The read records the element and its identity, its form and destination, and its section.
`page.form.hold` checks those facts and current availability. It resolves requested choices at the hold, or at the
field's act if a preceding choice first has to make the option available. Each answer gives the control name and
whether it is already `satisfied`, or an `issue`. Any issue prevents the hold. Fields of two forms give `forms_mixed`.

`page.element.*` then take the `holdId` as `snapshotId` and the control's `id` as `nodeId`. The facts are compared at each act
and, for every field, right before the send: `node_stale`, `node_identity_changed`, `form_changed`, `section_changed`,
`option_changed` and `node_disabled` refuse before anything is sent. A field's receipt carries `form`: `next`, `changed` and
`appeared`. A click or key through a hold reads the whole requested state back in the task that sends it; a difference is
`requested_state_differs` and names the fields. Other changed submission values give `form_changed`. Nothing goes.
User input, a new document, a new hold and the end of ownership or connection end a hold.

**A choice is one option.** Words match a value, a label or `label=value` exactly, then without case and spacing. Several
enabled fits are `option_ambiguous`, a disabled one `option_disabled`, and a partial one is only named in
`option_not_found`. A standalone selection must match an actual option in the returned slice, except when the
list is withheld. Across redraws, order, full values, labels, groups, disabled and selected states must match.
Held forms track the options themselves for `form.changed`. Oversized `chosen`, `values` and `labels` echoes can be absent.

### Text and keys

- Text is `Input.insertText`, keys are `Input.dispatchKeyEvent` down and up, with no separate `char`; Enter carries `"\r"`.
  Everything that waits (custody, the debugger session, focus) is done first; then the current document is compared with the
  admitted one and the event sent with nothing awaited between. A sent key down always gets its key up, never into a
  replaced document. Input has 20 seconds.
- macOS editing keys use [Playwright's macEditingCommands table](https://github.com/microsoft/playwright/blob/main/packages/playwright-core/src/server/macEditingCommands.ts)
  and Chromium's [Paste and Match Style](https://chromium.googlesource.com/chromium/src/+/main/chrome/browser/ui/cocoa/accelerators_cocoa.mm),
  looked up by exact modifiers and physical key; a missing entry sends no command. `insert*` selectors are left out, as in
  Playwright. The page agent has no keyboard defaults.
- The sender arms one expected key on the focused host before it goes, so the page knows it from the user's; any other
  trusted input yields the tab.
- Before each piece the page checks that the host, its form, the caret and the text so far are as admitted; otherwise
  `caret_moved`, `field_text_changed` or `form_changed` stops the rest.
- Atomic controls (date, time, color, range, file) get one cancellable `beforeinput` without the value, then the native
  setter, `input` and `change`. A veto is `refused` with `vetoed: true`, and `alreadyHeld` says whether the field held it
  already.
- `landed` says what the field kept: `landed`, `reformatted`, `kept_in_part`, `changed_by_page`, `not_landed`, `not_sent`,
  `gone`, `no_value_change`, `unreadable` or `unknown`; a key that left the page is `page_left`. `kept_in_part` and
  `changed_by_page` are `value_mismatch`. Only a control's own kind may write text differently: line breaks in a one-line
  field, spaces around a web address, case in an email or color, punctuation in a date, grouping in a number, spacing in a
  phone, card or postal code.
- `valueBefore` and `valueAfter` hold up to 2,000 characters each. `characterCount`, `nextUTF16Offset` and `sent` count what
  was dispatched, never what was kept.
- Protected fields say `valueWithheld: true`, or `optionsWithheld: true` for a list; a key is named only when the page read back
  a field that is not protected, else `keyWithheld: true`. An act on a password or one-time code field is `protected_field`.
- `cleanupError: {code: "debugger_release_failed", message}` stands beside the effect it follows and never replaces it.

## Pictures of a page

Every picture of a tab, for the agent or for Screen, is covered in the extension before it leaves it (`screen-preview.js`).
It is the visible viewport, at most 2,048 device pixels on the long side, JPEG, at most 8 MiB (`picture_too_large`); empty
data is `tab_not_painted`.

Before and after the capture every frame is asked where its protected fields are. The page's own are painted out, opaque,
two pixels outward. What stands in an embedded frame cannot be placed from outside it, so when a frame shows a protected
field, or gives no answer, all embedded surfaces are painted out whole. If the two answers differ, or the page itself gives
none, the picture is refused as `picture_withheld`, and the page can still be read as text. A PDF or an image has no fields.
No page is changed for this.

## Local Screen preview

After a Chrome call has given its answer back, the app publishes one `MacScreenPreviewUpdate` through `turn.screenPreview`,
stamped with the time the call ended; an older one never replaces a newer. Inventory, status, setup, reload, history, dry
runs and refusals before a tab call publish none.

- **What it shows:** a returned picture, smaller; else the served, already redacted text, at most 1,920 characters and 24
  lines; else one `page.preview` capture, when the tab is visible and Chrome allows it, or when the tab's debugger session is
  already held. No capture attaches a debugger, moves focus or repeats one the call made. A preview is at most 960 pixels
  wide.
- **The caption** names the activity, site and title, redacted, never typed text or an address's query, and claims no
  success. A close clears the picture and says the tab is closed, or that it is not confirmed.
- **It is never part of the call.** The app waits at most 2 seconds; a failure, a late reply or a picture that cannot be
  drawn becomes an honest caption, and the call's result stands. Previews stay in memory: never saved, sent to the phone or
  given to a model.

`chrome.tabs.captureVisibleTab` needs `<all_urls>` or a user-granted `activeTab`, which this extension does not hold, so a
visible tab is normally `unavailable`.

## Events

| Event | Says |
|---|---|
| `attach.accepted` | When requested by `confirmAttach`, sends `returnId` and watched `pages` with tab, sequence and whole view limits. The first passive capture keeps this view across explicit reads. |
| `page.changed` | `tabId`, `userSequence`, `changeGeneration`, `changedFrameId` and an actionable `snapshot`. Newer notices supersede captures in flight. Passive capture takes at most a twentieth of the page’s time. After restoration it follows the latest whole view, never a `find` or a further page. |
| `page.change_unavailable` | The tab, its sequence and the error. |
| `page.invalidated` | `tabId`, at a navigation's dispatch, a top document's commit and the end of ownership. The app drops its snapshot and lets no pending reply bring it back. |
| `page.frame_invalidated` | `tabId`, `frameId`: the app drops its cached whole without fencing pending replies. |
| `active_tab.changed` | `{windowId, tabId, title, url, audible}` of the front tab of the focused window, or `null` when none can be seen. Incognito is not allowed. |
| `tabs.changed` | The agent's group as it stands. |
| `tab.yielded` | `tabId`, `userSequence`, `reason`, `url`. Ends snapshots, typing and waits there without closing the tab. A release by the user's act also posts `chrome.tab_taken`, with the host alone. |
| `tab.closed` | Confirms a close; the release before it is the one that counts. |
| `walls.changed` | `walls`, the ids of every page that still waits on the user, sent before each attach reply, before the reply to `tab.hand_over` and when one is past. The app settles every open card not in it. |
| `extension.reload_failed` | A reload that could not start. |

## Transport

An unsent tab request waits for attach and rechecks browser, tab, group and user sequence. No resend after writing starts.
An unconfirmed change has unknown outcome. Observe the page before acting again. On Stop the app lets a read go at once, without waiting for the
extension's cancellation, and a dispatched navigation goes with `outcome_unknown`; late replies publish nothing.

An accepted port lost unexpectedly dials once with its `returnId` as `returningFrom`. A stale return cannot
replace a live worker. Only another acceptance arms the next immediate dial. Chrome's existing alarm covers
an absent app. The relay waits for the app's listener on
socket-file events with no time limit, until it connects or Chrome closes, and dials once more when the app relaunched
during the greeting.
