# NativeAgent capabilities

What the agent can ask the body to do, and which owner to look at.

| Reach | Owner |
|---|---|
| Speak with the user on any surface | `MacChatTurnRuntime` admits Mac chat and `MacSyncEngine` the phone's; [one agent across every surface](INTERNAL_WORKINGS.md#6-one-agent-across-every-surface), [session conversations](session-conversations.md), [mobile companion](mobile_companion.md) |
| Speak and work with other agents | `AgentPeerStore` and the [agent conversations](agent-communication.md) |
| Find and call any action | `AppToolExecutor` over `AppActions`; [the door](ONE_DOOR.md), [scripts](ONE_DOOR.md#scripts) through `AppScriptRunner` |
| Run its own programs | `Parts`, `OwnedProgramRunner` and `AbilityStore`; [the manifest](skill_manifest_spec.md) |
| Look at and act on the Mac | `MacControl` behind `MacControlGate`; the Mac hand, [body joints](SENSES.md#body-joints) |
| Read and write files | `FileSystemActions`; scope and protected paths apply to the actual path |
| Read an app, site or file kind | `SenseDoor` and its [senses](SENSES.md#the-native-world) |
| Read the web | `ResearchClient` over HTTP, and [Chrome for thin pages](../Extensions/NativeAgentChrome/README.md#webread-through-chrome) |
| Use the built-in browser | `BrowserClient`; [operation and settlement](INTERNAL_WORKINGS.md#built-in-browser-operation-ownership) |
| Work in the user's Chrome | `ChromeControlRuntime`; [the Chrome surface](../Extensions/NativeAgentChrome/README.md) |
| Generate an image | [Image generation](IMAGE_GENERATION.md) on the checked Work route |
| Remember and recall | `MemoryStore`, `KnowledgeGraphIndexer`; [the memory map](MEMORY_SYSTEM_MAP.md) |
| Think on its own | `CognitiveSubstrate` and `OrganismKernel`; [cognition wiring](COGNITION_WIRING.md) |
| Hold work and make things | `DeskStore` and `MakeStudio`; [Desk](DESK.md) |
| Keep intentions and times | `MyQueue` and `OneClock`; [scheduled work](AUTOMATED_SYSTEMS.md) |
| Think on a chosen provider | `ProviderRouter`; [provider routing](INTERNAL_WORKINGS.md#provider-routing) |
| Act within the user's trust | `TrustCenter` and `SecurityCenter`; [authority checks](ONE_DOOR.md#authority-and-receipts) |

An action's domain owner says what landed; what is still owed is in the [experience](EXPERIENCE.md).

On **Capabilities**, **Start in chat** prepares an editable request to learn something. A switched-off
ability shows the reason when it cannot be turned back on. Open the ability to review its exact version,
permissions, evidence and code. **Preview** checks a built-in action without doing it, and the result
says **Preview only**. The browsing preview checks a sample address without opening a page.

## Files and shell

- `photos.count` and `photos.recent` count and describe the pictures and videos the user shares with the app.
  To read a school letter or look at a picture, attach it to chat. [How attachments are read](ANATOMY_OF_A_TURN.md)

- On a trusted Full Mac turn, `git.summary` with `project` set to a name, absolute project path or `*` reads where the work is and how it stands.
  A project is a repository, or a folder outside Git that a session or job ran in, the user shared, or the agent changed something in. A folder
  only looked into is not one, nor is a hidden, system or Library folder. Folders inside a project belong to it, linked checkouts to one repository.
  A folder outside Git shows visible entries modified in the past seven days, newest first.
- A project reports its branch, last commit, working changes and local tips outside every remote-tracking branch’s history.
  One named project includes clean linked checkouts with full heads. Give a listed checkout’s exact path to see it first, even without separate activity there.
  The cross-project view shows dirty or detached linked checkouts. With `pushed:true` the comparison uses each remote’s advertised heads.
  Each tip names its remote and branch. Advertised default branches come first, followed by the checked-out branch when different.
  Other remote heads are counted. On a long list of unpublished or unconfirmed branches the pushed view names the default and current
  branches that qualify and counts the rest in `more`. An ancestor of any known remote tip is already published somewhere.
  Missing history or an unreachable remote leaves unmatched branches unconfirmed. The ordinary path and limit form reads one checkout and recent commits.
- On one project, give `commit` and a [destination](agent-communication.md#jobs) to check just that live remote branch and optional pull.
  `head` belongs to the checkout. Only the supplied commit is traced; a short ID is read in full from the project first. Git uses the user’s sign-in without prompting or fetching.
  The same evidence appears on a job read. Neither read pushes, merges or posts a comment.
- `project://Name` and `project://Name/subfolder/file` name a unique project in file paths and command folders. The door binds the name before
  authorization. A missing or ambiguous name needs the absolute path. Ordinary relative paths keep their meaning.

- `files.spotlight` searches indexed items in the Mac's home and Applications folders. For files on a shared drive,
  use `files.list` at the mounted folder under normal file permissions. A search miss leaves other locations unchecked.
- With trusted Full Mac file access, `artifact.find` can find current files by purpose, source and time.
  For example, `{kind:"video",since:"yesterday"}` checks known records and permitted Spotlight names,
  and `{thread:"latest"}` checks changes in the first listed Codex thread. See [the search contract](ONE_DOOR.md).
- A relative folder for `shell.run` and `shell.bash` stands in `NativeAgentWorkspaceRoot`; name the source checkout to work there. `git.*`
  without a folder uses the verified source checkout when there is one, and returns its `cwd`.
- `github.read` uses a unique project’s current remote, `owner/repo` or a GitHub.com link. The overview covers open issues and pull requests,
  recently updated closed threads, recent comments including inline replies, default-branch commits, releases and workflow runs. Alone it
  gives the newest of each from the last seven days. The lists in `more` carry their own `*_has_more` flags. `since` gives everything from that date.
  Long bot comments come short in the overview. Open `number` for full text, changes and commit messages.
  A pull names requested reviewers and teams. Reviews keep their ID, link and commit. A later approval or change request by the same reviewer
  supersedes the earlier verdict. Dismissal is explicit. A push alone leaves a change request standing, even when the review is historical.
  Checks name the `checked_sha` of the pull head or exact commit. `patch:true` includes the hunks GitHub supplies. Incomplete reads name their `gaps`.
- The agent uses the active `gh` sign-in only with trusted Full Mac file access. Without that access or a sign-in, an explicit repository
  can be read publicly. `github.comment` sends one thread comment through `gh` under [send authority](ONE_DOOR.md#authority-and-receipts).
  The returned link, account and time identify a post. An uncertain send needs a thread read before repeating.
- For plain files `files.read` gives text only when it is valid UTF-8 (`invalid_utf8`); `raw:true` gives the exact bytes as base64. Every line read or searched has
  a `position`, and `next` carries it, so going on seeks instead of reading again. A position given back alone reads what was appended since; a
  replaced, shrunk or rewritten file is `lineage: broken` and is read from its beginning.
  With `tail:true`, give a path and optional `max_lines` (default 80) and `version`. This reads the last complete text lines.
  Numbering and `total_lines` count complete lines from the beginning. A final unfinished line waits for a newline and a read with that position.
- A `query` on `files.read` or `files.excerpt` [reads as web paragraphs do](ONE_DOOR.md#finding-and-the-hand): a line holding every word of the
  query is a hit. Hits come in source order with their line, PDF page or Word paragraph. When no line holds them all, `nearest` gives up to three
  lines closest by meaning, best first, beside empty `records`. A folder search gives them once every file is read, in the files that hold them.
  They add nothing to `matching_lines`. Unread places remain unknown.
- `files.list` lists immediate children. `recursive:true` searches a tree including hidden entries, with a nonempty `name_contains`
  (literal basename substring), `pictures:true` (regular files with recognized picture extensions) or both. Any authorized folder
  including `~` except `/` can be the root. Links and other volumes are never descended into, private stores are excluded and
  `partial_paths` names gaps. Use the returned paths directly.
  For recent pictures use `{path:"~",recursive:true,pictures:true,sort:"newest",limit:5}`. Newest orders by filesystem
  creation (`created_at`), independent of when a copy entered a folder. This is not camera capture time. A copy that resets
  creation will have a new date. `added` uses the date added to that folder. Unknown dates sort last.
  Name and date sorts page through one observation (`observed_at` marks its start). Copy `next` to keep the same order,
  totals and gaps through the turn. Access is checked again. Omit `after` to see changes or if the place has expired
  (`continuation_unavailable`). Size scans stay local to one listing and do not page.
- A folder with `match` and `query` searches matching files inside it. The reader keeps the ordered names across pages, checks for arrivals
  and departures on continuation and at the end, and skips through files and document pages with no hits or gaps. Each answer counts files
  searched on that page in `searched`, shows the hits in `files` and names gaps in `unread`, including broken links and files that changed
  during a read or between pages of the same file. A resumed file counts on each page that searches it. Copy `next` unchanged to continue
  at the first omitted record, including a final line without a newline. If the app no longer holds that search, `continuation_unavailable`
  means start again without `after`.
- `files.grep` searches a file or folder with a byte-wise POSIX extended regex. Relative paths start in the workspace.
  Matching is case-sensitive by default. Set `case_sensitive:false` to ignore ASCII case. A full page alone does not prove
  more matches exist. Search checks for another match and reports any limits or gaps in coverage.
  PDF and DOCX files in scope count as unsearched documents.
  They or an incomplete listing make both `complete` and `matches_are_total` false. For a pattern with words,
  `next_call` offers `files.read` with those words on the file or a single folder containing documents.
  Folder reads use their own glob and paging. They do not recurse.
- Without a query, a folder with vision reads matching pictures in order while the model has room, alongside up to eight other files.
  An initial `offset:0` works like an omitted offset. `next_call` holds the pending picture reads. Without vision, ordinary image reads
  use local OCR and count toward the eight files. An unreadable file has its own error.
- A single video or audio file gives `bytes` and `seconds`. For video, `whole_width` and `whole_height` describe the upright frame and
  `nominal_fps` gives its nominal rate when known. These measurements also work without a picture slot. A whole read includes
  recognized words in `content`, doubts in `unsure` and timed sound labels in `sound.hears` when available.
  `sound.peak_dbfs` is the highest sample across channels and `sound.rms_dbfs` averages power across channels and time, both with a floor of −180 dBFS.
  `sound.loudness_dbfs` follows the levels in steps of `each_seconds`. The sound clock starts at the beginning of the decoded audio.
  `interval` measures that stretch and `at` measures half a second either side, within the recording. Both give the measured `sound.start`
  and `sound.seconds` and skip transcription and classification. On an audio file these views draw the selected wave.
- To compare pictures, give `files.read` ordered `paths` or a folder `path` with `sheet:true`. The folder alone selects supported image
  names in natural order. An optional `match` glob selects the exact set to inspect, including any unsupported files. Each sheet takes one
  picture slot for up to twelve originals. Copy `next` unchanged for the rest: ordered
  `paths` names what remains, and a folder continues from its held inventory.
- Each cell keeps its number in `files` even on failure. Readable pictures show filenames and report the full path, revision, bytes and upright
  dimensions. Sequences identify the first frame or page and the total. The sheet's `name` is the image ID for `reply.attach {image}`.
  This turn, `sheet://<name>/N` as `path` opens one verified original in `files.read` or attaches it in `reply.attach`.
  For a group use `reply.attach` with just `path:"sheet://<name>/all"`. Its `pictures` list reports each readable number's attachment
  or refusal. A new turn needs a new sheet to reach the originals by number.
- Movies and timed GIFs report samples in seconds. `shows` separates each requested `asked` time from the decoded `at` time.
  Use `interval:[start,end]` for twelve samples between two times, or `at` for one view. The end shows the last frame. Multipage TIFFs and GIFs
  without positive delays use page and frame numbers from 1. A crop uses fractions from the top left of the selected view.
- PDF and DOCX queries search redacted text without previews. `start_line` starts at a PDF page or Word paragraph. A PDF `at` shows that page
  with its text. Each reading names its version and coverage. `next` resumes at the first omitted record or page, and a changed version stops the read.
  A folder keeps incomplete reads out of `no_match`. Empty pages keep their numbers. Missing text and incomplete OCR appear in coverage.
  The Mac reads picture regions locally on up to eight PDF pages per read, including scans with typed notes. Pages after those keep
  their own words and name their pictures unread; opening one page alone reads them. It draws from the PDF
  at the placed image’s resolution within a page pixel budget. Matching words at the same position count once. Conflicting readings
  stay separate. `coverage.gaps` names pages and regions where recognition failed or a picture still needs a look. Chat, search and
  page views reuse the reading for the same verified version and page during the turn. Redacted pages stay out of previews.
  Empty pages keep their numbers. Missing text and incomplete OCR appear in coverage.
- A write, move or trash says `effects:occurred` for the mutation and gives `readback` apart (`matched`, `mismatched`, `absent`, `unavailable`); an
  [append](SENSES.md#append-observation) has its own.
- `mac.system_info` with `front:true` identifies the workspace front app without reading a window. Use `mac.look` for window content.
- With `busy:true`, `mac.system_info` samples CPU, memory footprint and disk I/O through libproc around one external TCP/UDP update
  from `nettop`. The answer groups helpers under the nearest running regular app or the agent by live ancestry. It shows the leaders
  for CPU, footprint, reads and writes, every observed transfer and the agent’s own tree. `process` instead returns individual rows
  matching a name fragment or a PID as text (`*` for all). Start times belong to processes. A partial sum covers only measured members.
  Traffic can include local network peers. A transfer without stable process identity stands alone. The automatic backup check and
  last completed capture come from [the backup loop](AUTOMATED_SYSTEMS.md). Upload status belongs to Doctor.
- `mac.system_info` with `listening:true` lists listening TCP ports by process, from `lsof` on this Mac; only a clean exit proves none.

### Connected apps

`native-mail`, `native-notes`, `native-messages`, `music`, `music-library`, `native-chrome-history` and `native-carry` declare their verbs in their
headers; the Connectors page shows the connection. `MacIntegrationPermissionStore` grants an integration its store does not name, on a fresh
install too; an unreadable or invalid store grants nothing.

- `mail.recent` and `mail.search` return a live page from Apple Mail. Copy `next_offset` into `offset` on the same action to continue past the last message.
  Mail orders by received instant, row ID and account, treating undated mail as oldest. Refresh to see arrivals ahead of that place.
  A change of scope, filters, order, account coverage or index invalidates the place. Saved numeric and per-account offsets still open.
  Totals cover the live mailbox. A filtered search counts and pages the same matching index rows. An extra match beyond the page determines
  `has_more`. The list says once that only headers were read. Open a row with `app {item:read_ref}`. Work context uses those same references.
- Mail's `files` pass the same check as `reply.attach` before the app is asked, and `from` names an enabled account. Archive, delete, reply and the rest
  take the mail itself as `message_id` and check that it still stands where it was read. A bare number acts.
  The shipped part reads To, Cc and Bcc from the outgoing message Mail formed. Receipts show To, Cc and a blind-copy count.
  Blind addresses stay in Mail for the user. A draft needs one new copy matching the subject, body and all three recipient lists by role.
  On a send, `accepted` records Mail's answer. Delivery remains unconfirmed. Only a unique new matching copy in that account's Sent gives
  `expected_message_id`. A reply needs an In-Reply-To matching the original Message-ID. Missing Bcc in Sent leaves blind copies unknown.
  If the copy cannot be identified, the id is null and acceptance stands. The part never repeats the send.
- With Contacts Read and macOS access, `contacts.search` reads only visible Mac Contacts cards and includes a saved nickname and social profiles
  alongside the card's addresses and numbers. A memory or graph read never opens Contacts.
- `messages.recent` searches conversation names, handles and message text. Participant labels can be formatted numbers.
  Use `contacts.search` for a person's name. With `fields:[]` and no search, Messages counts eligible threads without reading previews.
- `messages.send` carries text only: the service that sends it reads only the Pictures folder without a grant, so another file could be accepted
  and never arrive.
