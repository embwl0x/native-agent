# Write a sense

Make a sense for a Mac app, a live Chrome site, or a foreign file format
(including binary) whose read captures material. Plain text uses files.read;
a web page is read with read_page (app web.read). Visible browser text and
folder listings are not sense.make material; folder watches are not its
corners. Read with mac.look, chrome.snapshot or files.read first. Without
place, sense.make uses the most recent read in this conversation; an explicit
place selects that captured read. show:"material" reveals it without rereading.

Write one JavaScript entry. The helper supplies frozen `NativeKit`, `SenseZip`, `SenseXml`
(also spelled `SenseXML`), `SenseDocuments`, `SenseIWork` and `SenseRTF`. The short
format readers under `builtin/` use these directly. Their state belongs to this sense's realm.

Define read(request). Read real material with sense.source.read(address?).
For app scripting reads, declare bundle ids with sense.make's apps list.
Use sense.apps.read({bundle_id, dictionary:true}) for the scripting dictionary,
or {bundle_id,event_class,event_id,parameters} for a read-only Apple Event.
Only standard core getd/cnte/doex events classify as reads. Parameters use
four-character keys and plain JSON, lists, {type}, {enum}, {ordinal}, {record},
or {object:{want,form,seld,from}} descriptors. Absolute ordinals use
{ordinal:<selector>}, where selector is "all ", "firs", "last", "midd" or
"any " (four characters, including spaces), with form:"indx";
{enum:"all "} is not an ordinal.
Reads never prompt for Automation;
permission cards use target applescript:<bundle_id> and require the owner's tap.
File material has kind, path, bytes and data (Uint8Array). Accessibility
material has kind and tree. A read publishes one page with sense.publish:
address, title, text, things, folded and optional more. If a read publishes
again, the last page is kept. Each thing has name, kind, address, optional
detail and verbs. The runtime supplies the corner.

NativeKit builds addresses and things and folds pages to 40,000 UTF-8 bytes
(NativePage.maximumTextBytes). Keep a document's identities in its addresses:
sheet ID, table UUID, cell A1; slide number and shape order; paragraph ID;
EPUB spine item ID. Normalize CR, CRLF, line separator and paragraph separator
as paragraph breaks. Object replacement characters are not readable text.
Read the returned more address to continue, or any thing address to focus.
File material includes its SHA-256 version. File more addresses retain that
version; a changed file requires reading from the start. Preserve the full cursor.
Use NativeKit.sourceAddress to recover the source file from those addresses.
Do not pass a synthetic cell or page cursor to the raw source provider.

Use readable roles from the format and ordinal text names in reading order;
archive identifiers belong in addresses, never labels. A NativeKit item with
`aggregate: true` keeps its content as detail while its descendants print it
once. An item with `addressedOnly: true` stays in things and prints only on a
direct read of its address. DOCX, RTF and RTFD use this for table rows and cells. PPTX
shapes own separate paragraph things. Numbers reports the populated data
extent and omits empty cells, rather than presenting the allocated grid as data.

Read and publish only. Offer a verb only when you can translate it to a real
door request. Define act(request) and call sense.act(existingActionID, address, args)
only during that request. Never act in read, watch or changed. Acts
return the door's actual receipt; an authored act return value cannot replace
it, and an act that makes no door request has no success receipt.
A sense made with sense.make is read on call: its `read` and `act` run, its
`watch` and `changed` never do, and `sense.source.watch()` is refused for it,
so do not subscribe in `read()`. A sense runs live only when its saved mode
is live, and sense.make never saves that.
In a live app or file sense, `watch()` must finish with a live subscription.
Call `sense.source.watch()` in `watch()` if `read()` has not already subscribed.
Use `changed(material)` to report changes with `sense.notify({address, summary})`.
A successful `changed()` callback adds no synthesized change news; only what it
notifies is announced. Absence, recovery and skipped links are still announced.
Keep notebook state small and nonsecret.
Before composing news, call `sense.redactText(text)` on each original source
fragment, including addresses, URLs, titles, summaries, navigation endpoints,
names, values and nested strings, before prefixes, whitespace folding,
clipping, percent encoding or JSON encoding. Apply it again to the final composed
news line and use the returned text. The shared Swift policy repeats decoding
and URL extraction to a fixpoint, applies the existing turn redactor to whole
text and query assignments (`name=value`), and redacts URL userinfo. Redacted
fragments return decoded; safe fragments retain their original spelling. Never
add a separate secret detector to a reader.

Throw on corrupt, unsupported or ambiguous material. Do not replace failures
with a guessed view. Mark stored formula values as cached; do not invent
cell coordinates, text order, canvas objects, or verbs from pixels. AX paths
are stable while the tree shape stays the same; say when an address relies
on one. Preserve source redaction. Keep extraction and expansion bounded.

## Live sites

Site material is `{kind:"page", snapshot}` from Agent's existing Chrome
tab. `snapshot.summary.text` is the independent text view. Preserve it;
derive things and verbs from `snapshot.nodes`, never from guessed controls.
`builtin/site.js` also reads captured fetched and visible documents. Only a live tab supplies a watch and actionable controls. Its readable addresses use
`site:<host><path>#<addressFragment>` from Chrome's captured nodes; preserve that
convention in grown site senses. `elementPath` and `elementIdentity` stay private
resolution proofs. Resolve focus and folded cursors against the current snapshot
of that same URL. `more` anchors a returned address and text offset, never a
snapshot ID or row number. If the place disappears or the URL changes, fail explicitly.

Only source actions authorize site verbs: `click` maps to `chrome.click`,
`fill` to `chrome.fill` with `{value}`, and `select` to `chrome.select` with
`{values}`. `open link` maps to `chrome.click` only on a real link with a URL
and the click action. These app IDs use the existing `browser.chrome_*`
actions under Trust. The runtime supplies the captured tab, snapshot,
user sequence and node proof; do not override them. Do not acquire a tab,
navigate to a supplied URL, open a tab, or reach desktop actions.

A site sense made with sense.make reads on call and follows no changes. Keeping one for a
host makes it that host's reader, and Chrome's own change news for that
host's tabs stops while it is on. A live site reader subscribes in `watch()` with
`sense.source.watch()`. DOM change events arrive in `changed(material)`;
compare its actual text and control state with the
read baseline, and notify its page address and actual text only for a
material change. Ignore snapshot IDs and capture times in this comparison;
use Chrome's stable element identities. Initial or identical snapshots are
not news. Never poll or act in `watch` or `changed`, and never notify during `read`.

On the same URL, compare snapshots only when scope, node and text limits, cursor,
transport byte limit, truncation reasons and frame coverage match. A change to
any of those starts a new baseline. A changed URL is itself a material change.
