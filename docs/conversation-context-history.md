# Conversation context history

What the model sees on the current turn, which earlier exchanges stay in the request, and how the
agent reaches what is outside it.

## A moment's context is sent once

`ConversationPrefixSeeding` builds stable system material, held history and
the current user turn. Fresh context, when present, leads the current user
words. When a round is fitted or history moves, extra blocks on the opening
user message return to that message. Later messages keep their boundaries,
including a tool result and its separate picture. The resident turn and standing
helpers compare and send the same encoded messages unless the physical fit or
a change in what can be delivered alters them.

The provider reads the standing text before every row, so one changed line in it costs
the whole conversation. A conversation therefore keeps the standing text it opened with
(`OpenedSelf`) while its provider still can: until an hour passes without a request. What
the agent has written into its self since is told with the current words, whole, on every
turn until then. A line taken back or changed cannot be told that way, so the standing
text changes at once. It is held in memory, so a relaunch changes it too, once.

`llm.call` names the comparison in `prefixBaseline`. The opening compares with the previous
opening in the same conversation on that route (`previousOpening`). Later attempts compare
with the preceding attempt in that turn, across purposes (`previousAttempt`). Other scoped
calls compare within their purpose (`samePurpose`). `firstDifference` names `tools`,
`system`, `messages` with the row index, or `end` when the prefix held, plus `settings`
when those changed. A turn resumed after an earlier model round still compares within the
turn. Without both receipts there is no difference to report.

