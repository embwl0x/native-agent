# Anatomy of a NativeAgent turn

Follow a message through admission, context, provider rounds, dispatch and settlement.

## 1. A surface admits the turn

A surface constructs one `Turn` with the run, session, origin, steering and evidence it can
establish, and everything that serves the turn is handed that value. An owner's per-turn state is a
`NativeAgentCore.TurnPart` on it. The turn holds one Stop registration from `ChatCancelFlag`, which
the producer releases after settlement.

See the [surface entry points](ARCHITECTURE_BLUEPRINT.md#high-level-flow).
`TurnAdmission` lets one turn run in a session at a time and orders restored runs before newer
work. `TurnAdmission.runAlone` gives work that joins nothing, restored runs and helper loops
included, its own place.

### The opening event

Before the first model call, `TurnEngine.openPart` sends `TurnProgram` a `message`
(`TurnEngine+StemOpening.swift`). On resume it restores the program instead.

| Field | What it holds |
|---|---|
| `text`, `attachments` | The opening words and an array of image-block names only, with `image` for an unnamed block |
| `said` | The held reply body, otherwise the query, only when present and different from `text`. A contact's own bracketed lines stay intact |
| `who`, `verified` | The origin principal and the verified user ID or explicit JSON null |
| `door`, `surface`, `trust`, `steered_by`, `posture` | Arrival door, authorizing surface, steering trust, source list and access posture |
| `attended` | What an inner thought took up, or the observations gathered into a work hour, with their [contributions](skill_manifest_spec.md#weigh) |
| `relayed_through` | The surface the words came by |
| `wake` | `kind` of the single `moment` or `returned` happening that opened it; an admitted causal wait adds `trigger`: `at`, `happening`, `desk` or `row` |
| `answer` | The phase of the answer a fresh conversation's arrival is owed |
| `reply_through` | The surface of the bound reply route |
| `build` | The app version the turn runs on, so the program can notice it changed |
| `local_time` | `{hour, minute, weekday}` on the Mac's clock at opening (weekday 1 is Sunday); what the hour means is the agent's own policy |

`TurnDispatchClosure.withTurn` gives each dispatching turn what it holds until settlement:

- `ScriptObservations`: successful reads from live top-level scripts and automatic looks. Their
  [names and shapes](ONE_DOOR.md#scripts) survive a failed computation, and only this turn's scripts
  can use them, under matching authority and disclosure. Automatic looks use the same verified session
  as the door and keep the work step's file limits. A checkpoint never restores their bodies.
- `DoorOperations`: bound actions grouped by the [outer call](#the-result-event) that ran them.
- `CodexSessions.Reader`: the first [Codex session lookup](agent-communication.md#codex-sessions)
  opens the connection and overlapping reads take turns on it. Settlement stops admitting reads,
  waits for the active one and releases the connection once, even on Stop.

In `turn.preparation.summary`, `arrival.path` says whether the arrival was appended or checked for a
duplicate (`appendOrVerify`), was a saved input whose queue marker was cleared (`queued`, which keeps
its original run and message identity) or was only looked up (`lookup`). An ambiguous origin fails
before the marker is removed. `arrival.transcriptUs` times that operation alone.

### What was on screen at Send

The Mac and phone take a `MessageViewpoint` at Send or when the phone detects speech.
It names the conversation, the newest answer with visible lines and independently any
running invocation on screen. Phone excerpts give no answer reference. At opening or
join, `CrossedMessage` checks the prefix digest through the last visible line and the
receipts. Only a crossing adds a line for replay. It quotes only verified visible words,
and none if either whole answer changes under redaction or the visible start is unknown.
The first message across an act keeps its outcome underneath. Late receipts update
only that outcome. Delivery, approvals and admission keep their own bindings.

### An arrival joins a running turn

`TurnAdmission` reserves a live arrival's place before `ChatTurnSteering` prepares its attachments;
a failed preparation leaves the arrival with its door. The Mac window, HUD and phone release
the next eligible send in that conversation once admission has registered its place. Several
messages can then reach one boundary in order, even if a picture takes longer to prepare.
A join needs:

- the same data root and conversation;
- the same original principal, or an arrival that is only what this very turn set going
  (`TurnArrival.setGoingBy`): the end of a command or helper it started reaches it while it still
  runs, as that call's own result would have;
- a reading turn that holds the arrival's file-access ceiling and all its carried steering sources;
- no task elevation on either. Reserving a join seals the reading turn's elevations.

A marked area or a spoken question with a subject in hand gets its own answer. On the phone
this also holds for a typed question sent with a subject in hand.
Mac `intent:chat` takes its own place. [Command and job returns](INTENTIONS.md#a-return-always-ends)
join only at a round boundary with a compatible reply address. They skip `hear` and carry only the evidence. The reader checks the Desk
revision and the current ending again before taking it. On admission and checkpoint replay,
the verified batch supplies the reader with the source of those words.

`ChatTurnSteering` offers eligible arrivals to the generating turn. The turn program's optional
CPU-only `hear` can cut generation; the shipped one asks for a cut when a trusted user speaks. A cut
keeps the prose, drops every proposed call, records `provider.roundCut`, and the turn takes the next
boundary reading before asking for one answer to the new messages together. If the offer has
disappeared, the next request says so. A missing `hear` records `ungrown` without a notice. A failed judgment records
`failed` and reports its cause to the agent. Both leave the boundary read in place.

A readable, untainted user arrival also withdraws unstarted proposals, dispatch slots and batch
steps. An unstarted paired slot records `skipped` / `not_run`, `effects: none`,
`reason: person_arrival`; a proposal withdrawn before dispatch records `turn.proposalSkipped` with its
call ids and names, and none of its tool-use blocks enter the provider conversation. Running calls finish and keep their receipts, except
that a [job wait](agent-communication.md#jobs) releases and a running Mac act's hands yield before their next input. The Mac
step control can withdraw remaining slots through a checkpointed `owner_withdrawal`. [Stop](STOP.md)
owns cancellation of running work.

For pending or replayed joins, `TurnEngine.capture` checks the checkpoint write before the
provider can answer. `TurnCheckpointWriter` returns the in-memory record on success.
An unconfirmed save leaves the arrival waiting at its own door. The arrival keeps its own checkpoint until delivery is confirmed.
An admitted opening records its own reader. For an ordinary joined arrival the reader
records the delivered runs and confirmation time in its checkpoint. Under the
transcript lock, `MessageDelivery` notes the reader's turn, run and recorded time on each visible input and clears
its waiting mark. Only then can the arrival's checkpoint retire. A reader that ends without
confirming delivery leaves the arrival eligible for its own turn. A thought
first keeps its own: the reader claims the saved attention batch, records and checks delivery, and
only then does `MindStream` commit the thought's owed inputs, retire its checkpoint and wake the
sender. A terminal reader releases a claim with no delivery receipt, so the retained arrival can take
its own admission. The reading turn answers for joined arrivals and their doors send no second reply.
A user message or unidentified arrival needs words after the reading. A verified return of work
evidence alone asks for no answer.

### What a door brings

**Files.** A Mac file picked, pasted by URL or dropped in the composer has one read-only copy from
selection, at any size. `MacChatFiles` keeps its id, original location and copy together. A Mac folder
is live. Its id names a bookmark on this Mac. Only the folder's name and address reach the agent,
in one escaped data line. The usual file actions list and read children by their relative places
under the same Trust. There is no directory upload. Retry and restart use the same ids.

The phone picker, Telegram and Slack from an allowed user keep files within 10 MB, with the
Telegram audio allowance below. Those doors take no folders. A kind the turn can show or read
goes to the model as a picture or a bounded excerpt. Mac and phone file pickers use the file reader’s
picture types, including multi-page TIFF scans, HEIF and BMP. With Image understanding on and a text-only model,
the attachment carries locally recognized, redacted text as quoted data for that request, including
the first page or frame and sequence length for a sequence. With the setting off neither leaves.
The excerpt keeps the file address, version and coverage. PDF pages, Word paragraphs and CSV
lines come through the document reader, including DOCX and CSV sent under the generic file type. Any other (`ChatAttachmentTypeResolver.kept`,
`application/octet-stream`) stays unopened. `TurnRunner.attachmentLine` escapes names and paths
as data beside the user's words, live and in the settled transcript. Another agent's door, Shortcuts
and a sender who is not the user keep the listed kinds only.

**Hearing.** Every ear is `SpeechListener`: the microphones of the Mac and the phone, Telegram, and any
file with sound in it (`SpeechListener.hear(fileAt:)`). `SpeechListener.recognizer` takes the first of
the languages the user set on the device (`Locale.preferredLanguages`) that Apple can hear,
`SpeechTranscriber` where it knows it and `DictationTranscriber` where only that one does. What
recognition was unsure of comes once with the words (`SpeechUtterance.doubts`; from the phone,
`Turn.beside`, which also says when its pictures were taken). Telegram's `voice` is speech; its `audio`
and video are files, and with transcription on the words heard in them come beside the name and path.
When the user corrects dictation, the corrected words stand alone. The clip keeps the original
recognition. Live and in history, doubts omit the edited segments and any alternatives for a phrase
that includes them. With no edit ranges, only speech known to be unchanged can carry doubts.

**Speaking.** Both devices use the system sentence tokenizer on settled words. While the last
paragraph grows, unfinished markup stays out and its last sentence waits for the next one or the
end of the passage. With a voice of the Mac's own, `ReadingVoice` tells the language of each sentence from
the sentence: one in a language the chosen voice does not speak is said by the best voice the Mac has
for it, and one too short to tell stays in the voice before it. An OpenAI voice, and the phone, say
every sentence with the one chosen voice. On the Mac, when a round keeps words before a call,
`TurnStreamEvent.proseKept` closes that stretch for `SpokenReading`. The transcript renders its
last sentence at once. The next stretch starts there. The reading stays open through the work,
so a cut still names the last phrase played through. Both devices compare rendered phrases with
spacing normalized and punctuation intact, including decimal points. A phone question joining
the turn carries the count and digest of the phrases kept before it in the saved row's `joinedAfter`.
The phone checks that prefix before starting there. A join earns no playback credit.
`TalkPlayback` counts each phrase occurrence only when it finishes. A spoken aside can
[return to the reading](ONE_DOOR.md#say) at the first unfinished sentence. An exact match
to one outstanding occurrence counts for both. Only full coverage completes the reading.

**One act on Telegram is one saying** (`TelegramSaying`). An album's parts join one claim
(`TelegramUpdateInbox.belonging`): when a poll ends inside an album Telegram is asked once more before
the claim begins, and a part that comes later joins the turn in progress. A comment sent with a
forward stands with it, and each reply brings the picture, file or voice note it answers. For a file the
agent sent in a smaller form, the claim keeps that copy's path and digest by Telegram message number.
Local quotes use the 50 MB send limit. Older claims without that evidence supply no local copy. An edit corrects
the claim while its turn has not begun; afterwards it arrives as the user's correction with the words
as they were read before. A place, a contact and a sticker are read, and what could not be read is said
(`TelegramSaying.unread`). Fetching and hearing begin at the claim (`TelegramThings`). Speech may be as
large as Telegram lets a bot fetch (20 MB), any other file 10 MB; one over its limit is named and not
fetched.

**What a message hands over is never the user's words.** A forwarded Telegram message, whoever wrote it
first, the message or part of one a reply answers and a message shared in Slack are read apart
(`TelegramSaying`, `SlackInboundShare`) and travel beside the words as
what the user hands over (`InHand.handed`): quoted, each
part with its writer and Telegram ID when known, every line marked. The saved row holds only what the user wrote, so nothing of
others is remembered as the user's or read as their ask; commands, a handoff, a mention and the memory
query count only in the user's own words. A retry brings what was handed over again. Even a forward or share sent alone
uses the turn's existing [Trust and user settings](ONE_DOOR.md#authority-and-receipts).
The markings survive a join. Plain pasted text stands as the user's own.

### What the body has ready

A turn that opens on a [piece of work](INTENTIONS.md#a-piece-opens-already-looked-at) starts with that
piece's last looks checked by the body (`WorkLooks`). A turn the piece woke itself waits for them
before its first model request, where they stand among its notes; one the user opened carries them into
the first request made after they are ready.

When the user speaks again in a conversation, the body glances at
[what the answers there still hold](EXPERIENCE.md#what-an-answer-stood-on) (`AnswerGround`)
while the context is prepared, and the first model request waits for it: the things of the last two that stood
on something. Other agents' sessions stay out of it: [ongoing work](agent-communication.md#ongoing-work) says what moved there.
An unchanged stamp or a complete read with no news adds no words. A changed picture offers
its original look without comparing pixels or running OCR. Up to six changed or uncertain sources
bring one line each: the read-only call, that it changed, its time, scope and the held name the new reading opens by. A missing call, failed check or incomplete
read speaks only for that source. A web page from the preceding answer brings its address and
read time without a network request. A steered turn gets none of this, an answer someone the user has not vouched for steered brings
none, and a piece's own conversation has its looks instead. It stands among that turn's notes, before
the message, and never joins the history.

## 2. The user message becomes durable

`TurnRunner` owns turn acceptance and transcript writes. The typed arrival distinguishes visible
transcript input from hidden control or work input. `TurnCheckpointWriter` attempts to save
[continuation evidence](TURN_RESILIENCE.md#process-continuation), including
[what recall showed](MEMORY_SYSTEM_MAP.md#what-use-teaches). The transcript owns conversation rows. The
[experience record](EXPERIENCE.md) owns `heard`, `answer` and their outcomes. A durable input, a
generated answer and acceptance by the delivery destination are three observations.

The admitting surface binds [who spoke](EXPERIENCE.md#who-spoke) to the words on the held turn. A
queued or resumed visible input reads `metadata.attribution` from its own transcript row, a hidden one
carries it in `TurnCheckpoint.HiddenInput`, and a regeneration carries the original message's.
`AfterTurnOrigin` takes that evidence to the saved `CognitiveMomentTurn` used by both the live judgment
and `memory_held`.

## 3. NativeAgent prepares the working set in parallel

`TurnEngine` reads the admitted model and route, persona, context, attachments, queue and available
actions. What depends on nothing else starts at once: the conversation with the life around it, the
turn's facts, the agent's private choice, the user's core facts, the intentions, the action catalog,
the body and the query's readings. The packet waits only for what it is chosen by. A message is looked up
by its own words alone, weighed by how rarely each was ever said (`ChatHistoryIndex.telling`): one that says next
to nothing by itself ("do it") brings nothing, since the conversation it belongs to is already there. A thought whose
subject is worked out is looked up by that subject alone. Up to three memories come, each [near the message and nearer than it usually is](MEMORY_SYSTEM_MAP.md#what-comes-at-the-opening), and none that
already stands in the conversation the turn holds, so the held boundary is found first.
If the permission to recall changes meanwhile, what was read under it is dropped and read again. A
cancelled opening cancels these reads and waits for them to end; an embedding is shared by whoever asked
for the same words and kept for the next ask. [`NativeContextFlowRuntime`](INTERNAL_WORKINGS.md#what-fluid-context-means-across-the-system) supplies the active packet and
its generation, and `context.expand` reads offered pointers from the generation held for the turn. The
context is prepared once; later rounds add only their own calls and results, and recall that
[comes to mind during the work](MEMORY_SYSTEM_MAP.md#recall-into-a-turn).

### The opening begins while the user writes

One opening is held for each conversation someone is writing in (`HeldOpenings`,
`engine.openings.hold(words, in:, surface:)`, one entry for every door): from the first key, the first
dictated sound, the press of the Mac's voice key, the phone's voice line opening or the moment a
Telegram message has its conversation. It brings the conversation to now, has the moment's reads stand
ready and opens the connection to the provider, and each time the words rest it finds their place among
the memories. What it read stands with its own owner, so the turn asks as it always does and only what
the final words changed is done again. It writes no record and takes no act. What the resting words name
goes back to the window they are typed in, for its card (`NamedThing`,
the Presence card); the line the card showed travels with the send
and is told to the agent as the body's reading, never as something the user did (`Turn.cardShownLine`).
It ends when the draft is sent, emptied or left and when its conversation is sent to, cleared or archived
from the window. Each provider address is opened once at a time and counts as open only when it answered
(`OpenedConnections`).

`TurnRunner` starts the shared `LazyContextBox` while the program opens for turns verified by
`isUsersTurn` or of user origin. Other turns prepare on demand. A fresh recall or app effect can read
that same prepared context before any model call.

### Work and the day

On a verified user message the intentions section includes open
[Desk questions](INTENTIONS.md#the-agents-words-for-it) for the agent to compare with the message;
reading them leaves them held. A turn in a piece of work's own conversation opens with that piece's live
steps, and what is shown there is left out of the intention rows and of resident-work atoms. The
[work glance](agent-communication.md#ongoing-work) opens with what is moving now and who has it, reads local owner evidence,
starts no external session client, and gives verified peers only the work linked to this conversation. The agent's queue shows
what is due, on its own and trusted agents' turns also what is the agent's move now, what stopped and what comes due today, and
counts the rest beside a line it shows; the mind stream sees it whole. With no line to show, the section is left out.

The home news beside it says only what changed since the agent looked, what waits on the user, what is the agent's own and
what could not be read; with none of these it says nothing. The day itself is [Home Today](ONE_DOOR.md#one-door-every-action), which
the [standing words on notes](#the-notes-and-the-message) name.
`UserTurnStamp` returns the preceding instant in the same edit that records this message. The turn holds that instant for both
the gap cue and Home Today, so a message at another door cannot shift the start during the read.

### What the agent can do for this ask

That comes from its life first:
[what asks like it used and what its latest asks used](HABITS.md#h3--keep-what-repeats-not-what-happened-once),
with how the last such ask went. Beside it, one line, "Near this ask"
(`AppActions.comesToMind`), names only what [the hand](ONE_DOOR.md#finding-and-the-hand) does not hold: the IDs of up to three
actions that match better than anything the hand holds, and up to two pages that stand apart by meaning, as
`{"page":"trust","item":"copies"}` for a matching item or the page alone. `find` opens an action's form and `page.show` takes a page's
address. An ask whose best match is in the hand gets no action here. Alongside the catalog read, ranking reuses
recall's exact query passages under the same model, instruction and epoch, embedding only missing passages.
`Met` credits an action only when the whole offered line reaches the model.

Pages and actions share the index `find` uses. An action comes forward when it stands apart by meaning
past the best that chance gives for the size of the catalog, when the ask names its ID, when the ask
names its page and another word of the action, or when it names a contact, a conversation label or a helper
that action serves. What is named here is not named again in the authored ability listing, unless its row
there carries a last run that did not succeed. The choice is traced as `context.parts`; a ranking failure
is traced as `context.parts.unavailable` and the turn goes on.

`ChatSessionScratch` holds the conversation's private working choice. `chat.working_memory` takes up to
`ChatSessionScratch.workingMemoryLimit` characters and clears on empty text. One that cannot be read is
said to be unknown.

### Recall unavailability

`TurnEngine` applies the cross-conversation recall policy before gathering. Active context preparation
errors fail the turn as context-load errors. If optional recall cannot be read, the turn names each
unavailable source with its cause and goes on with the rest. The recall trace tells an unavailable
semantic query, user core, direct recall or REM pins from a successful empty selection.

If the Desk, or the profile name a waiting step needs, cannot be read, the intentions are withheld, the
turn says so, and the trace carries `desk.intentions.unavailable` or
`desk.intentions.person_name.unavailable`. A checked missing name uses "the user."

## 4. The provider request is assembled

`TurnStem` opens the selected program and `TurnEngine` runs its effects. `Resources/abilities/turn.js` uses `step`, `stable` and `dynamic` to build the
first model request from the stable persona (composed from
[the self the agent holds in mind](AGENT_IS_THE_APP.md#the-self)) and pins, and the dynamic context,
recall and current moment. A [quiet thought](SURPRISE.md) or [unchanged repeat read](INTENTIONS.md#repeating-reads) can end on CPU. The history is
[one lineage](conversation-context-history.md#the-users-conversations-are-one-lineage), which owns whole
and one-line moments and who may see them. Replay and recall strip protocol debris from saved
assistant prose; stored transcripts keep their words.

A turn holds what it was opened with. Whether a room is the agent's own is asked again between rounds,
before anything new is brought in: once trust is taken back or "Remember across conversations" is off,
nothing more comes in from elsewhere, and what the turn was already given stands until it ends.

`TurnEngine` adds its current-turn facts and the reasons that reached the turn. Among them:

- **The answer will be heard** (`Turn.answerIsHeard`), said by the door that speaks it: the phone's voice
  key, and the Mac for words spoken there while **Read replies aloud** will read the answer.
  The agent leads with the answer or one assumption worth correcting in a short sentence, starts
  work silently when neither helps and leaves details in writing. Before a call, `proseKept`
  releases the committed sentence on [both devices](mobile_companion.md). Telegram
  answers in writing, to a voice note too. Where a spoken answer was cut short comes with the user's next
  words (`TurnRows.heardTo`), one line above them (`HeardTo.toldAbove`), live, in steering and in history.
  Finishing first clears the phone’s pending cut. Only the interrupting spoken question can
  offer a return, while the same complete answer fits in the turn’s history.
- **What pays for thinking** (`PlanUse`). Requested readings and evidence on calls meet by sign-in
  and field. Each field keeps its own date until replaced, explicitly cleared or expired. A partial
  reply leaves other fields alone. A failed check says so alongside the dated evidence. A window
  leaves at reset. A grant shows when it expires or expired. A full window, a successful answer,
  available credits and enabled extra usage all leave payment unknown. Only explicit paid use puts
  a line in ongoing activity. OpenRouter's reported cost belongs to that call.
  Providers and Diagnostics show current sign-ins, with one ChatGPT account for direct and Codex CLI access.
  The Chat model picker previews the work sharing the chosen account, including helpers that follow Chat.
  A direct turn hears of an account only once a standing window is nine tenths used, with the matching `find` call.
  A named usage question brings the account's [held evidence](EXPERIENCE.md#what-an-answer-stood-on).
  Exact balances, costs and reset grants stay out of shared conversations. These observations never
  select, hold or pace work.
- **A draft the user edited** (`TurnRows.draftRevision`) travels with that message. The same
  `DraftRevision.comparison` puts the two passages above the edited text when the message opens a
  turn or joins one. A restart reads the opening row or replays the joined reading in its checkpoint.
  Each edit stands on its own. Draft text in Revise cannot trigger a Mac control handoff.

Provider output or an accepted silent round earns delivery credit for the context a turn was given. A turn
that finishes on gathered context alone earns none.

### The notes and the message

What a turn is given beside its conversation is the agent's own notes, and they hold only what is new or waits on someone. What
stays the same from turn to turn stands in the stable text instead: the picture of the user, and `TurnEngine.notesLaw`, which says
what the notes are, where everything else is opened and when the agent raises its own work. On routes with `userLeadingBlock` one place
(`SessionRequestMessages.seed`) puts the notes between an opening and a closing mark, and the message the turn answers comes after
the closing mark, last and alone. Evidence brought at the opening stands among the notes. Earlier messages are never quoted there: they
come back through recall, each with its pointer, or `chat.search`. Earlier turns' calls stand in the history as their settled line. The
ChatGPT sign-in route sends the message as its own input.

### How prompt caching reduces token cost

The shipped turn keeps stable persona and pins apart from the changing turn context, and a conversation
keeps the ones it opened with while its provider still holds them (`OpenedSelf`). Cache handling belongs
to the selected adapter; [a moment's context is sent once](conversation-context-history.md#a-moments-context-is-sent-once)
owns what goes where, including the ChatGPT sign-in route, whose cache reuses only an earlier request's
whole input. On a turn at the user's door the chat call, built once per round, carries the lineage's key as
its cache scope (`LLMCall.cacheScope`), so measurement, send, provider caching and whole-request replay
follow the user across chats. The ChatGPT sign-in route scopes that key to the admitted provider
and model, so a room can change models without sharing their caches.

Every round sends the whole request, hundreds of kilobytes in a long conversation, and the model starts
only once it has arrived. `HTTPProviderProfile.outgoing` is the form a route sends it in: the ChatGPT
sign-in route sends zstd (`CompressedRequest.swift`, with the vendored compressor in `Modules/NativeAgentCore/Sources/CZstd`), the
others plain JSON. `llm.call` records the size before compression, `provider.httpRequestStarted` the bytes on
the wire.

`SentConversation` holds the last request sent for each Gemini API conversation, or lineage. A new turn can
start with that request and reply, byte for byte, when the current history accounts for every cached row and
the whole encoded reply; where history differs, only a verified prefix is reused. Agreement is judged on the
history's own rows, before provider signatures are added. Replayed bytes must fit within twice the fresh
history's and within the model's whole window. Each prefix is read from its file under the data root's
`providers/sent/`: a missing one starts fresh, an unreadable one reports a replay error and stays on disk.
Settlement saves the new prefix atomically and keeps the root's eight newest.

### The model's own thinking

A turn keeps the model's thinking from one round to the next. A thought belongs to its message: the decoder
hands over each reasoning item as the provider wrote it (`LLMMessageStreamEvent.reasoning`), `RoundThoughts`
keeps the reply's thoughts, words and calls in the order they came, and the assistant message carries each
thought as an `LLMContentBlock` with the route and model it came from. The same route and model gets it back
in its place; every other encoder leaves it out. Its characters count when the request is fitted to the
model's limit, not when the turn decides how much history to hold. It is never shown, written to the
transcript or checkpoint, or put in a copied diagnostic, and a resumed turn goes on without it. A reply that
is cut by an arrival or thrown away keeps none.

Where the provider would write a summary of the thinking for a reader, the request says to leave it out: Claude is asked
with `display: "omitted"`, so its first word follows the end of its thinking. A thinking block then has a signature and
no words, and goes back exactly so. Its events still arrive, and each one is movement.

- OpenAI Responses, on the ChatGPT sign-in and the API key: requests ask for `reasoning.encrypted_content`
  with `store` false, and each item goes back without its id.
- Claude: a thinking block is valid only behind the exact system, tools and earlier messages it was written
  after. Each thought carries the digest of what was sent before it (`ReasoningThread`, thinking and cache
  markers left out). `AnthropicConversation` encodes each ordinary block once. The digest, the request
  writer and the receipt use those bytes. The writer inserts cache marks only on the wire. Thoughts go back from the
  newest to the oldest while each still agrees; the first that does not is left out with every older one, so
  the run has no gap. Whatever changes an earlier message needs no rule of its own: the digest stops agreeing.
- Chat Completions routes (`ChatReasoningReplay`): DeepSeek and Moonshot take plain `reasoning_content`.
  OpenRouter's `reasoning_details` and Gemini's call signatures follow the same digest rule as Claude.
  DeepSeek requires `reasoning_content` on every assistant row while tools and thinking are on, so a row that
  holds no thought carries an empty string.

If a provider still answers HTTP 400 about a thought, `HTTPStreamTransport` sends that request once more
without any, the turn drops them from its conversation, and `provider.thoughtsRefused` records it. `llm.call`
carries `reasoningItemsSent`, `reasoningItemsLeftOut` and, where the provider reports it,
`reasoningOutputTokens`.

### Measuring the work before the model

`ModelRoundKernel` prepares provider messages and counts fixed content once per candidate.
`SessionRequestFit` measures [history and result replacements](conversation-context-history.md#the-conversation-is-held)
before saving handles. `TurnToolResultPointers` enforces the [physical limit](TURN_RESILIENCE.md#8-conversation-tail-and-result-pointers).
The final check always runs, on those exact messages, thoughts included, against the route's usage receipt,
output allowance and physical limit; `pointerChecks` on `context.request.fit` counts only the preliminary
measurements before it. A result is named by its message and block, never by its call's id. One too small to
shorten is never saved, and one whose handle cannot be saved stays whole, counted as `unsavedBodies` on
`context.tool_result.pointer`.

`WireBody` encodes the request once and compares the tools, system, settings and item digests in memory.
`llm.call` keeps the request size and first difference. Doctor compares prefix message digests across turns.
The receipt leaves out opening words, the extra message samples, wire item list, byte ladder and member offsets.
The usage receipt holds the characters and picture tokens the final check measured (`LLMCall.measured`).

Before the first model call, authored `app` calls share the room left by the opening request, including its
pictures and output allowance. After a model call, both the main turn and standing bots count the whole
assistant message, including reasoning and tool arguments, before admitting more pictures.

A picture is counted apart from text. `LLMMessage.pictureTokens` counts each by its own size in the model's
patches (`PictureLimit.tokens`), and one whose size cannot be read costs the most a picture can. The usage
receipt keeps the pictures' share, so the density it teaches is the density of text. `LocalToolImage` encodes a
picture as progressive JPEG at quality 0.5. `TurnPictures` keeps every picture a turn took as it was sent until
they pass 4 MB of base64 (every round sends them all again, and a megabyte costs about a second) or 90
pictures; then the oldest ones the model already answered after go together, down to 2 MB or 45, so the cached
prefix is rewritten once. On Anthropic and Responses routes, `ConversationWire` holds the encoded image
blocks for that turn. They leave with the pixels, from the messages, the opening the request is rebuilt
from and the registry together, so a rebuilt request never brings one back. `context.pictures.released`
records the release.

### What the traces time

`history.opening` times the conversation whole and `history.join` how long the turn waited for it. Inside it,
`history.weave.*` names what the life around it cost: this room's rows (`own`), bringing the other
conversations to now (`read`), whom the user trusts and what they are called (`trust`), what their moments
come to here (`moments`) and putting the list in order (`order`). `history.prompt` counts the primary
transcript; `history.prompt.bytesRead` is what this turn read of it, zero when it already stood.
`context.episodic` (the private choice), `memory.user_core` and `context.body` time the reads beside it,
`context.episodic.join` the wait for the choice and `context.opening.join` the wait for the reads together. What settled here or elsewhere between rounds is
`context.moments`. Repeated stage durations add before conversion to milliseconds; `stageCount` counts
distinct names in `stageMs`.

`provider.requestStarted` is route dispatch and `provider.httpRequestStarted` the HTTP send that `ProviderWire`
emits. Join headers, first body bytes and the attempt's `llm.call` by request ID. A resend gets its own row.
Each call keeps the provider's dated allowance evidence for relaunch in its private detail. OpenRouter's
last reported cost in credits and own-key flag stay on that attempt, including a partial stream. Upstream
costs are separate and never added to the gateway charge. Missing transport evidence leaves that interval
unknown. `ttftMs` on `llm.call` is the time to the first word or the first piece of a call; thinking is neither.
The lifecycle records `sinceArrivalMs` from the turn's arrival. `provider.firstDelta` marks the first model
text, which can open a call. `surface.outputEnqueued` marks the first readable words sent to the surface and
`surface.lastWord` the last. Blank text claims neither. The last word is settled once, however the turn
ended, and carries the time that word went out; an answer that streamed nothing is its own first and last word.
The glance and recall check delivery against the same opening. The request snapshot, `assembly.stage` and
independent delivery records run alongside dispatch on the turn's bookkeeping, which settlement joins.

### Spoken timing

`SpokenExchange` measures a live question on the speaking device's continuous clock. The microphone
tap anchors the last timed word's estimated end. The steps are pause detection or release, final
words, outgoing submission, first reply text, first playable phrase and first playback start.
The last interval ends at the player's start signal. The phone's acceptance cue is separate.
The route's delay and what the user heard remain unknown. A missing step has no duration.

The phone sends durations in `phone.talk`. For a spoken turn read on the Mac, `mac.talk` records
them once at first playback or when the reading ends without it. Both report milliseconds in
`ms`. Capture instants stay local to the live exchange and out of saved speech.

## 5. The model answers or requests a tool

`ModelRoundKernel` streams the selected provider through its `ToolCallCodec`. `TurnEngine+StemModelRound.swift` feeds the
round to `TurnProgram`. `TurnEngine+StemEffects.swift` runs the queued effects. `ToolDispatcher` exposes `app` as the only
always-on tool; the [one-door contract](ONE_DOOR.md) owns input binding, Trust, batches and results.
`ChatToolDispatchTracer` keeps completion evidence and projects the provider view.

The kernel checks each unfinished tool input as it streams. Past twice the
[largest source a part may hold](skill_manifest_spec.md) (room for its JSON escapes), an input no action could
accept, it leaves that stream before dispatch and discards that round's proposals. Held text with an open
named call is checked in steps of at least 1 KiB past that. The budget applies to a draft, whatever the time,
prose or work in flight; [the one correction](TURN_RESILIENCE.md#4-provider-liveness) travels in the turn log.

When someone is waiting, the first reply carries words beside its first calls: what the agent already knows or
thinks and what it is about to check. Those words open the answer and are never it. Words count as the answer
only after the last look and the last arrival (`TurnStem.answered`). A call that read on after its change is
a look too (`TurnEngine.leavesReading`), and so is any act beyond the agent's own keeping
(`TurnEngine.leavesTelling`), since what was said before a write is not what came of it. A turn that
comes back empty, before its first step or after its last, is asked once (`TurnObservation.unanswered`) before the
empty round is a failure.

The shipped program says a round's closing words when its last result carries [`say`](ONE_DOOR.md#say), the
reply came whole and no message arrived. A single script’s exact limits stay beside that result in the journal.
Only a matching stream and end from that step carry them into the whole saved reply, also on replay.

### The `result` event

Each result carries its call's identity, outcome and any `waiting` state. `TurnEngine.effect` reads what the
call [did](ONE_DOOR.md) from its receipt. The `effect` is `read` when all the acts looked, `part` when a part
ran, or `write` or `irreversible` when something was kept, sent or changed.

`did.operations` holds the first 32 bound actions of **this call** in completion order. `did.truncated` says
whether more ran in this call. A batch, script, ability or follow-up read keeps the outer invocation ID even
when a child has its own ID. Before-run refusals, answers that only wait on the user and journal answers
that skip dispatch add no row.

The first result also carries `round.operations` in completion order across all calls, including independent
automatic reads and operations with no matching call. Independent reads and rows without a known parent
each have a separate limit of 32. `round.truncated` says whether the list omits any rows. The turn log saves each row once.
Step and nerves see the same round on replay. Older events keep the `did` they recorded and have no `round`.

| Field of an operation | What it holds |
|---|---|
| `parent` | Zero-based position of the result in this dispatch round, `automatic` for a body read outside a call, or `unknown` when no result matches |
| `order` | Zero-based position among retained operations in completion order across the round |
| `automatic` | True for automatic reads, including a follow-up inside a call |
| `action`, `status` | The catalog ID and `succeeded`, `failed` or `uncertain`. Unknown effects, or a throw after the action began, are uncertain |
| `effect` | `read` for a successful bound read. Otherwise the settled receipt gives `write` or `irreversible` for actual or partial effects, or effects unstated on success |
| `target` | An opaque token, within the turn, for the page and its declared subject values, or its `id` (else its `kind`); case and outer space ignored |
| `version` | The revision the answer names: top-level `version`, else a save's `candidate_digest` or a document's `content_digest`, else the `version` of the `source` it read |
| `delivery` | The owner's word for a send: `answered`, `delivered`, `queued`, `held`, `unconfirmed`, `failed` |
| `expects_reply` | The caller's stated intent for a send, when the call stated it |

### Before an act runs

**It meets how its file stands** (`FileStanding.swift`). Before a call that changes a file runs, the agent has one
look at the files it names, including [literal command paths](EXPERIENCE.md#what-an-act-keeps) and a script's named files.
A window can name a file by an absolute path or file URL, given as text or a URL object.
A bare title alone cannot identify a file. A file action is held once when a window
holds unsaved changes to the file or can't say whether it does, when another process still has it open for writing,
or when it changed since the agent last read it in this conversation. A read, a send or a command is never held: the
fact stands beside its answer. After a write, the agent reports whether the window still shows the old text,
matches the new file contents or could not be checked. Without comparable file text the result is unknown. Each fact is told once a turn. Files with nothing to report
go unmentioned. Every app that owns a window is asked at the same time, for at most 0.3 s. An app that doesn't
answer or doesn't name its file says nothing. `act.standing` records how long each look took. Closing
words written with a call are not said when such a fact came back beside it.

**It meets what the agent remembers** (`TurnEngine+MetAct.swift`). What the agent wrote in a call that changes
something (its action and arguments, or the script's text) meets its standing agreements, corrections, preferences
and instructions; what it wrote beside the act's own name meets the lessons it learned about that act. All are
measured among everything the agent remembers, through the same eligibility and semantic scoring as mid-task recall.
That measurement settles the choice without ranking or packing a context packet.
The one nearest over the round's calls counts when it stands past the best that
chance gives and never under three standard deviations. It holds nothing, a send or a final act included: the
call runs, and the memory stands beside its answer. Only delivery of that reminder to the model lets a later
act count as made with the lesson. A memory that met one call meets nothing else this turn, and neither does one already in front of the agent. A read, the
agent's own keeping (its memory, Desk and own state), a call with nothing it can be weighed against and a mind whose
embedding model is not loaded never wait. The round's log row
keeps `met`, so a resumed turn decides the same. `mind.met_act` says which memory met which acts and how far past the bar
(`beside`). The user sees only the work line.

**It meets the program's nerves**: functions in an object named `nerves`. After each step the runtime hands every nerve
its own copy of `seen` and the event, and takes back optional `seen`, `notebook` settings, a `note` and `before`
words. Notebook settings are written with the step's effects, and a note joins the next model call as its own
paragraph. On a `model` event with calls, `before` words hold the whole round, each selected call settling as a
before-run refusal; the turn log keeps the decision, and a round that matches one of the last 32 held (a digest of
call names and inputs) goes through. A nerve that throws is the program throwing, named by nerve and event, and
[recovers like any throwing step](TURN_RESILIENCE.md#turn-program-failure).

An attached Desk continuation commits admission before dispatch. A refused proposal leaves the prior pending
effects intact, including an earlier pending call whose identity it would have reused, and the rest is ready to
return when Desk admits it.

### The dispatch

A direct answer can finish after one provider call. `TurnEngine+ToolLoop.swift` handles action requests.

1. Resolve the `app` action and its underlying dispatch identity.
2. Check current Trust policy, origin, file scope and domain requirements.
3. Execute, refuse or wait for an exact approval.
4. Return the result and available outcome evidence to the model.

See [authority](ONE_DOOR.md#authority-and-receipts) for Full Mac and
`PeerTurnEffectPolicy` for peer turns.

Each action reads an instant with its explicit offset. The live result renders whole UTC instants with the
Mac's current offset, and a script the agent sends is handed the same, so a time reads one way in both. A saved ability gets the original. Live and resumed turns use the same [compact receipt](ONE_DOOR.md#what-a-call-answers).
Traces and dispatch records keep the original.

In a read round, adjacent independent calls can run up to four at a time. A step name or closing words leave
that choice alone. Results return in proposal order. Helpers run one call at a time. Eligible calls are a
standalone `find`, a single core or file-ops read, `calendar.upcoming`, `reminders.due_today` with its bundled
`due-reminders` part, or a certified bundled read (`mail.recent`, `mail.search`, `messages.recent`, `notes.search`).
If the round includes a page, script or ordered batch, the calls run one at a time. A file read that may draw
pictures runs alone. So does `git_diff`, in a sandbox that denies repository writes and with Git's optional locks off.

Follow `TurnEngine+DispatchSettlement.swift` for cancellation and each call's
[watch and declared time](TURN_RESILIENCE.md#3-tool-dispatch-deadline). The loop also handles
malformed-call feedback. Explicit refusal and Stop receipts keep their typed outcomes even when an error field explains
them. A result's failure bit (`tool_result_is_error`) never invents a status or replaces the owner's status or remedy,
and an empty error string alone establishes no failure. An identical call claimed by a decided approval returns the
inbox-owned execution classification: approval does not turn a failed, timed-out or unknown execution into success. A
result records what its owner observed; it does not establish an unverified external effect.

### Results and what is kept of them

`ChatToolDispatchTracer` applies the [disk retention limit](runtime-storage-limits.md#results-pictures-and-files)
before bounding the provider view. The steps of one `actions` call share one answer's room, 48,000 bytes, and a read that does not fit keeps
its place in `next_call`. `ProviderToolResultPage` and `ProviderToolResultRecoveryStore` own this boundary for every
tool, dispatch preview and context-overflow pointer, in the engine root's `tool_results/` (0700, files 0600). Parsed
values are redacted by structure, then the text. Strict parts keep journaled answers privately for replay.

`shell.run` and `shell.bash` keep 256 KiB per stream, marking longer output `truncated: true` with an elision between the
first 64 and last 192 KiB. They return `exit_code`, name any `signal` and explain failures when stderr identifies missing
developer tools. A direct conversation call yields at thirty seconds or the shorter requested `timeout_seconds`. A program
or a call without a conversation keeps the requested wait (1–600 seconds, default 120). When the command is still running
after five seconds, the turn says whether any output has arrived. The wait ends only the call. The command
[goes on by itself](INTENTIONS.md#work-goes-on-until-it-is-what-was-asked) and its end comes back to the conversation.
A live step shows **Under way** while the effects remain unknown.

A bounded view names `result_handle`, `full_result_retained` and `next_call`; reading on follows that `next_call`, and no
read position is kept between calls. `result.page` reads the handle without running the action again, by page, raw text,
query or section (`ProviderToolResultRecoveryStore+Paging.swift`). A handle binds the full redacted reply's digest and
the original verdict. For eligible reads the handle also binds the paths of source
fields, so a later page can identify the words that reached the agent. Older handles
remain readable without that evidence. A turn an untrusted peer steers can read only handles its own conversation produced, or, with no
conversation, that turn itself; other turns read any. Script observation names use the same pager over the held value.
The handle holds the answer, not its source: when the answer said its source has more, paging carries `source_continues`
and never reads the source on. See [retention](runtime-storage-limits.md#results-pictures-and-files). An unavailable handle
offers a receipt check with its exact ID when there is one; without a receipt, inspect the affected state, and never repeat
a write to recover its output. A failed retention or an incomplete page reports its own failure, never a verdict about the
action's effects.

Every picture delivered through `LocalToolImage` is kept by its ID beside the saved results
([Runtime storage limits](runtime-storage-limits.md)), so it outlives its pixels leaving the provider's context, and the
turn. `reply.attach` can materialize any of them and choose its path for
[reply delivery](ONE_DOOR.md#the-agents-calls-land). `ReplyChoices` keeps the things shown in order, each with how much of
the reply was written before it and any chosen Make version, independent of shape, and tells the reply being written what stands (`TurnStreamEvent.shown`); the checkpoint
carries them, so a turn that resumes, stops or fails shows them at the same place. A turn an untrusted peer steers may
send only what was shown in this turn.

### Words as they stream

Words stream before tool calls too. A return holds closing words until it checks the asking chat.
Crossed drafts lose their files too. Private thoughts never take the turn’s place as speaker.
A tool round whose only text is placeholder tokens (each beginning with `_`) or has no letter or digit said
nothing, and the settled reply leaves it out. A round that wrote only a `_…_placeholder`, other `_`-led tokens or bare
tags where its call belongs is a malformed call: one format correction, then the turn's honest failure. When the provider
itself refused the reply, a call cut in the middle is that refusal's doing: the agent is told of the refusal, never asked
to correct a format, and a second refusal ends the turn as one. Both tool formats release prose up to a
possible marker or unfinished citation without reserving a fixed tail. Leading space alone starts no live
reply. Each parsed round records `provider.roundOutput` with `round`, `proseCharacters`
and `toolCallCount`, which describe provider output, not delivery.

On Anthropic `message_stop` with `max_tokens`, the stem keeps the visible prose, can dispatch complete proposals, and the
next round learns of the cutoff as `reply_output_limit`. On `refusal`, the trace records a failed call even with visible
refusal text, and its usage calibrates nothing. A spent run budget ends the turn with the output kept. The Claude
subscription request leaves out empty text blocks and messages with nothing else in them; saved rows are unchanged.

`ProviderRequestLifetime.asking` starts `Thinking` on every request. The first words
start `Writing the reply`. Headers, pings, empty thinking events, held protocol text and
streaming call inputs count as activity. `ProviderStreamGuard` forwards activity as `keepAlive`
at most once a second. `TurnEngine+StemModelRound.swift` traces movement
as `stream.tick` and publishes `TurnStreamEvent.writing` for activity beyond visible prose.

The current turn shows the action and byte count. Only the action travels to the turn
record, other conversations, Telegram progress and phone presence. A size change alone
neither republishes the list nor signals `turn.step`. Phone-originated work sends `notice`.
Mac work admitted to the [phone relay](device-sync.md#transport-architecture) sends
`kind: writing`. Only a terminal kind settles the bubble. See [provider liveness](TURN_RESILIENCE.md#4-provider-liveness)
for completion and network loss.

### The turn the user sees

`TurnPresentationReducer` pairs use and result by invocation or dispatch receipt ID.
It keeps running steps and the twelve latest finished ones in start order. Only acts
create steps. A wait, retry or notice changes the phase or words. Telegram and the phone
use `TurnPresentationReducer+Stream.swift`. The phone draws `presenceLine`.

- `TurnCardReadout` shows the running step and elapsed time. Only Stop, a pending approval
  or a block on the user takes precedence. Between steps `TurnFace.movementNoticeAfter`
  governs the quiet notice. Elapsed time alone never changes phase or outcome.
- `waiting_on_person` is terminal and reads as done when its approval ends. An
  [account hold](TURN_RESILIENCE.md#provider-liveness) leaves work open. Only a missing
  network path warrants the reconnect notice. Network sign-in refers to the connection.
- `TranscriptTurnLine` draws the Mac card across Simple, Advanced and HUD. The card and
  Work pane prefer the agent's step name. An unstarted withdrawal shows no effect.
  Work keeps result wording without a separate disposition and reports a known change
  even on a stopped or uncertain step.
- `TurnFace.answering` shows the in-flight model until settlement and stays out of the
  saved lifecycle. Delegation labels come from the agent-message argument. Unknown
  contacts get a generic label. Across rooms only title, phase and call names travel
  (`TurnCardReadout.movement`). See Mac projection.

### Calls written as text

Admission picks one call format from the model and the adapter. When both take native tools the agent sends structured
calls. Otherwise the agent uses text markers, including on Claude sign-ins, Codex CLI and OpenRouter models without
native tools. Instructions, fitting, dispatch, reading and replay share that choice. A failed request never tries the other
format. A completed native Anthropic round without structured calls also reads written markup in that same reply.
The stable marker instructions describe the call format and carry the full JSON input schema. The same policy
applies across providers. The changing catalog travels with the current user block. Text-only routes execute no calls.
The turn decides when to speak. In a calling reply any progress words precede one call block and the reply
ends at its closing marker. Otherwise the reply is the answer. On the text-marker wire an authored `app`
effect enters the next request as call markers paired with its result. In a result, only a `<` that opens one of the markers the
parser knows is written `\u003c`. Codex's child tools stay disabled. Only native OpenRouter calls require an endpoint
supporting tool parameters and repeat the whole `app` schema in stable instructions, since endpoints can drop schema parts.
Those calls send the tools and leave tool choice and parallel calling to the endpoint's defaults.

Pictures reach the request only when both the admitted model and the adapter take them. Otherwise the words stay with
an unseen picture reference before fitting. This includes Bedrock and DeepSeek models without picture input. A change
of model reopens the original attachments under the current Trust setting. A blocked or unreadable picture has its own
notice. For a message joining a turn, the receiving model determines picture size and visibility. Live reading
and replay use the same attachment IDs and the same path, area and movie time for a selection.
The Mac checks the exact attachment on its growing or saved message and verifies the marked file's
revision or digest before drawing. Answer again and Said read the saved question. A copy that is
missing, changed or unverifiable is reported. A newer version never supplies the frame.
For a held area, `Sight.look` draws the overview and detail from one decoded still or movie frame.
`MacChatFiles` keeps screen captures at source resolution. At send, `LocalToolImage` fits the original
once for the receiving model. For “What is this?” the pointer travels with the capture as fractions
of its clipped bounds. The model gets an open ring and top-left pixel coordinates at the fitted size,
or a notice that the pointer lay outside. The saved picture stays clean.
An image kept for a reply can reach the user even when the model cannot see it.

`ToolCallParser.swift` and `TextMarkerCodec.swift` read a call from what was written, not from how it was tagged: a tag only
supplies a name, and the JSON object after it is a call under that name (an offered tool, a registered action ID, or `app` when
no name resolves and the object carries `action`, `actions`, `page` or `find`). A call written under an action's own name is that
action through `app`, run through the same gates; only a name `app` has no action for is refused as not offered. Quoted examples
are ignored, code examples in an explanation stay answer text, and stray call debris is removed from reply prose. A malformed
argument body stays invalid and never becomes an empty call; malformed batches are refused. The model's own result markup is never
a call. A region that yields no call or holds an unquoted object that is not JSON gets one format correction, helpers included; a
violation in the round right after ends the turn with a provider failure.

The CLI adapters run the first closed call block and withhold later output. They read on to the provider's terminal event for its
usage, except that a turn without a token budget stops once 200 characters trail the block. A transport failure after the block
ends the drain, and the complete call settles as written.

## 6. The answer settles once

`TurnRunner` saves the transcript reply first. [Late dispatch receipts](TURN_RESILIENCE.md#tool-dispatch-deadline) settle separately through `TurnSettle`. The [experience record](EXPERIENCE.md#delivery-and-face) commits the answer
and the question's settlement together, including when the agent chooses silence. One `TerminalReason` gives the
trace kind and response state. The assistant row saves both reason and state. The caller waits for the
[Stop settlement](STOP.md) even if the work was cancelled, and a saved Mac send stopped before execution uses the same terminal
writer. When admission fails to persist, a Mac checkpoint resume discards its provisional intake; once the presentation lifecycle
is open, a transcript preparation failure settles it from saved proof, and without that proof the outcome stays unknown and the
checkpoint stays owed. The route owner handles delivery and its acknowledgment through the
[experience record](EXPERIENCE.md#delivery-and-face). Once the Mac settles the stream, refreshing the
conversation list and the personality documents can run alongside the next message.

When the program requests `after`, `TurnEngine` offers the exchange, answered or not, to the
[lived-moment owner](SUBCONSCIOUS.md#lived-moments). The after-turn judgment can affect memory, cares and
[promises](INTENTIONS.md#promises-the-agent-makes) by the recorded evidence, and a way of being the agent undertakes to the user
arrives in [its self](AGENT_IS_THE_APP.md#the-self) with them. Work the agent files itself enters My Queue through `queue.add`.

### Where a reply goes

The session owns live delivery through `SessionTurnDelivery`, attached at the shared structured turn boundary before preparation or
work. A mounted recipient (a Mac or phone stream, Telegram turn card or draft, Slack preview) registers for the exact data root,
session and run, and its lease can retire only that mount. Without one, the engine resolves the bound reply route through its surface
owner, or through `HumanConversationReader.readForSessionDelivery`, a bounded backward read of the conversation's recorded human
route. A missing row, malformed newer row or exhausted window never supplies a destination. Explicit human replies keep the stricter
latest-user-row rule in `read`.

`SessionConversation.checkedKind` exempts a declared `builder`, `agent` or `ephemeral` conversation, which has no human destination
and creates no delivery debt; unknown ownership or an unreadable index proves no exemption. Fresh messages, untaken arrivals, restart
resumes, Desk continuations and approval follow-ups all enter this boundary. If no recipient or route is available the turn keeps its
normal transcript settlement; absence is neither delivery nor a delivery failure. `turn.deliveryAttached` records the outcome, and the
[checkpoint](TURN_RESILIENCE.md#process-continuation) holds what is undelivered until the recorded route takes it.

Model output, network acceptance and a visible render are separate observations. Telegram's `surface.previewAccepted` records API
acceptance, and `surface.replyDeliveryStarted` precedes a phone send; neither is a render. Durable delivery owners record possible
creation before touching the wire, and missing acceptance never authorizes another post.

### Telegram and Slack

Telegram private chats use native drafts; Telegram groups and Slack grow an editable reply message and settle that same message with
the complete reply (`TelegramAssistantDeliveryDriver`, `SlackReplyPreview`). Unsent snapshots coalesce while a send is in flight. A
group preview alone cannot be resent as an answer. With no saved answer or owner, an interruption notice reports
uncertain preview delivery. Final delivery joins any admitted preview send so an older edit cannot overwrite the
answer. Slack redacts preview text before clipping, masks Slack tokens across saved reply parts, and checks current workspace and
allowlist policy at dispatch for previews, turn notices and final replies.

Words and files go in the reply's order, each once, through `TelegramAssistantDeliveryDriver` and `SlackReplyDriver`; a post
(`chat.post`, a notice) goes through the same two. A file's kept copy is checked against its own mark at the moment it is uploaded, and
each file keeps its own ending on its part (`CarriedFile`): taken, refused, or not confirmed. Refused needs proof, on Telegram the HTTP
status and the envelope agreeing on 400 or 413; anything else is not confirmed. A file that was refused, not confirmed, gone or changed
holds back no later word or file, is never sent again by itself, also after a restart, and is named in the reply. The reply ends as the
sum of its parts. Explicit file retry replaces its warning and keeps confirmed words. A refusal of words, of the bot or of the chat keeps the rest for `/retry resend`. A picture beyond Telegram's photo
limits goes as a file. When a file leads a Slack reply, the live preview is taken down, the journal keeps that step, and the words are
posted in their place.

A Telegram claim found after a restart is settled by what stands behind it. A run in flight, a resumable checkpoint or a damaged one
(`TurnRunner.hasReplyCheckpoint`) keeps it owed. With none of these and nothing sent, a turn of the agent's own is closed, and a message of
the user's is told in its chat that it was cut off and that `/retry` runs it again. It is not run again by itself, because work can have
gone out before the first checkpoint: an ability hears `message.arrived:telegram` first, and a turn whose checkpoint could not be written
still runs. The claim and its delivery obligation settle together. A stopped or failed turn keeps its spoken words: its saved row is an
incomplete reply carrying that `terminalState`, and a door that recovers it sends those words once, closed by its stop or failure words. The
turn never runs again.

**The user's retry** is three things, each bound to the conversation at that door, the original message and its requester (in a Telegram
private chat the chat; in Slack the discussion's own key).

- `/retry` continues only work proven interrupted: it ended stopped, failed or uncertain with no answer kept, no run in flight and no
  resumable checkpoint (in Slack, no saved answer or answer reservation). Active, waiting or resumable work stays with its
  owner, and a kept or finished answer is refused with the command that fits.
- `/retry resend` delivers a kept answer and may repeat an unconfirmed part; Telegram rechecks its run, requester, destination and binding
  inside the delivery lock. A Slack answer whose send was rejected waits on it: automatic recovery leaves it alone, it holds no place in the
  inbound journal's admission limit, and the command is admitted even when the journal is full.
- `/retry again` (or `/again`), in Telegram, deliberately repeats work that is not still active or held by its owner: the message replied
  to, else the latest.

In Telegram, sending the command as a reply names that message. Otherwise the target comes from this requester's durable claims in the
bound conversation; when several of them were interrupted, `/retry` lists them by time and kind (text, photo, voice, file), never by their
words, for the user to choose by replying. Quarantined claims and claims stopped by a restore are never candidates, and finding a kept answer
writes nothing.

### The phone

The joined producer supplies the words and terminal state used by live delivery and recovery
(`ICloudIncomingTurnForwarder+Delivery.swift`). For a terminal error without a saved reply, `iCloudBridge` must send or durably keep a
signed, publishable error envelope for the request, session and phone route before ingress finishes the request. The same ending is written
on the message it answers in the [conversation's zone](device-sync.md#one-conversation-everywhere). Error and Stop envelopes with
accumulated words mark their body `partialReply`; a settled phone turn cannot be reopened by a later snapshot.