On a route whose cache reuses only an earlier request's whole input
(`ChatGPTTransport.cachesOnlyWholeEarlierInputs`: the ChatGPT sign-in route),
fresh context ends the opening instructions, after the stable system text
(inner stream, private working memory, then the rest), and the current user
words go out exactly as history replays them on the next turn:
`Renderable.replayedUserText` renders both, from the same row and the same
`userText`, and a user message that follows a held user message joins its
text as replay joins it. Standing helpers render their own current row the
same way. Tool rounds extend the opening input. The next turn's input begins
with this turn's first input, except where it changes and the cache misses once:
after a history cut; on a turn with an image; when a [draft revision](MEMORY_SYSTEM_MAP.md#the-users-eye)
settles and only its attribution remains above the edited text; when a sent document [settles](#the-exchange-and-its-time);
where consecutive user rows join
into one replayed message; after fitting replaces an earlier tool result with a
pointer; when an authored `model.call` note on the opening effect, or an arrival
admitted before the first call, enters the first input; and when a renamed
contact or a changed time zone re-renders a row saved without its
`replay` stamp and label. Prefix telemetry and the context snapshot record
the opening delivery, even in a shortened snapshot, as
`volatileDelivery: instructionsTail` (`userLeadingBlock` elsewhere); the
Context receipt then counts the stable text as system and persona and the
rest of the instructions as fed this turn, once. On text-marker routes the same rendered
catalog supplies the stable tool descriptions, the live appendix and both byte counts.

On that route a request that carries tools is cached as tools, then input,
then instructions, so instructions behind a grown input are never read from
the cache. `ChatGPTTransport` therefore sends the stable
system text as the first input item in the `developer` role. The opening
request carries only the live tail as `instructions`. Once a tool result
follows the identified current user message, the adapter places the same
live tail in a second `developer` item immediately after that user message.
Only a fixed direction to follow the developer messages remains in
`instructions`. The first continuation pays for the tail again. Later
continuations can reuse it with the earlier input. This item exists only
on the wire and never enters replay. A request without tools keeps the
supplied system text in `instructions`.

Without tools the route still never reads `instructions` behind a changed
input, and reads input only up to where an earlier request ended. An
after-turn memory judgment whose rules are at least 8,192 UTF-8 bytes
(`MindMemoryJudgment.judgedText`) therefore sends its rules as the first
input item in the `developer` role, followed by a fixed line. The
[exchange rules](COGNITION_WIRING.md#shared-after-turn-interpretation) for judging shown cares
belong to this input. When the digest opens with the framed block of existing memories, that block follows as user data.
The rest of the prompt follows in the next user message, including open
moments. Other layouts carry the whole prompt in one user message.
The evidence changes between judgments, so a request that includes it cannot
establish the earlier input ending just before it. The first judgment under a new
head sends that head alone once (`memoryHeadOnly` on `llm.call`). Concurrent judgments
with that exact head share the opening. After it succeeds the Mac remembers the head's
fingerprint across launches, grouped by model, policy, rules and layout. A returning
set of standing memories keeps its place even after another set was used. A saved
single fingerprint counts as one earlier opening. A failed opening leaves the head
unconfirmed and the judgment still receives the evidence. Cache reads measure actual
reuse. A partial read cannot prove full coverage, and a missing or zero read cannot
make an earlier input new again. Shorter rules, such as those of a settlement, a care
wake or promise capture, go straight to judgment without a separate warm-up request.

On Responses routes (the request carries `instructions`), the `llm.call`
receipt's `component.stablePrefixSHA256` hashes the authored stable segment
and `component.responsesInstructionsSHA256`, present on those routes only,
hashes the transmitted instructions, including the short direction on
tool continuations. Anthropic's marked system blocks and Chat Completions'
first system message keep their own
wire hashes, which `PromptPrefixHealthCheck` reads.
`SentTurnContext` records the route (`model` and `provider`)
and the exact model-facing `userText` in the user row's `metadata.sentTurnContext`,
with `replay`: the time stamp and origin label the row was first sent with.
Only a turn that appended its own user row saves `replay`; a regeneration keeps
the question's saved values, and a helper turn that inherited replacement
rows writes no sent context at all.
To save the sent context the writer takes the conversation [as it stands](#a-conversation-stands) under the
transcript lock, chooses the row by its facts and adds [a note](#a-late-change-is-a-note) with what the row
does not say yet. Clearing a queue marker, moving a card on, marking a send or a delivered result, saving
an approval's receipt and putting a new answer in place of an old one are notes too.

The [phone's conversation](mobile_companion.md#one-conversation-everywhere) is laid from one
revision: `TranscriptsFacade` takes the conversation and its session row under the transcript lock, and
which rows the phone can show is worked out outside it, from the facts of the conversation as it stands
(`PhonePositions`). Only the rows that differ are opened and drawn.

The transcript's `content` remains the user's speech. Private working-memory
text and the public block stay outside that metadata, and later replay omits them.

The composer ring reports the last observed provider input for the selected
conversation, provider and model against that model's verified window.
It follows the route, helper selection and usage receipt. A transcript edit
alone cannot change the observation. Missing or mismatched usage leaves the
ring unavailable. A malformed receipt reports an error.

The recorder marks eligible measured conversation requests directly.
It keeps the observed token counts, actual request size, the pictures' share and
the history boundary. The session's file (`provider_usage.json`) keeps the last
receipt of each provider and model, the newest on top and the others under
`routes`.

The Context card reads the accepted turn's trace for its request total.
It shares the composer's checked provider and model selection for the window
size, including helper conversations. Opening or refreshing the card leaves
the composer alone. The totals can differ when the latest turn has no eligible provider receipt.

On resident turns, `TurnEngine` owns the metadata write beside the
provider call. For a hidden input, the locked queue read can establish that
no user row matches the run in a clean, unchanged transcript. The turn carries
that result for this file revision only. Dispatch skips the search only if
the run, transcript path and revision still match and there is no current
user or replacement target. The bookkeeping summary then reports
`transcript.skippedHiddenSave`. Queued and ordinary sends, replacements,
resumed turns and uncertain reads retain the existing save path.
The first history fit uses the in-memory request. A boundary change replaces
the pending seed before the save starts. Saving the fitted seed overlaps
final request measurement and provider work. The context snapshot and usage
receipt wait for that save. If the turn
ends before fitting finishes, it saves the seed already prepared. Success,
failure and Stop all join the outstanding work before settlement ends.
Helpers persist through `StandingBotSession`. When
metadata cannot be saved, `SentTurnContext` reports the failure, dispatch uses
the in-memory seed, and later replay can use the transcript's speech.

## The exchange and its time

`SessionHistoryMessages` admits the selected history when history is enabled: the
moments of the agent's life (below), or the conversation's own transcript alone.
Positive history limits enable admission of all replayable rows; nonpositive
limits disable it. Regeneration selects history before the original question
when its row ID is supplied and can exclude the replaced run.
Full reads, prompt replay and bounded transcript reads share the same row
boundaries. LF and CRLF both terminate a saved row. Reading one is
[the conversation as it stands](#a-conversation-stands), brought up to now.
The turn still resolves contact names and checks ownership
and steering for each exchange.

`SessionHistoryPromptRenderer` projects each row. A user row uses saved
`userText` when present; other rows use the stored words or their receipt
projection. The renderer applies redaction, strips protocol debris from
assistant prose, and includes recorded speaker and attachment markers. A user row spoken at one of
the user's own doors is labeled with that door (`[origin: Mac chat]`,
`iPhone`, `Telegram`, `Slack`), so a lineage that crosses doors reads as one.
Replay uses attachment words and markers. Image pixels belong to the live
input. A document's text reaches the model whole in the turn it came with. One
over 2,000 characters settles when that exchange ends (`SettledDocuments`): later turns replay its
name, what of it was read, its length, its first 300 characters (cut after redaction, never before)
and a `history:` pointer that opens the full words as they were sent (`SentTurnContext.settledText`).
Only a document that reached the model settles, on the row it came with, one that joined during the
work included. The full words stay in the row, and answering a question again never changes what its row holds.
No row changes its shape inside a turn. User rows carry their recorded time
when readable. A row renders its time stamp and origin label once, in the
Mac's present time zone and with present contact names, and `SentTurnContext`
keeps them, so its replay stays the same when the zone or a name changes. A row
saved without them renders them from the present zone and names.
Consecutive rows with the same role form one text block.
`ConversationPrefixSeeding` gives providers this sequence; provider cache
reuse depends on the provider and the resulting request: Anthropic's
previous-history cache point sits on the last sealed exchange before the
current user message (`SessionHistoryMessages.sealedCount`: a last held
assistant message stays open when the turn has no user row of its own to
follow it, since the turn's rows will join it), and the ChatGPT sign-in route's input is kept a
whole-input continuation of the turn before.

For two successive hidden openings (including Desk rounds), the live input and
the tool trail leave with the turn. The final assistant message grows as the
saved rows join it. `prompt_prefix_health` checks for `transcript.skippedHiddenSave`
on both turns and a wire `firstDifference` at just that last history message.
The opening sizes in messages, earlier digests, history window, model, tools and
stable instructions must agree. In that case the doctor compares reuse with
the previous opening's cache read, excluding the work cached later in the turn.
Zero reads and changes earlier in the prefix still face the ordinary checks.

## A conversation stands

A conversation the agent is in stays standing in its mind. A turn brings it up
to now and never builds it again. There is one operation, and reading a
conversation for the first time is that operation with everything new.

The file is the memory. `StandingTranscript` is one conversation's saved rows at one
revision of its file, and what it holds of a row is a `SavedRow`: its words, who said
them and when, the facts readers choose rows by, and where the row stands in the file
with a fingerprint of the bytes it was found in.
The rest of the row, its tool results, sent context and evidence, is most of the file
and is read from that place when someone opens the row. Beside the rows stand the
damage among them and its settled moments. It
never changes once made; the next one is made from it. The file is only ever added to, so a file
that is the same one on disk and no shorter holds every row where it was: the next one keeps
those rows and reads what was added since. A new message costs its own row, and a late change
costs its note and the row it lies on. A file that was replaced, by a restored archive, a cleared conversation,
the cut of a torn last row or something else, is another file on disk and is read whole. The history index takes its rows from it. Damage, repeated IDs, a queued row and text that
is not UTF-8 are reported exactly as a first reading reports them.

Reading never writes. The report of damage and the rows come from the same revision. A
last row that was cut off while it was being written is reported to whoever reads and
stays in the file until something is written there. Everything written goes in at the end
through one door (`ContactThread.append`), which leaves a file whose last row is whole: under the file's lock
it cuts off a row that was never finished, and closes one that only lacks its line ending. No caller does
this itself, and a write that changes nothing leaves the file as it is. A line that ended and
holds anything but one JSON object is damage, never an unfinished row, and no write
drops or moves its bytes.

### A late change is a note

What is learned about a row after it was saved is a line of its own at the end of the file, a note
(`TranscriptNote`). It names its row by id, never by place, and has no `role`, which is how it is told
from a row:

- `{"over": "<id>", "patch": {…}}` is a JSON merge patch on that row: only the fields that change, and null takes
  a field away, so no writer means anything by a null inside a patch.
- `"gone": true` takes the row away.
- `"row": {…}` is a whole row standing somewhere else than at the end: right behind the row `after` names, or first
  when `after` is empty. With `over` and `gone` beside it, it is an answer given again in the place of the one before.

A note lies on the rows of its id written before it, and the latest one on a field wins (`TranscriptLay`).
`StandingTranscript` lays them as it reads and hands out each row as it is now, in its place; opening a row
reads its line and its notes. Nobody outside it sees a note or counts one as a message, and every reader of a
conversation asks it, for the whole or for the end. When a message lands, the session index takes the count,
the last spoken row's preview and its speaker stamp from the same reading, even when a reply replaces another.
The storage beneath it lays the same notes by the same rule for its own questions (`ContactThread.savedRows`: opening continuity, a run already saved, an approval's receipt,
the rows an experience cites). A reading of the end meets a note before its row;
a note whose row is further back waits until the reading reaches it. Writers go through
`StandingTranscripts.Saved` (`note` and `add`), and an approval's receipt through `ContactThread`; each writes the difference between the row as it is
and as it should be, and nothing when there is none.

**A line that does not read costs only itself.** Every reading keeps each row that
reads, in its place, and counts the lines that do not. The Mac, the HUD, the phone and
an export show those rows and say once, quietly, where the newest unreadable line
stands, that part of what was saved there does not read (`TranscriptGap`). A turn and
a helper's turn are told how many lines are missing, and `chat.message` on a moment returns that
count. Writing goes on: a message, an answer, a card and a regenerated reply are saved
beside the damage. What needs the unreadable line itself still refuses and says why: a
request whose card may be that line is not answered, dropped or called gone, and an
approval is not decided by the user's words in a conversation with an unreadable line;
the user taps the card. A contact's page still reads its conversation whole or says it
cannot. An unreadable line may be the very row a writer looks for before it adds one,
so that row can be saved a second time, once.

What names a saved row is one question (`ContactThread.identity(in:)`: its `id`, else its
`message_id`) and whether it may be shown is another
(`SavedRow.isMessage`). A row without `content` has no words, which is not the same as
empty words (`SavedRow.hasWords`).

An opened row is in memory once, for every conversation and every reader
(`DecodedRows`), and the rows unused longest leave first. A reader that walks a
whole conversation reads each row past and keeps none (`HistoryChatMessage.passing()`).
The file stays open for as long as its rows are held (`TranscriptFile`), once however
many readings hold them, so a row found before the file was replaced is read from the bytes it was
found in. When something other than the app wrote over a row in place, opening it fails and says so,
and the next reading starts anew. A page, a contact's thread and every reader that needs only the newest rows
take the end of the file, held the same way (`StandingTranscripts.end`): whole rows from the first that begins inside the
newest bytes asked for, and further back when the reader needs more, the same rows whether the end or the whole conversation is held.
When the whole conversation stands, its end is not kept beside it.

`LaidHistory` is the rows a turn replays, in their order, with what follows from
them and nothing else: each row's rendering and width, where whole exchanges
begin, which question each answer belongs to and, for earlier leads, the words only
this history shows and, for a message shown as it was saved, the hash of its saved line. The next turn's rows are laid on
the ones that stood before; from the first row that differs, they are laid anew.
A renamed contact lays them all anew.

What belongs to the moment is never kept: the route and its held boundary, Trust
and steering, who may be shown what, the question being asked, a regeneration's
boundary, the run left out and the budget. Each turn applies them to what
stands, so a withdrawn row is gone on the next turn.

`context.history.summary` counts the rows a turn brought
(`history.rowsBrought`) and the rows that already stood
(`history.rowsStanding`), across the conversation and every other one it
read. All a turn keeps of a member that gave it nothing is these numbers. A row opened
again from the file counts as read. Rows are laid for a turn, not for whoever only shows them: a turn that makes a
conversation stand lays each new row as it is decoded and takes the hash of its line then, and one that finds it
standing for a page or a contact lays its rows all at once from the file (`StandingTranscript.lay`). A row sent
by a contact is opened once more, when the contacts' names are known. A reader is told what its own read cost:
one that finds the conversation standing brought nothing. Saving a message, taking in a queued one and finding a
saved reply ask the same rows, so none of them reads the file again.

One reading runs at a time and whoever needs it waits for it (`Standing`). A waiter
that is stopped leaves at once and the reading goes on for the others. When it fails,
everyone who waited is told, and the next to ask tries again.

The bounds are what things take in memory: 128 MB for standing transcripts, 32 MB for
opened rows, 32 MB for laid histories and 32 MB for the ends of conversations not standing whole, the least
recently used leaving first. What is laid on a row later is weighed when it is kept, and
each open file has a weight of its own. One over the bound serves
those who waited for it and is not kept. Clearing, archiving or closing a
conversation lets go of all of it in one call (`StandingTranscripts.letGo`). When the Mac
asks for memory, everything held for conversations no turn is running in goes together
(`ConversationsAtRest`), with the list of saved messages search holds, which its database opens
again. The parsed tables and the pages and search indexes of retained results go too.
While the warning or critical condition lasts, the body skips preparing histories ahead
of a turn and serves retained results directly from their files. A
conversation being searched is read without making it stand.

What every moment of a conversation comes to in other rooms is held beside its rows
(`SessionStrand.Told`). Each opening asks afresh whom the user trusts and what the
contacts and the conversation are called, once for each one it meets, and a moment is told again only
when one of those answers or its own rows changed: a conversation that gained a row begins with the
moments that stood (`SettledMoment.Basis`), and a laid history that changed near its end counts only
the words after the change (`HistoryPassages.front`).

Launch makes no conversation stand. The one about to be spoken in is brought to now, with the
life around it, ahead of the turn while the user is writing it
(`HeldOpenings`): at the first key, and again as the
words rest. [The opening begins while the user writes](ANATOMY_OF_A_TURN.md#the-opening-begins-while-the-user-writes)
owns what else is made ready then. A reading that fails is left for the turn that needs it, which reports it.

## The user's conversations are one lineage

The agent has one life. A conversation is an address, not a memory. When a turn
ends it settles once, by plain code, into a **moment** (`SettledMoment`): what
reached the agent, what it did, what it said and who it came from. A moment is one
exchange and its id is the run of its question: an answer given again belongs to the
question it answers, with every run that answered it before. In each conversation
`ExchangeRuns` reads the rows with notes applied. `ExchangeLineage` follows a message’s
delivery to the receiving run, then links replacements to the original question. Each
input keeps its own run, id, author and arrival time. The history in every room is the list of moments, in one
order that later turns only add to (`SessionStrand`), and nothing beside the history retells them.
At opening, one grouping by conversation and exchange gives the room its folded rows,
the original and question run IDs and the calls through the last question's whole answer.
A last question without a run carries no calls.

**When a run is over.** Its answer is saved, or, with none, a user opening for a
different exchange follows its last included row. A user message alone without a
recorded reader stays open even when a different exchange follows. An opening without a
run can mark that boundary. A run still working is in no other room's list. The rows after
its last words (a card, a late receipt) are not part of the moment.

**The exchange behind a piece of work.** The work conversation keeps the source conversation,
exchange and opening message in its session row. A turn allowed to recall other conversations
opens that exchange ahead of the list, with its work folded once and its pointer still in the
source. An open question can stand there while the answer is pending. If the exchange settles
during that turn, only additions, work and the answer follow. The opening keeps the IDs of
the user messages already shown. The next reading sees the settled exchange, including a
replacement answer. The same audience, trust and archive rules apply.
A fresh look reads none of this. Clearing the work conversation clears the link.

Older copies remain visible in the saved transcript. Replay can follow an old opening only
when the original message resolves uniquely and belongs to that exchange. Copies supply
no speech, exchange boundary, search hit or activity count of their own.

**Whole or a line.**

- Words with the user stay whole, with their own time, in every room where the agent
  is itself: at the user's doors, with an agent the user trusts, in its own thoughts
  and its own work.
- The work inside a settled moment is one line (`[Earlier work]`). It names the
  changed targets, counts reads, gives the number and reason for a failed step,
  separates steps never started from unknown outcomes and carries the pointer
  that opens the record. `ChatTranscriptEvidenceRendering.Work` reads
  [the same numbered receipts](ONE_DOOR.md#numbered-steps) as the transcript
  and the window. A turn that stopped or failed has no closing words. Its receipts stay.
- A moment from a room that is not the user's own words with the agent is one line
  (`[Elsewhere]`): when, with whom, what was asked, the closing words, what changed and
  the pointer. A thought that ended without words and left nothing gives no line.
- `context.expand history:<session>/moment:<run>` opens a moment whole, every saved row
  in order, a page at a time.
- The calls of the turn just before this one come whole in the volatile tail
  (`SessionReplaySpec.told`), up to 20,000 characters, the newest kept and the rest named
  by its pointer, so "go on" still has them in front of it. They are marked as records of
  then, not the state of things now. They stand in the tail and not in the history
  because a row, once in the history, is never rewritten.

**Who it came from.** One reading of the saved rows says it (`MomentProvenance`): who
spoke, the steering stamped on each row and the origin it was sent with. Everyone but the
user is named, and someone nobody recorded counts as unrecorded. The line in another room
and the pointer that opens the moment use the same reading, so a moment whose words and
title are withheld opens marked with who it came from and still without its title, and an
earlier lead never looks a title up for it.

**Who may see it.** `TurnEngine.elsewhereAudience` is the one place that decides whether
a room is the agent's own on this turn, and it is asked again between rounds. A room an
untrusted peer steers holds that room alone. "Remember across conversations" off
(`MemoryPolicyGate.crossSessionRecallEnabled`) means a room is only itself. A helper's
working conversation is only itself and gives nothing. A moment a peer the user has not
trusted steered, one spoken by another person, one nobody is known to have spoken in, or
one whose rows do not say who steered them, is a line without words: who, when, how many
things changed, the pointer. It carries no title. Archived conversations give nothing; they are found by search.

**A row once sent stays where it was sent.** A room's own exchange stands where it
opened, because that is where its question was sent, answered or not; an answer given again
keeps that place. A moment from elsewhere stands where it settled, which is when the room
could first hear of it, and never after what its own conversation opened next. At the
user's doors an exchange from another of them stands where it opened too, so those rooms
hold one order. A row
without a readable time stands where it stands in its file: it takes the time of the dated
row before it, or of the first one after it, for its place only, and its own time stays
unknown. Rows are never rewritten, so an opening repeats the last one up to the first
moment that settled since: that is what the provider's cache reuses, in whichever chat the
user speaks. At a cut, the oldest go first.

**What is news.** An opening keeps which settled moments each conversation held when it was
read, shown or not, and how far the file of one it did not read reached
(`SessionStrand.Seen`). What settles elsewhere while the agent works is a moment that was
not among them, whatever time it carries, and it is appended after the round, once
(`TurnEngine.momentsSettledMeanwhile`).

**How far it reaches.** At the user's doors, conversations are read newest first until
what was read after a conversation's last message reaches `SessionStrand.reach`
(1,000,000 projected characters). In every other room the moments from elsewhere keep
within 30,000 characters (`besideReach`): where they begin is held until they outgrow
that, then moves once to the newest 15,000, so the room's own prefix changes rarely. The
held place is not saved: a launch that finds more than 30,000 begins at the newest 15,000.

**A thought has the list too.** The mind stream replays no rows of its own beside it:
its earlier thoughts are moments in it like any other. A thought that wakes for a
promise, or for an answer that came back, opens with the exchange that caused it, whole,
ahead of the list ([causes](EXPERIENCE.md#reading-the-agents-own-record)); that exchange
is then not a line further down. Causes together keep within the same 30,000 characters,
the newest first. A cause whose conversation is archived or gone is left out, and one
steered by someone not trusted stays a line without words.

A thought's opening is the agent's own, never the user's: the recall query and
the search of the earlier conversation read, beside a message, the user's last exchange
(`usersLastExchange`: the user's last words, then the latest words of the agent's the
user could see after them in the user's own conversation), so no row of the mind stream
takes the user's place. A dream is made only of exchanges no one untrusted steered
(`ConversationHistory.unsteered`). A row that mirrors an answer produced in another
conversation (`answerFor`) carries its deliverer's stamp, and a scheduled `say` is posted
under the steering of the step that set it.

**What cannot be read is said.** On a turn at the user's door, another of the user's
own conversations that cannot be read, or one the conversation list says has messages whose
transcript is missing, fails the turn as the conversation's own unreadable transcript does
(`transcript_unavailable`, naming that transcript). Any other room that cannot be read is left out, the turn is told
which one is missing from its life. Between rounds
nothing is failed: what could not be read then is met at the next opening.

Answering an old question again cuts the history where that question stood: the
conversation's own rows before it, and from elsewhere what had settled by then. What lies
between then and now is not added, there or as news. Each row keeps its
own `id` and `sessionId`. `history.strandConversations` in `context.history.summary` and
`context.history.fit` counts the user's conversations that gave at least one moment.

What reached the model is held at the route's boundary as it is assembled. The request
finds the saved whole-turn boundary on the original rows before joining messages and
keeps those rows available for earlier leads. Only a request that needs a further cut
measures each row for the half-budget checkpoints, still from the beginning of the list.
Each later fit that moves the boundary carries that forward. An exchange the fit released
is found by a lead, by search or in its own conversation.

For a turn at the user's door the held boundary reads the usage receipt of the
turn's conversation and of every contributing conversation and keeps the one
written last for the route (`LLMCallTraceRecorder.routeUsage`, which gives the
held place and the density together, each with the conversation it came from);
each conversation still writes its own. The chat
call is built once per round with the lineage's key as its cache scope, so the
request's measurement and its send, the provider cache scope and the
whole-request replay all use it, and the cache follows the user across chats.
Admission, steering, the checkpoint, the reply route, the Face's transcript and
chat list, `chat.search`, the session directive, the user eye and private
working memory stay per conversation. A preview of an opening (`turn.assembly`)
decides person continuity on the calling turn before it takes another door's
surface.

## The conversation is held

`ContextBudgetPolicy` sets the input budget to the lesser of 200,000 tokens
and the physical input limit, which is the model window minus the response
allowance, floored at zero. `agent.introspect` reports it as the context window's
`effective_tokens`, beside the native window. Neither inactivity nor the age of a transcript
row drives selection.

A half-budget cut holds. A turn that will call the model resolves its boundary
once, as the history is assembled and before anything reads what it carries,
and every fit of that turn (`SessionRequestFit.held`) starts from that same
resolution (`SessionRequestHold`; the density is read once for each request and
carried through fitting, the final check and the trace): where the conversation's last request on this route began its
history, the `historyContextWindow` in the session's usage receipt (for a
lineage, the one written last among its conversations), or the boundary this
turn already holds, whichever is later, moved forward to a whole-turn boundary.
A receipt another conversation publishes later in the turn does not move it, so
nothing the opening counted as held is released before the send. An unreadable
receipt fails the turn when it prepares its first model call; a turn that never
calls the model never reads it. A boundary at the question being regenerated
means all history before it was released. A regeneration of a persisted
question publishes its receipt like any turn. Each provider and model keeps its own
place, so a turn on another route leaves it standing, and coming back resumes
there. A place is a session and a row (`HistoryPlace`), and the transcript a row
was read from names its session. A route with no place yet, or a boundary row no
longer in the selected replay, starts from the whole selected history. History that fits stays at that boundary; earlier history
is not restored. A full release is different: it holds for the rest of that
turn's rounds only, its window is empty (`0:`), and the next turn fits fresh
from the whole selected history, so a passing oversized result never leaves a
conversation without verbatim history. Standing helpers refresh their prefix
record when a round moves the boundary, so the receipt names what was sent.

`SessionHistoryTail` computes whole-turn boundaries and checkpoints from
cumulative projected row sizes past that boundary: one at each half budget
crossed, then one releasing the whole residual replay, never a slide of a few
turns. For a saved usage receipt matching the
selected provider and model, `LLMCallTraceRecorder` checks its schema and
session before `SessionContextMeasurement` uses its characters-per-input-token
ratio for text and adds the [pictures' own cost](ANATOMY_OF_A_TURN.md#measuring-the-work-before-the-model).
It labels the uncalibrated 2.5-characters-per-token reading as an estimate.
At the opening the input budget always applies. Above it, the fitter first measures what replacing
successful tool results the model already answered after would save. `TurnToolResultPointers.usedResults`
prepares the actual handles in memory, oldest first, targeting a tenth under budget. A result already
shown as a page goes down to its existing handle. Results the model has not used yet, failures and
work still under way stay as they are.

If those replacements cannot cover the excess, `TurnRunner` skips checkpoints whose retained
rows cannot fit beside the projected work and measures the remaining suffixes, ending at empty
history if necessary. Each checkpoint gets the intact results first. Only a checkpoint that still
needs space uses the replacements, sized for that smaller excess.

Within a turn, an append to a warm request can cross the budget with both history and results
intact (`keptWarmResults` on `context.history.fit`). The last successful call must report a cache
read on this route, with the same system, tools, cache scope and every provider message still
in place. The call carries its measured picture cost even when a hidden turn saves no session
usage. A five-minute write qualifies only within five minutes of the start of that provider
attempt, including time asleep. Before saving a handle or moving the boundary, the fitter compares
the accepted prefix with the measured alternative from the first changed message. It leaves out
new work, prices the surviving history and work at the call's measured density plus picture cost,
and discounts the uncached part. For a five-minute cache write the estimate weights a read at
0.1 and a write at 1.25. Elsewhere only reported reads count and the extra material retained must
cost fewer tokens than the suffix that would need rebuilding. The physical fit still reserves the
full response.

Only handles selected by a measured plan are saved (`context.tool_result.pointer`). If a save fails,
that result stays whole. The fitter excludes the failed handle, considers later results and prices the
new plan from the held boundary, including intact results at each cut and the warm prefix comparison.
A saved handle is reused only if the new plan needs it. That boundary then holds through the turn's later rounds and,
unless it released everything, later turns. A run's rows, including tool calls
and their results, stay together even when another user row arrives during the
run. A standalone `inline_interaction` tool row without a tool invocation ID
stays in its original exchange. Its saved run ID links it to the continuation.
The replay boundary uses the continuation's own rows to locate that run. Fitting resolves the saved boundary
against the current rows, so a cut already saved at a later row still holds.
The cut belongs to the request; the transcript keeps its rows.
Every advance is recorded as `context.tail.cut` when the request that holds it goes out, never
for one that was not sent: its cause (over budget, or a saved place that now falls inside an
exchange), the window before and after, and the rows, exchanges and characters let go. A budget cut
also says whether the route already held a place and what filled the request (history, the turn's
work, pictures). `context.history.fit` names the
conversation the place and the density came from.

[Turn resilience](TURN_RESILIENCE.md#8-conversation-tail-and-result-pointers) owns the physical limit and what gives way
to it, [canonical data paths](canonical_data_paths.md#conversation-transcripts) the files.

## Older words are reached: leads

`SessionHistoryPromptRenderer` offers up to four earlier leads, excluding
replayed rows, chosen again for each measured suffix. A row is searched in passages of up to
400 characters (`HistoryPassages`), a document's sent text included, and leads with the passage that
matched best. A lead shows when it was said, who spoke, the title of the chat it is
from when that is another chat, the passage, and a `context.expand` pointer to
its session and row (`history:<session>/<id>`). The selected passages keep their row identities so
a [felt reminder](SUBCONSCIOUS.md#what-reaches-the-model) skips those exchanges. If a later history
cut brings up the same row as a reminder the turn already holds, the passage stays out.

What was said is counted once for the whole life. Every saved message is cut into passages
and filed under its words in `chat/index/history.sqlite` as `ChatHistoryIndex` absorbs it, in the
commit that saves its line. Memory holds only who said each message, when, and how long its
passages are (`SaidLines`); a question brings the words it asks for. It reads one moment of all of
it (`HistoryPicture`), outside the lock that absorbs new messages, and stops when the turn does.
What a room shows and no saved message says, a settled line of work, a moment from
elsewhere, a sent document's text, is counted with the laid history. A message shown as it was
saved is found in the index by the hash of its line; when the index does not hold that very
line yet, or cannot be opened, the message is counted for that selection. Each selection applies
the current exclusions, asks all of them together, and ranks with BM25 only the passages that hold
a word of the question. No word is left out for being common: rarity is measured over the passages that may answer, so
what stands everywhere says little in any language. The last exchange's words ask beside the message's and
together weigh no more than a short message. The passage that won is the one quoted.

`chat.search` asks the same index with the same measure. Scope, author, speaker, relay, role
and dates choose the messages first; the ranking sees only those. With a date bound, a message
without a time is out of the ranking and its matches are counted for coverage on their own. A word
asked for in part answers with the share of the found word it covers, so a whole word stands
before a part, and a word of one letter answers only whole; a plural is held as its singular. A matching title names the conversation once, separately from the scored messages.
An empty conversation can match by title within the selected scope. Message and date filters require an eligible row.
Each revision links the lines of an exchange through `ExchangeRuns` and `SettledMoment`. A new answer
changes the link in the same commit. Delivery notes update both the work and the
message lookup in that revision. A receipt identifies the reader. Without one, only a
single recorded turn on that run can identify it. An unfinished exchange keeps the work recorded so far.
The same bounds apply before gathering the request, answer, recorded act or file for a hit, and
before reading adjacent exchanges for continuity. `artifact.find` uses these links to match a file
by the purpose recorded in its exchange. The [current file search](ONE_DOOR.md) uses the same
conversation evidence and excludes earlier file listings and searches as evidence of a handoff.
For conversation search, `mode:"exact"` reads only the messages that hold every word of the phrase
and keeps those that hold the phrase itself; a question with no word to rank by is asked the
same way. Tool receipts are not filed under their words: `role:"tool"` chooses them by conversation
and date, then opens and counts only those, for that one search. `work.context` finds its candidates in the index and judges each by its own
rule, words that carry at least half of what the topic says close together (`WorkContextQuery`, each word by how rarely it was ever said); what a match's turn did is
read from the transcripts being searched, by conversation and run.

Recall is asked with what the user wrote, or said when the message is a voice note, by itself and with the
last exchange beside it; a document's text is never part of the question. A message longer
than the memory-search model reads is asked in the passages that model's own tokenizer
cuts (`EmbeddingProvider.passages`, with room left for the query instruction), at most 24
spread evenly and always with the first and the last. The passages are equal and the best
match counts for every reader. A passage the model refuses drops only itself and is said.

`SessionReplaySpec.EarlierLeads` keeps one selection for the checked rows,
query, history limit and budget captured together. Reading what the request
carries, preparing it and sizing it share it only while the exact set of replayed
identities matches the last selection. A changed set replaces it, even
when the row count is unchanged. A new replay starts empty. Each
`context.history.fit` reports cumulative `history.leadRenders`,
`history.leadReuses` and render time in microseconds (`history.leadRenderUs`)
when the replay selects leads. These totals include empty results.

## What the turn has read is held

Within a turn, what already reached the agent is held: the opening packet, what came to mind during the work, an
association whose complete expansion reached the model, and the memory it deliberately read. Mid-turn recollection never
presents any of that again in the same turn. [Recall into a turn](MEMORY_SYSTEM_MAP.md#recall-into-a-turn)
owns the rule.
