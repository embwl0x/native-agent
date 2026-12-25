# Intentions

Where the agent holds work it means to do, what brings that work back to it, how a piece of work goes on
until it is done, and which owner decides that a moment or a commitment has settled.

## Intention readiness

A change earns the agent a thought when it gives the agent a move toward something it holds.
Until that move is spent, answered or genuinely handed away, it belongs to the agent.
Free time makes the move possible and creates no reason of its own.

`DeskStep` holds the words, `when`, `until`, its [aim](#work-goes-on-until-it-is-what-was-asked), optional fixed `say` or carried `action`, and the
source and reply route. `MyQueue` interprets the step and uses the `DeskStore` revision
check to edit it. `AppToolExecutor` exposes `queue.add`, `queue.update`,
`queue.drop` and `queue.list`; a step is closed with `desk.close`. The Desk owns dependencies, closure, notes and archives.

`MyQueueReady` decides what is due. Home reads the between-turn decision and labels carried Desk
rows due for another look as held. Turn-triggered steps appear as waiting on Home until a matching
turn can take them. An invalid saved condition or unreadable evidence can report `unavailable`.
An unrecognized saved status string stays on its Desk item as unreadable and keeps the step from
running. A card-specific release must match the step's `after_card` condition. A non-string status fails the Desk read. Steps
restored from a prior life are shown as stopped.
A presence condition with no known transition stays `waiting`.

### Moments

| Moment | Owner and evidence |
|---|---|
| Calendar or Reminders | [One source time](#following-an-event-or-reminder) resolves to one ordinary `at`. |
| Once or recurring time | `MyQueueReady` reads `at`, and `IntentionClock` reads `every` against the step's filing and end; `MyQueueReady` supplies the declaration to `NativeCognitionRuntime`. |
| User presence or message | `MyQueueReady` checks a newer [presence transition](mobile_companion.md#where-the-user-is) or a matching user turn. Who filed the step and whose arrival satisfies it are separate: the user's next message brings back a promise to the user in the conversation where it is owed, and a step the agent filed for itself from its own unsteered thought on a turn `TurnRunner.isUsersTurn` verifies as the user's (local Mac chat, signed phone, the saved Telegram owner), in any conversation. A channel turn admitted by membership alone never brings it back. |
| News | An open topic is one of the things [someone is counting on](SUBCONSCIOUS.md#what-someone-is-counting-on): what comes in with words is held against all of them at once, and one question to the agent's own model says whether it ends or breaks the wait, in which words. A wait listens from its filing or its last handled occurrence: what came in since then and could not be asked about is taken up at opening, when the embedder or the model returns and after the next one that succeeds, up to seven days back. `MyQueue` writes the matching condition's release note, with those words and the record they came from, under the revision check. The happening's peers and steering go into the step, as in a [causal release](#declared-pursuit-waits): a trusted agent's words are the agent's own reading, and an untrusted agent's words never release fixed speech or an act that writes. |
| Body signal | `PartWakeCoordinator` routes observed signals and shares the file watch index with open intentions. `MyQueue` ties the release to the exact filed condition. See the [wake vocabulary](skill_manifest_spec.md#wake-signals). |
| Now | A step with neither `when` nor `wait_for` is due as soon as the turn that asked for it has ended and the Desk lets it proceed. |
| After a card | `MyQueueReady` checks the exact card's completion evidence. |

For a timed reminder the user requested with fixed words and no action, the agent files one
matter when due. Filing rechecks admission at the Desk revision, including any change of time.
The alert can ring during a turn. The conversation takes its copy in due order
through its own admission. Each destination keeps its own receipt. Opening an alert leaves
the transcript copy owed. The alert gives the due time without the message text, and the
matter records when it arrived. Other fixed speech keeps its filing and post together.

A new step defaults to `standing` for a rhythm and `once` otherwise. On `queue.update`,
omitting `until` keeps the saved end, even when the timing changes. `until:null` restores
the default for the resulting timing. The receipt previews up to three times before the
end of a rhythm, only one for `once`.

After sleep a rhythm brings back the latest intended occurrence before the step expires.
A repeated local minute counts once. For a queue rhythm that follows local time, moving the Mac
to another zone cannot repeat an accepted date and time. Intervals and fixed instants keep their
absolute timing. Home shows the next time once the clock accepts
the current occurrence. The step’s own end closes it as expired. Today shows an
outstanding time beside the next one.

A news or signal release is consumed only by a note recorded against an occurrence: the habit run
or speech settled for it, or the moment posted for it (`MyQueue.consumeRelease` notes the exact
release the moment's occurrence names, on its first post and on every retry, before the moment
is settled). Releases are consumed through that occurrence's time; a later release shown
in the same moment comes back in its own. Any other note on the item leaves a release pending.

`queue.add` and `queue.update` check a new `file.changed:<path>` watch before filing it. This includes
clearing a causal wait or extending an expired step when that brings its file condition back into use.
The agent's save or enable of an active ability with a file wake uses the same check. The call returns
`file_watches` with the path and coverage after the Desk or ability catalog adopts the subscription.
Failure returns the reason and accepted input in that call, with the saved declaration if filing already
succeeded. The user's direct keep can proceed while its wake source is unavailable. A checked missing
path with an armed ancestor reports `waiting_for_path` and wakes on creation. Saved declarations use
the same [file source](SENSES.md#live-news-and-provenance) when rearmed.

When a question is asked again, an `after_card` step follows the [replacement card](EXPERIENCE.md).
If the link is missing or loops back, the step waits for evidence of the answer.
A card continuation is offered an `after_card` step only while the Desk lets it proceed and it
has not ended; otherwise the card releases it to MY QUEUE, whose readiness brings it back. An
`after_card` step offered to a card continuation stays on the Desk until the receiving turn
acknowledges the handoff. `MyQueue` closes the offered revision. An inline refusal leaves the
step for **Try again**. A chat-tool approval refused before admission leaves its reporting turn
pending for reconciliation. An uncertain outcome holds the step for review without replay.

`NativeCognitionRuntime` rechecks readiness just before admission. A step that needs judgment
posts a due `moment` per occurrence, addressed to the work's own conversation. Its short
heading stays within 280 characters. The same record keeps any remaining task text, including
the handle, separately from the receipt budget. The return reads the
admitted words once; when the item's words changed after the moment was made, the return opens on the
words as they are now. Scheduled recall can use the whole task without the heading.

Work carries the narrowest reach of everything that made it. A step keeps the file limits and steering of
the turn that filed it, whether by `queue.add`, `desk.add` or a stopped run, and whatever wakes it adds its own: the
happening, row, Desk item, news or ended step that answered a wait, and the job or contact that came back.
File limits intersect, peers add up, and `MyQueue.narrow` keeps the result on the step before the turn runs,
so what that turn files and what comes after it stay inside it.

### Watching a read

A watch belongs to the step on the Desk. For example, a change to one list at an address can come
back for judgment in one call.

```json
{"action":"queue.add","args":{"text":"Tell me which editions appeared","when":"every 2 hours","action":{"action":"web.read","args":{"url":"https://example.org/catalog.json"},"watch":["text.editions"]}}}
```

`action.watch` names the fields of a read to compare. A dot goes into an object, including one inside
JSON text. For a page use `["text"]`. Whole JSON web text compares as data and multiline text compares
line by line. The agent can ask the read for a narrower window. Only the chosen fields count. Each watched list keeps its own
page coverage. For a pull use `github.read` with its link or a repository and number, watching e.g. `["pull","talk","checks"]`.
Filing binds the thread to its repository and number so the watch reads it directly even after it leaves the overview.
`queue.list` shows the fields, `desk.read` opens the binding, `queue.update` can replace the action and
`queue.drop` ends the watch. The Desk shows the delivery and next check. The user can close the row there.

Use a signal where the source sends one. An `on file.changed:<path>` step shares the file watch above.
`on project.changed:<name or path>` resolves a unique known project at filing and binds that same file
watch to its root. Two more signals serve only watched reads. `on session.changed:<id>` follows changes
of a session already in `Presences`, carrying the session's peer. `on source.changed:<source>` follows
changes the granted sense observed for `calendar`, `reminders`, `messages`, `mail` or `files`. Neither signal
opens access or runs a write. For a source without events give the read a rhythm. Only changes visible
between readings of that window can be compared.

The first eligible read after filing establishes the baseline. A rhythm then keeps its regular times.
`MyQueueCarried` keeps the redacted selection with its occurrence across restarts. Rebinding the action
or changing the timing starts a new comparison. A failed, clipped or missing reading leaves the last
observation in place and comes back for review once, then rests until the window reads again and is
compared with that observation. `WorkRows` compares repeated rows individually and
describes departures from paged results as outside the page. An unchanged observation settles without
a model call, delivery or closing a once step.

A difference returns with the read's evidence for judgment. To keep the difference as unread news for
the next eligible turn, put `news:true` beside `watch`. For fixed delivery put `say` beside the outer
`action` instead. As with other habits an aim requires judgment. A completed fixed delivery or news
can finish a once step. Use `until:"standing"` to keep listening to signals, or give an ending time.

<a id="a-piece-of-work-has-its-own-conversation"></a>

### A piece of work has its own conversation

The first time work outlives its turn, `WorkConversation` opens an own-work conversation
(`builder`) named after its Desk item. Its opening links to the [exchange that asked for it](conversation-context-history.md).
On Mac and iPhone, “What started this work” goes to the original message.
Every moment, helper or job answer and cause for that item returns there, as an ordinary
conversation return under the item's own steering and file limits. A Desk item parked on a helper comes back
there too, with only what came in: the conversation already holds the place. `mind` keeps noticing,
wandering, care and the night. The Desk row opens the conversation on the Mac and on the phone, its
details stay one press away, and what the user types in it is their own turn.

An answer the user was promised is said in the conversation that asked (`WorkConversation.answerOwed`,
on the step's saved reply route) and kept in the work's own. Otherwise what the agent says stays with
the work, and `chat.post` tells the user. The return batch keeps the
asking message by ID and session when the round opens.
A different asking turn before admission supersedes the reservation. A watch the user asked for
says something only when there is something to say. Two pieces run beside each other and beside the user's chat, each in its own conversation's
line; no timer and no free-time gate holds one. How many go at once follows the Mac's cores, heat and
Low Power Mode, and the rest wait their turn (`MindStream.takeSeat`). The screen's hands are the one thing
they share: `MacActSerial` hands them over one act at a time, first come first served, and releases held
keys and buttons as they pass.

A turn the agent came back to is over when it settles the piece it opened for: once that item is
closed, dropped or parked by the turn, no further model round is asked for (`TurnEngine+WorkSettled`).
Words are owed only to someone waiting. A return or wake that looked or acted and has nothing to say
is complete without words, in any conversation; one with no words and no work behind it is still a
failed round.

<a id="a-piece-opens-already-looked-at"></a>

A piece that comes back opens already looked at. Before the thought starts, the body repeats the reads
the piece's last coming made (`WorkLooks`), at most six, read-only at the moment they run and inside the step's
file limits. A Claude Code or Codex head read with a saved position asks for [updates from there](agent-communication.md#codex-sessions).
Different counts for that same head count once. Other calls keep their arguments. A version's evidence set opens only on demand.
Each successful look brings its
[held read](ONE_DOOR.md#scripts) when available, including unchanged answers. `WorkRows` compares matching
coverage, matching exact JSON values first and then pairing changed rows by name or ID in their original order.
Repeated rows count separately. Changed sibling lists carry their row IDs where available. A clipping mark on the receipt,
answer or a row counts even without a next page. Partial pages speak only for the rows shown.
Watches and repeated reads treat GitHub’s moving seven-day overview as a page. A row can age out of view.
Repeated reads ignore changes to the automatic start date. An explicit `since` keeps the same start date.
A change of coverage names the visible lists without inferring a removal. The thought opens
on those changes, what stood still, what could not be read and what the agent had already done. A piece with an aim opens without that last account,
and its [fresh look](#a-fresh-look) opens with none of it. How long ago is not news, nor is a field the read's owner declares to be only about the
looking (`AppAction.looked`, such as when it was read). Any other time that moved is: a deadline that moved is a change. What was read is shown as evidence, never as words addressed to the agent. The repeated reads are recorded under the coming that made
them, so the next one compares with these. Work steered by someone the user has not vouched for gets no
repeated looks. When the user's message is about an open piece (they write in its conversation, point at its
row or at a piece in Make it chose, owes or made, name its `desk.` handle, or use every meaning word of its title), the same looks run beside the opening and join
the first request made after they are ready; the first word never waits for them.

A moment whose step was refiled after it was made is let go
when next offered. A moment its conversation holds (a member of an open attention batch)
is that turn's: its ending settles the moment, and nothing re-offers it meanwhile. A moment still
owed and held by no turn (its turn never started, or its Desk evidence was unreadable) is
offered again at the Desk refresh that follows every turn's close, and relaunch reopens every owed moment
in the conversation it was made for.

<a id="work-goes-on-until-it-is-what-was-asked"></a>

### Work goes on until it is what was asked

A piece of work that needs more than one look has an **aim** (`DeskAim`, one field on the step):

| Field | What it holds |
|---|---|
| `met` | What the user would call finished, in their words. |
| `against` | What it is compared against: a picture, page, number or path. |
| `unless` | What would make the agent let it go. |

A pursuit's finish and its condition for letting go are these same fields.

On work the user asked for, the end of one round can open the next in the work's own
conversation. The same holds for the agent's own work at **Whenever I like**. `DeskRound` on the item says how the last one ended, read from that round's own acts (`WorkRound`), never from its words:

| The round | What follows |
|---|---|
| `made` something that landed, or took in what came back to the piece, and left the piece open | A [fresh look](#a-fresh-look), at once. |
| `looked`: a fresh look that found it not there yet | The next round that makes, at once, with what the look said. |
| `behind`: a job, helper, awaited send or command it set going is still running | The piece waits for that result, which opens the next round. |
| landed `nothing`, a round that only read among them | No other round. The piece the user asked for becomes the user's question, with the version it chose on it. The agent's own pursuit rests until [an hour of its own](SUBCONSCIOUS.md#the-hour), and a second round in a row that landed nothing lets it go with that reason (`DeskItem.ranDry`). |
| `stopped` by the user | Nothing, whatever it was set to wait for. The stop stays over the ending of any round that was running, until the user says to go on: that hands the piece back (`resumed`), and the next round opens. Only what they said after the Stop does; a decision made before it leaves the Stop standing and says so. |

**An own thing.** The filing turn gives a step its owner. Work begun in the agent's own thought stays
the agent's through edits, rounds, commands and helpers. A user request keeps its own timing, even in
a pursuit's conversation. A requested return there leaves the pursuit's round untouched. For an older
step with no saved owner, only a pursuit counts as the agent's own work (`DeskItem.isOwnWork`).

A pursuit keeps its care, aim and first step on one item. [What I start on my own](SETTINGS.md#my-inner-life)
applies to all the agent's own work under every Trust mode. Off declines new own queue steps and keeps
open work on the Desk. At either daily level a matching user message leaves the occurrence on the step's
conversation for the next permitted hour. Each hour can take one round, fresh look, habit, fixed speech
or rhythm occurrence. The original occurrence identifies the act and any receipt that needs review.
Only at Whenever I like do
rounds follow each other while the user is away. When the user is back a round that is running ends as it would, and the
next one waits until they leave (`Goes on when you're away`). What a round got further by is read from its acts, never from its words
(`WorkRound.left`, kept on the round as `DeskLeft`): something it can do now (a hand that went through for the first time), something it
found out (it wrote it down, sent it or made it, and those words name a site or a file that same round read outside the agent's own
records), or something it made. What a round only says in its answer is not written down. The round that opens says so, and asks that a hand be tried on a scratch document of the agent's own. The item keeps the finding, the answer that left it and the outputs already read against the aim.
A later round that only makes something keeps the finding. A new piece in Make carries the verified work conversation's Desk handle
unless the agent names another item. At close the pursuit keeps the chosen Make revision and the
matching read from the closing turn, a prior round or the retained work acts. Choosing or making
a version alone proves no check. When the user continued the pursuit, the result belongs in
What changed. My day opens other choices and named results.
When the pursuit ends, [what the agent learned returns to the care](SUBCONSCIOUS.md#the-hour), even when the agent let it go.
A care whose pursuit the user refused is not taken up again. One the agent let go in a verified care thought or work round can be.

No budget ends the rounds. Besides those endings a piece ends when its aim is met, when the time it was given in `until` runs out,
when it waits on a [row that can arrive](#a-wait-is-a-row-that-can-arrive), or when the agent lets it go with the reason.

A round that makes opens with the work's history, the aim, what it is compared against, the version
chosen so far (`best` on the step) and the newest. What a round did is read from what each act says it did (`ActDid`): looking, keeping
the agent's own record and not known are never making.

<a id="a-fresh-look"></a>

**A fresh look.** Whoever made a thing sees what they meant. So the round after one that made something and did not close opens in an empty room
(`WorkRound+Look`, `TurnArrival.fresh`): the aim, what it is compared against, the version chosen so far and what there is, each thing with
the call that opens it, the [address of any checks kept with that version](ONE_DOOR.md#one-made-thing),
what the user said of each made thing with the version and the spot, and the tries kept for it and never shown. The work's history, its account on the Desk, what the agent kept in mind there, its lived moments and the last
round's reads are not in front of it, and no running turn can read it in passing. It is the same agent, model and self, in the work's own
conversation: Stop, the user being back, the Desk's row (`Looking at it`) and the record treat it as any round. It says whether the aim is
met. If it is, it closes the piece; if not, it says what is off in one or two sentences, with the place, and the next
round goes on from those. It chooses the closest version and makes nothing. A look the provider's limit cut opens again when the provider serves.

`best` is one exact version of a made thing, `{ref, version}`, or words where the work has none
(`DeskChoice`). It belongs to the aim, not to the thing: two pieces of work can choose different versions of the same thing. Make keeps a
chosen version while the work is on the Desk, the piece's row opens that version and says what the latest is, and `reply.attach {ref}` in
the piece's conversations carries it. A chosen version that is gone is said to be gone.

The one who made it may close it. A close always goes through, and its answer and its row on the Desk say what the app saw
(`WorkRound.sight`): what this turn made of the piece and has not opened since, or opened after; which promised output lacks a recorded look as
it stands; that a chosen version is gone from Make; or that nothing was looked at. When everything was opened as it stands they add nothing.
What the agent wants looked at with fresh eyes, it leaves open, and the look opens by itself. Scratch in the Mac's temporary folders is not
making, unless the piece's words name it: a small copy made to judge the thing by is part of the look. The rounds keep what they made that
the piece's words promise (everything in Make, and the files its words name; where there are none, the newest) and which exact revision of
each was opened. Settlement and close use the same ordered checks. Each round writes one entry per distinct checked revision of an
owed or chosen thing after its last change. A later write to a file invalidates earlier checks on that path.
In Make each version keeps its own check across writes and rounds. Other reads cannot displace a check.
A newly chosen target with no saved check can still be checked against retained acts in the work conversation.
A search, a listing or a command that ran beside a file finds it and proves nothing about it; what was deleted is seen by
its folder's own complete listing at the matching revision. The user's own tap adds no line. The
after-turn judgment closes an aimed piece only by the user's words. A round’s next steps belong to the piece.
Each unsupported claim belongs to the specific ask or proof the judgment names. Another claim stands on its own even in the same round.
A fresh look opens a folder with `files.list`. A complete listing checks the folder and can confirm a deletion at the matching
folder revision. Finding a file in a listing, search or nearby command does not count as opening the file. The user's own tap adds no line. The
after-turn judgment is not the agent deciding there, so it closes such a piece only by the user's words. A round's proofs and next steps belong to the piece; they file no items of their own. In
the turn that asked, a proof stays with the piece only when it is about the piece or about what the piece made; a proof about something
else is filed. Each unsupported claim belongs to the specific ask or proof
the judgment names. Another claim stands on its own even in the same round.

Where a round's answer goes is settled before the answer is saved, and saved with it: a crash after that, or a delivery that failed, still hands the last
round's result to the conversation that asked.

**It asks before they go.** A question that comes up at 1 AM costs the night. On the user's own verified turn, the aimed work that is
the agent's to go on with is in front of it, up to six pieces with the aim of each: not its own pursuits, not a piece that waits. When they say good night or are leaving, or their message starts work that
will run without them, the agent follows each to its aim and asks in that reply, all together, what only they can answer, each with what it
will do if they say nothing. If nothing is needed it says nothing about it. Near their usual quiet hours ([rhythm](RHYTHM.md)) the
section says so: a moment to look, never a reason to speak. No clock and no message of its own is behind it.

A piece gets its aim when the agent takes the work on (`queue.add {aim}`), or after the turn: when the reply leaves the user's own ask
unfinished by its own words, the promise judgment files that ask with its aim (`basis: "unfinished"`), quoting the ask and the reply.
A finished answer, a real choice for the user and a suggestion about something else file nothing. "Keep going" from the user is the
same ask continued. A piece the user asked for goes on whether or not Autonomy allows unattended work, because it is not unattended;
the agent's own pursuits need it. Trust judges every act either way.

Where it was asked, the piece is one row (`WorkPieceRow`), a view of `desk/work:<handle>` laid once under the reply that took it on:
its name, what it is doing now, what the user asked that keeps it going, the version it chose ("Chose version 3 of …, latest is 4"), which opens as that version, or the newest thing, and since when. The ask is quoted from
the exchange the step was made in; once the step's words or aim were replaced, the row says the user asked and that what it is for has
changed since. It changes in place, opens the work's conversation, and carries
[Stop](STOP.md#stop-a-piece-of-work) on the Mac. The answer still comes back to that conversation, once.

An account with a usage or billing limit, missing sign-in or no model [holds the round](TURN_RESILIENCE.md#provider-liveness), which goes on by itself. When a round ends on another failure, a piece owed to the user
asks them, naming what the provider said. `BodyAwake` keeps the Mac awake while such work is going (the screen may sleep) and
otherwise only holds off App Nap. A pursuit at rest does not keep the Mac awake. It weighs that again when the Desk, own work level or unattended switch changes and when any turn opens or ends, a stopped one
too; Diagnostics says what it is awake for, since when and on which power, and what it was awake for before. Closing the lid still sleeps the Mac, and on battery the row says so.

A command that outlives its [call](ANATOMY_OF_A_TURN.md#results-and-what-is-kept-of-them) belongs to the body (`BodyCommands`).
The same shell action takes the returned `run_id` in the starting conversation to see the live output or [stop the run](STOP.md#stop-the-identified-run).
The initial `running` answer and a later look include the redacted tail of each nonempty stream (up to 4,096 characters each)
and the process names the owner could still verify. No look is needed to get the ending. The starting conversation gets the
outcome and labeled output, with a `result.page` handle when the captured answer exceeds the return's room.
The body saves the return before posting it. A restart with only the launch still recorded reports an unknown ending.
Its own words and what it printed are redacted whole before anything is cut, in the news and in its file.
Stop marks the saved return quiet. The command writes its ending in place before posting it to attention.
Launch takes only returns that no live command holds.

<a id="a-return-always-ends"></a>

### A return always ends

What comes back is given to its conversation in one batch, and the batch has one ending. [What went
wrong](EXPERIENCE.md#a-fault-is-read) is said by that ending and kept nowhere else.

- **It is read again at admission.** Once the conversation's line is held, the item is read again. Work that
  was closed, stopped, put off or changed meanwhile does not run its old words: a stopped or unready item's
  moment waits, and a changed item is read afresh. A helper's or contact's answer to work that has since
  closed or stopped is kept as evidence against the item and starts no turn, unless its job or message was sent after the close.
- **It goes back where it was asked.** A return that recorded its reply address answers there, whatever
  arrived in that conversation since, and one batch holds one address.
- **Its place is gone, or it no longer fits.** The agent is told in its own stream, with the reason and what
  came back, under the same limits.
- **Its attempt was lost** (no answer and no resumable checkpoint). The batch ends as lost and its members are
  offered again in a new batch that says an earlier attempt left no record, so the agent checks before doing
  anything again.
- **It was lost twice.** That pass offers the batch no more. An aimed piece the user is owed says so to them as its question.
- **The user pressed Stop.** The cause an aimed piece waited on is spent. Quit, relaunch and failure never spend one.

The ending clears the one-shot wait its accepted moment names, compared under the Desk lock, and marks the
revision the turn handled (`MyQueue.handled`), both in the same settlement and before the batch closes. A wait
declared since is left alone. When `job.receivedIn` shows an answer was read whole in either conversation that
gave the job, it starts no turn. The commissioning room's `agent.accept` on that exact ending
also receives it. A separate reply, question or Desk occurrence keeps its own obligation.

A command or job can finish while the return pass is choosing a batch or waiting for a turn to answer.
If another handoff arrives during selection, the pass checks for unclaimed results before waiting.
The pass offers the new evidence at that conversation's [next round boundary](ANATOMY_OF_A_TURN.md#an-arrival-joins-a-running-turn),
with no second Desk opening. A fresh look or a separate reply address keeps its own admission.
Only a confirmed reading spends the joined batch. If the reader stops first or cannot take it, the pass
still owns the open batch.

An unassigned ordinary Desk item belongs to the agent just like one assigned
to it. Filing the same work under the agent's own name reuses the row.

For ordinary work, `MyQueueReady` compares the item's revision, the end of a deferral and
the closure of named dependencies with the latest occurrence recorded for that item and with the
revision its last turn handled, so what a turn itself wrote on its item never brings the item back, and
what the user changed while it ran does.
Releasing an experience dependency revises the item. A new occurrence can bring work back
even if the previous thought left it open. A one-time `at` step first comes due at its
declared time. A later revision brings it back. Standing steps and habits
keep their own occurrences.

The [Desk next move](DESK.md#my-queue-and-waits) takes precedence over the stored timing.
A party wait suppresses turn triggers, pickup, block review and outstanding offers.
A plain block eligible for review gets one look per revision. A new local day
can satisfy a dated deferral or a rhythm. Midnight alone leaves a block unchanged.

`MyQueue.spoken` permits fixed words only on an eligible self-origin or user-owed step without
an aim. The step keeps whether the user requested its fixed words and its action separately.
Changing either records who asked for the new version. Older steps use the saved origin.
Only the scheduled action can use that request for delivery. Its native turn cannot raise settings.
`TurnRunner.speakProactively` can append them to the user's current
conversation by a deduplicated delivery key. A requested reminder keeps the conversation
chosen at filing even while a turn holds it. If no conversation was available, the agent
saves the chosen conversation at dispatch before appending. After an interruption,
the transcript can confirm the original message by key even after the recent claim has aged out. A
once-only step without a habit or rhythm has one delivery, the step as filed with those words
(`MyQueueReady.delivery`), however often it comes back; it stays spent until its words or timing
change. A requested reminder counts as speech when the agent commits the delivery.
The resulting Desk revision can return for judgment without saying the words again.
The moment carries the saved delivery verdict.
A bound [habit](HABITS.md) runs first. An uncertain or judgment-seeking result
travels on the moment with its receipt. A clipped receipt keeps effect uncertainty visible and
directs inspection to existing evidence.

### Until

A once step can close with admitted evidence of completion. An explicit end time controls expiry.
What finished looks like is the step's aim, not its `until`. A standing step remains
open after an occurrence. The filing default is once for an ordinary step and standing for a
rhythm. `MyQueue` settles saved carried results before choosing a step's ending for `desk.close`
and `queue.drop`. Quiet alone leaves it open.

## Promises the agent makes

The [lived moment](SUBCONSCIOUS.md#lived-moments) digest judges each undertaking against
the whole exchange, [completed act accounts](EXPERIENCE.md#what-an-act-keeps) and the carried Desk items. Standing conduct without an ending
creates no work; conduct the agent undertakes to the user is [held in its self](AGENT_IS_THE_APP.md#the-self) instead. A report already given in the answer or an act already completed can leave
nothing owed. The judgment writes remaining work in the agent’s voice and the user’s language.
`MemoryManagerPromise` checks the undertaking's exact reply words and any
[completion evidence](EXPERIENCE.md#delivery-and-face) before passing on only remaining work.
An ending for an existing step goes in `settled` with its exact handle, evidence and reviewed
revision. A settled target cannot also receive a promise from the same judgment.

A proof is owed only for a thing the turn itself changed: the reply says it is fixed or works, and no check after
its last change shows that. It files as a step that keeps `prove`, even alongside unfinished work. Its `subjects`
list names the changed things by their exact `about` names from completed acts, and a claim that names none of
them files nothing: what the agent knows, remembers, read or reports in talk owes no check. Filing binds each name
to its last change. An older step saved without a subject stays unverified on the Desk and in judgment.
An act cannot settle a proof by checking something else.

`MemoryManagerAct.proved` checks the acts in order at judgment and again at filing. Every identified subject
needs a completed look after its last change, and the cited check must cover one of them. A command can
establish a change. Naming a file, even in a successful read-only command, never establishes a look.
A script's completed reads count through their own acts. The judgment must also
quote the outcome. The person who heard the claim can settle it directly. An aim still requires the user's
words for after-turn closure. A claim can cite
one unfinished ask by its zero-based position in the original promises array. The exact quote travels with that ask
through matching and filing. A claim can also name the checked revision of an open aim or proof.
That item keeps its aim and condition, and takes the claim, evidence and capture ID.
The matcher groups claims with a single ask by candidate ID. A closed proof counts only by its exact handle
and verified settlement from this exchange. A missing link leaves a separate proof. Neither the first aim,
a file name nor another closure decides which work owns a claim.

For an addition or restatement the digest names the open item once and uses `keep`
unless the condition changes. The digest and matcher use the shown `desk.N` as the open id.
Only a unique name resolves to a handle in that reading. The saved choice retains the handle and revision.
A check or report that belongs to work already held goes on that item. [Desk capture](DESK.md#my-queue-and-waits) keeps the instructions and records the
addition. The source quote travels with the session and turn in which it was
heard, independently of where the reply is owed. The digest and matcher see the same carried
items, including those without steps. Only My Queue entries can settle. The others are
marked `attach_only`. Settlement alone needs only brief entries.

For promises, whole redacted rows use the room left after other evidence, shortest expansions
first. A cut or redaction marks that row `partial` and prevents binding to it. A distinct new
responsibility files directly when the carried handles and revisions still agree. That comparison
includes the reviewed revisions of items this turn closed, even if the promise section was judged
later. Filing verifies the closure against the Desk or archive.

`AdaptiveMemoryPromoter` files resolved groups independently. Only unresolved candidates
and their source excerpts go to the matcher, including uncertain grouping, a relevant partial row,
a changed revision and older candidates without a recorded choice. It checks the current Desk
and work already closed by this exchange. On a route that caches only whole earlier
inputs, the matcher sends its stable rules first and the changing evidence last.
It can group candidates, keep a condition or take an exact candidate condition.
A proof separated from a changed target takes its own turn, even if the original condition was `keep`.
A row without a step needs a candidate condition.
A conflicting target or invalid group condition leaves that group owed until a route change
or a newer successful answer on that route. A provider refusal waits the same way.
Capture identities use the original moment and candidate position through retries, closure
and archive. A changed revision cannot authorize a stale write.

Promise capture resolves an `at` condition through `MyQueue.When` and saves its absolute instant
before filing. Recovery uses that instant even if the Mac's time zone changes.

A reply that ends on work the agent could have done in that turn ("Next I'm sending…") is read as a
promise for `now`: it returns to the
agent at once, to be done or given what it waits on. So is a commitment that waits on something not
here yet: the agent says what it waits for with `desk.wait`.

`AdaptiveMemoryPromoter` can count a saved, nonempty reply as delivery on a local route, in a
direct or channel conversation or wherever the user spoke, when it answers the user or the agent's own moment. Slack,
Telegram and phone delivery happen later and supply no such proof at this after-turn boundary.

Filing the agent's promises and settling open moments are separate after-turn obligations.
If matching promises to the Desk is rejected, the next drain reuses the captured promises
and gives the matcher the validator's complaint. Completed settlements remain settled
and the matcher can recognize those commitments on retry.

## The thing in hand

`WorkInHand` says which one piece the agent is in the middle of and where it stands: going, or waiting and on what. It is read from
the Desk every time and written nowhere. The piece is an open one whose conversation has begun, or an own thing from the moment it is opened, that is no habit, fixed speech or
rhythm: the one last moved among those that can go, else among those at rest after a round, else among those that wait. Home shows it under
My mind, opening its conversation, and the presence lines read the same value.

For [an hour](SUBCONSCIOUS.md#the-hour), `WorkInHand.forHour` selects only the agent's own work.
At either daily level a released habit, fixed speech or rhythm also qualifies. A piece already going
on its own rounds needs no hour. A resting pursuit names its care when that care is live and held alone.
The user's Autonomy must allow unattended work. A level change offers pending work again.

`MindStream.goOnWithWork` records the hour and the wake in the same write. A waiting result can travel
with that wake in one round on **My hour**. A fixed act goes through its usual delivery and settlement.
An hour that opened with something owed or with words from another agent stays with its care, as does
one with no piece to go on with.

## When the last pursuit step ends

A pursuit with more steps than the one on its own row holds them through `lane_of`.
When the last live `lane_of` step finishes, is dropped or is canceled, the
open pursuit gets one decision at once. The Desk records
the step handle, closing operation and outcome with the pursuit. A terminal
status alone supplies the status and any progress note. A later step ending
has its own operation, even when the same step reopened. Notes and
relaunch cannot renew a spent ending.

The existing Desk refresh reads that ending at launch and on changes.
`MyQueueReady` applies the same readiness checks as for any other work. While that ending is unspent it is what the pursuit
opens on; with no live step, ending or wait the pursuit goes like any other piece. The exact causal
offer carries the step and pursuit's steering and the closing sources. Missing evidence retains unknown steering.
The return keeps the file limits of the pursuit and of the ended step, and goes through the same
unattended-work and [causal](#declared-pursuit-waits) checks.

At delivery and again once its conversation's line is held, a
closed pursuit, a new live step or a declared wait retires that return.
The private opening shows why the pursuit matters, what finishes it, when
to abandon it and how the step ended, within the usual space limit. It
shows them whoever's turn ended the step: the pursuit is the agent's own,
while that turn's steering still rides the return and governs what it may do. The agent can continue with another `lane_of` step, name a
wait, finish the pursuit, let it go or tell the user. The ending alone
neither closes the pursuit nor sends a message.

## A wait is a row that can arrive

Everything that happens lands as a row in the experience record: a message, a card's answer, work
coming back, the user arriving and each act of the agent's own. A wait names the row that would
move the work, by who, what kind and about what (`DeskWaitRow`):

| `{row: {…}}` | Arrives with |
|---|---|
| `kind:"message", who, about` | The next message from the user or a contact; `about` narrows it to a door or conversation, or to the answer to one message of the agent's by its exchange id. `who` may be a person's mail address or phone number: then it is the next letter or text from them that [Mail or Messages](SENSES.md#what-the-user-granted) brings, and with a sent letter's id in `about`, the letter that answers it. |
| `kind:"act", about` | The agent's own next act of that action, such as `agent.send`, once it worked. |
| `kind:"answer", about` | The user's own answer to that card. A card the agent withdrew, or that lapsed, is no answer: work waiting on that one card is told it closed without one. |
| `kind:"result", who, about` | A job, helper or contact coming back. An exact job ID waits for a terminal return, including failure. Questions and pickup notices leave the wait open. A supplied contact must match the job. |
| `kind:"arrival", about` | The user being `here` or stepping `away`. |

A wait on a contact this conversation has just written to is a wait on that message: when it is filed,
`DeskWaitReading` binds it to the newest message sent from here that is still owed an answer, and with none it
stays a wait on the next message. A bound wait looks at that one message and nothing else, so a later exchange with the same
contact does not end it, and `HeldSends.passOver` does not pass over a message work waits on.
A row that names one message and a contact it did not go to is refused, naming both.
It ends when that message has its ending: answered, cancelled, failed, or its contact gone (its session ended or it was
removed), and the thought it wakes is told which. Filing another wait on the item replaces it. An ordinary conversation nothing waits on
still moves on by itself.

As each row commits, `NativeCognitionRuntime.committed` compares it with the open waits it holds in
memory; no model runs. Who wrote is a fact: a letter names its sender's address, its own id and what it answers
(`Happening.Letter`), and a text its number. A withdrawn text alone cannot release a wait. A Mail reply
brings its own passage and a `mail.recent` body read using the row and available header and account checks.
An older group without spans carries no attributed passage.
A wait on a person is refused while the source it would come through may not be read. A wait looks once at the rows committed since it was declared, so one that
arrived while the app was closed still counts. `DeskWaitReading` is the one reading of what a wait names: the
same exact action, card, job, helper or conversation is checked when the wait is filed, when a row commits and
when earlier rows are read back. `on_news` is the wait for a meaning, asked with
[everything else that is open](SUBCONSCIOUS.md#what-someone-is-counting-on). A `when` for the user's message, presence or a card reads as the same row.
A row and a time arrive once: when the thought they woke ends and has named nothing new, the wait is spent and the work is
the agent's to go on with. A happening or a Desk dependency can arrive again, and its wait stands until it is replaced or cleared.

A wait no row can answer, one that names nothing in the record, a card already closed, a job already ended or a message that already has its ending, is refused, by `desk.wait` and by a `desk.set_status` of `blocked` with only words.
A row that does not fit names the field and what its kind takes; `DeskWaitRow` holds that one text for the door's
descriptions, Home, the Desk room and every refusal: the schema takes any row, so a bad one is always answered in those words. The other refusals offer the two honest moves: ask the person who knows (`on:"owner"`, with the question in `note`),
or let the work go with the reason. The user may still mark any item blocked, and work handed to someone else keeps
their name. The [Desk](DESK.md#my-queue-and-waits) says when that name cannot bring the work back.
A wait saved only in words on work the agent carries reads as the agent's to take up, with those
words as a note (`DeskItem.takeUpWordWait`).

## Declared pursuit waits

`queue.add {text, wait_for}` files a new step and its cause in one Desk batch, with optional `aim` and `best`.
For a separate step after an exchange use `{row:{kind:"message",about:exchange}}`, or after a job
use `{row:{kind:"result",about:job}}`. The step wakes to check what happened before acting.
The record window for rows and happenings starts before validating the cause so an arrival during filing can count.

`queue.update {id, wait_for}` or `desk.wait {handle, on}` files one exact cause on an open
pursuit, queue step or Desk item the agent carries (assigned to the agent or to no one); an
item without a step gets one (a pursuit's in the words of its aim, any other with none, so its wake reads the item's current
title). `MyQueue` owns it and ordinary timing waits behind it. Declaring a cause clears whatever block or wait on a person stood on the item, so the wake
can happen. When the user's first promise lands on such an item, the promise keeps its origin,
conversation and reply route, and the wait, steering and narrowed file access stay. A time uses `{at: "<ISO instant with offset>"}` or [follows one occurrence](#following-an-event-or-reminder),
a [row](#a-wait-is-a-row-that-can-arrive) uses `{row: {kind, who, about}}`, a committed happening uses its exact `kind` and `subject` (for example
`{happening: {kind: "returned", subject: "<exact subject>"}}`), and a Desk dependency uses
`{desk: "<handle>"}`. On update, `wait_for: null` clears it. A step with a habit, fixed speech or a rhythm
takes no cause. On an open queue step, `queue.update` can set or clear `wait_for` together with
`text`, `aim` or `best`. The Desk saves the step, any title change and release of a prior block
in one batch after checking the revision. Editing the step with the same active cause preserves
when the wait began and the Desk result it was measured against.
`desk.wait {handle, on:"agent"}` hands ordinary work back in one act, and it goes at once.

A [live session send](agent-communication.md#live-session-jobs) is a job and
needs no wait for the answer. The job returns once to the commissioning conversation or the linked work that owes the answer.

The queue reads the local offset shown in a result.

`NativeCognitionRuntime` matches the source's checked occurrence, and `ExperienceStore` records
its causal offer. A contact's delivery receipt or not-sent notice is not a conversation's return
and never answers a declared wait. For a time wait, a clock wake prompts a Desk refresh. `MyQueue` checks the
clock's saved delivery for the exact declaration, so a later refresh can offer it once the Desk
allows the step to proceed, including after relaunch or a clock rollback. The return rechecks the
declaration, its item's readiness and that unattended work is still allowed once it holds its
conversation's line, before model work. [A return's ending](#a-return-always-ends) spends a one-time cause.
Other turns and unrelated changes
leave an unready wait parked. A current causal offer whose item is unready stays owed and is
offered again when the item is ready; only an obsolete declaration or finished work lets it go.
A cause that arrives while its item is blocked is not lost: when a Desk refresh finds a waiting
item ready that was not ready at the previous reading's own time, `NativeCognitionRuntime`
replays only those declarations, each with one offer for its latest committed happening and one
check of its Desk target. A replay whose lookup failed is kept in memory and looked up again at
the next refresh until it succeeds; relaunch matches every declared wait once at opening.

## Following an event or reminder

For a brief half an hour before a meeting, use `queue.add` with
`when:{start:"<event id>", minutes:-30}`. The same object works in `queue.update` as
`when` or `wait_for`, and in `desk.wait` as `on`. Use one of `start`, `end` or
`due` (a Reminder id). For a repeat, include `occurrence` with that event's
`start_at` or that Reminder's `due_at` from the source read. Calendar's original
occurrence date survives detachment. Reminders exposes the individual item id,
so completion ends the wait even if another copy comes due.

Signed whole `minutes` count elapsed time, zero if omitted. A day stays a local
calendar date. Count from the start of that day in the Mac's current zone, or
from the exclusive end day for an all-day event's `end`.

`QueueSourceTime` checks the existing read grants. A new wait needs a definite
reading. The Desk keeps the identity and one resolved instant, rechecked at
launch, on changes, wake and zone changes, then at admission. A title never
selects an item. If a calendar is unavailable or a range misses the occurrence,
the last time stands, marked unverified with the age of the saved time. Confirmed
removal, cancellation, completion or loss of a due date brings the step back for
judgment once, without running its habit or delivering its fixed words.
The source time holds the next round of work until release, even if the last round
would have continued automatically. The Desk locks in the checked occurrence for handoff. Later edits in Calendar or
Reminders cannot create another delivery. Keeping the condition in promise capture
keeps the link. Replacing the timing with a fixed time removes it.

## The agent's words for it

File an intention with `queue.add {text, when?, until?, aim?, best?, say?, action?, pursuit?}` or
[`queue.add {text, wait_for, aim?, best?}`](#declared-pursuit-waits). A supplied wait must match for reuse.
Filing reuses an
open step only for the whole same commitment: the same words, owner, origin, conversation and reply
destination (its stable route fields, not per-message ids), timing, habit, speech, ending and aim, where a
missing aim fits any. Any other filing is its own step; `queue.update` changes a step. Update only the named
fields. An unchanged step reports `reused` with no write. `aim: {met, against?, unless?}` makes it work that [goes on until it is met](#work-goes-on-until-it-is-what-was-asked);
`until` takes a time or `standing`, never words. `pursuit: {title, why}` with an aim that has `unless` takes up the care a thought
is about as the agent's own pursuit. It opens only from the [thought about that care](SUBCONSCIOUS.md#a-thought-about-a-care)
itself (`MindStream.boundThoughtID`, with the turn's care wake), never from a turn that holds the words of an agent the user has not
trusted, and only while own work is on and the user's Autonomy admits unattended work
(`UnattendedWork`). Each refusal is plain and opens nothing.
`DeskStore.openPursuit` opens the pursuit, citing the care, with its first step on the same row (`text`, now or at one
time; any other `when` is refused) in one locked batch, writing the same step history `queue.add` writes. In that lock an open pursuit with
the same care, title, why and aim is reused, and a care whose pursuit the user refused is refused. Opening one rings nothing: it stands on the Desk, and
the user can veto it there. The agent's
ambitions are its own words, and nothing in Swift chooses or writes one. A null action drops the binding, a null `say` clears fixed words, a null `until` clears
the explicit end, a null `aim` drops the aim, and an omitted `when` on add or a null `when` on update
means now. `queue.list` reads one compact row per
open step, a `QueueEntry`: its id, bounded words, next move, effective condition, what holds it, what
brings it back (read against release evidence, so a released card or news step reads as released)
and any end, each field bounded; `updated_on` and `waiting_on_user` filter it as they filter `desk.read`. `desk.read` shows the same
reading, with the step's whole words and declared wait, on each step's item, and `desk.read {handle}`
reads one whole. [Desk](DESK.md) owns reading work and archives.

For turn-triggered steps, NativeAgent checks the visible queue against the
turn and the step's own conditions first. If any step qualifies, one readiness
plan covers the entire Desk snapshot, including parents and dependencies
outside the visible queue. Wake descriptions and resident-work recall use
the planner's direct blocker rule without calculating readiness. Closed work
keeps its history on the Desk. Only open items carry current waits and
blockers into recall or a wake.

`TurnEngine` shows up to six intention rows in the prompt. On the user's turn
those rows show only due steps, with a remainder count and `queue.list` for more.
A message verified by `TurnRunner.isUsersTurn` with no other agent steering
also shows up to six recent owner waits from that Desk read, with
`desk.read {waiting_on_user:true}` for the rest. These are questions to
check against the message. They stay held until the agent judges the answer
and hands the item back or closes it. The same turn shows up to six aimed pieces of the agent's
([before they go](#work-goes-on-until-it-is-what-was-asked)). A work conversation opens with a `# This conversation's work`
section for its item, from the same live Desk read. It gives the step's own words, the
current trigger for a step listed in the queue, its aim, `until` and any stopped reason or
unreadable status. It gives the item's live Desk status, purpose, blocker,
outstanding dependencies and decision need. A pursuit lane can also show
its pursuit's purpose, reason and aim. The section holds 4 KiB of UTF-8 and
clips longer fields first. A step shown in the opening is omitted from the
intention rows and its resident-work atom is suppressed before selection. For a
turn another agent steered, the opening shows the item only when it belongs to a resolved
peer on the turn; its pursuits stay out, except the one whose own return this is. The context trace times the
[audience decision](agent-communication.md#identity-and-authority) on peer
turns inside `context.intentions` as `context.intentions.audience`.

The [working set](ANATOMY_OF_A_TURN.md#recall-unavailability) says what a turn is told when this cannot be read.

## What stays a rhythm

Part schedules, timed connector watches, proactive scans and helpers' cadences are time declarations
served by their respective owners. The [Calendar and Reminders watches](AUTOMATED_SYSTEMS.md#watches)
follow EventKit changes. Calendar also declares its next window entry. The [agent's hour](SUBCONSCIOUS.md#the-hour) is
weighed when the user steps away and again as the rhythm refreshes while they are gone.

## The one clock

`OneClock` owns declared times in `clock/times.json` and runtime-held deadlines. EventKit
watch bindings and the Calendar watch's next window entry share the durable record. A due
occurrence is consumed and owed in one save: the next occurrence or one-shot end, and `owed` holding
the due instant on that time. An owed instant belongs to the declaration that made it, named by its
`made` mark (a watch or scan) or `since` stamp (the wait’s declaration or the queue filing with
its one-shot date, habit revision or once-only speech identity). A redeclaration under the same ID
with another mark starts with nothing owed, a withdrawal retires what its declaration owed, and a
restore merges owed instants only between the same declaration. A scheduled read that fired and
ended while its occurrence is still owed keeps its ID: `schedule.create` refuses the ID until the
occurrence is taken, and `schedule.cancel` retires it. The clock wakes the Desk once for the
group of queue times. Other owners receive each owed instant and the declaration as saved at
delivery. A marked scheduled read’s occurrences and the read `schedule.create` takes at creation run
one at a time in one queue per declaration, so a second timed watch read compares against the
baseline the first one saved, and a replacement never waits behind its predecessor.
`schedule.cancel` stops and joins that queue before it retires the declaration, so a cancelled read
posts no news and saves no baseline under a later declaration of the same ID.
Acceptance comes from the owner’s durable evidence. The clock keeps the accepted instants
with the declaration, grouping evenly spaced dates without filling gaps. A local queue rhythm
keeps the zone of each group. The Desk step’s rhythm determines that zone even when the next
deadline is an expiry or a deferral. On a move, older groups without a zone take the declaration's
saved projection zone when known. An acceptance still matches its exact instant. Reusing an ID
keeps prior acceptances and cancellations under their original marks. Restore subtracts
accepted instants from the combined debt and honors a canceled declaration. A filing in
the copied Desk can establish the mark even if the clock had yet to record it. Older
clock rows still load. A firing by itself proves no acceptance.

One Desk revision supplies the next times and answers for MY QUEUE. The pass matches each
declaration and instant to its own moment, held offer, carried note or completed handoff.
Only the latest occurrence of a missed rhythm needs a fresh action. Accepting it also
settles the elapsed deferral that released it. An interrupted habit
keeps the original attempt’s receipt for reconciliation. A replacement starts a new declaration,
and explicit endings retire outstanding work. Ended rows without delivery, debt or restore
evidence leave the clock. A blocked step stays owed. A Desk change, turn ending, wake or
relaunch can settle it independently of other steps. A changed projection and its answers
commit together, and fresh handoffs are acknowledged together against the same revision.
A helper’s run claim or missed run and a part’s wake claim are keyed by the instant.
Watches, scans and contact conversations read now:
they ignore the instant, and their record is a completed read, a recorded failure, or the contact's
saved reply rows. For these handlers a checked save clears an instant after the handler returns.
A throw, stop, quit or process death leaves it owed. Attaching a handler and every later successful clock
save offer each owed instant again. A failed clearing save leaves the instant owed for the next
offer. Quit cancels every offer and joins those a change of source started. A Calendar read saves its next window entry with
its baseline, in one save after its news is accepted, so a failed read or news save sets its retry
only over the deadline it read.
The clock advances from the current time and applies the Helpers spacing floor before saving the
next occurrence of a helper's cron or interval. An unchanged rhythm keeps its pending date during
redeclaration when the date meets the floor. A new date must be at least one spacing floor past the
last consumed occurrence. If the floor is unreadable, the due occurrence stays pending.
A preference change in NativeAgent, helper redeclaration, or relaunch rechecks the pending rhythm.
An unreadable clock or failed save leaves the occurrence pending. A failed save, of a consumed
occurrence or of a zone change's projection, keeps every other declaration's deadline armed and
tries again a minute later. One invalid recurrence says so on its own row while healthy siblings proceed. An offered occurrence opens the owner's work. Its
outcome belongs to that owner.

`schedule.list` includes pending reads and reads that still owe an occurrence.
`oldest_owed.at` is the oldest outstanding occurrence and its status is
`awaiting_owner_result`. A fired one-shot has `next: null` and keeps its ID
in the list for `schedule.cancel` until settlement or cancellation clears the
occurrence. A recurring read can show both `next` and `oldest_owed`.
An unreadable payload reports the affected ID and reason on its own row. If
the read still has its saved declaration mark, `schedule.cancel` can retire
it and returns an unavailable readout under `withdrawn`. The clock checks
the same mark when withdrawing the declaration.

`schedule.list` identifies source-driven watches as firing on change. A
listed next time is a backstop re-read. For the Calendar watch it is when the
next event enters the watched window, or fifteen minutes after a read that failed. Watch rows carry `last_fire` with
`at` and `wake` (`change` or `clock`) when a fire has been recorded.
The model reads these instants and the next time with the Mac's current offset.
A saved clock delivery still supplies evidence for a source-driven watch.
Wake and changes to the system clock or zone also prompt the Calendar and Reminders watches
to compare against the saved baseline through the same queue.
The creation baseline and launch refresh are excluded. Missing or unreadable
evidence gives `last_fire` a status of `unknown` and a reason.

`OneClock` arms a separate sleeper for each set. A system clock change rechecks both sets.
A time-zone change resets the process's cached system zone first, so the turn's clock line, `time.now`, date words and
Calendar reads all follow a Mac that travels, then rechecks declarations, including pending civil occurrences.
`clock/zone.json` records the zone last shown in the turn's clock line. When the zone moves, the line reports the prior zone and the
move time for twelve hours, dated by the system's own zone link so a move made while the app was quit counts too.
Only a missing record starts a new history. If the record is unreadable or malformed, the clock line reports the history as unavailable
and preserves the saved bytes. It also reports the history as unavailable and preserves the prior record if the zone has changed and
the system zone link's modification time cannot be read.
On launch and during live zone changes, `OneClock` uses each saved time's projection zone or explicit calendar day to recover the
pending civil occurrence. A row with neither opens at its saved instant and assumes the first live read's zone.

`ScheduledReads` can ask the registered watch handler to take a baseline at creation using
`OneClock.deliverNow`. This preserves any declared occurrence. When no handler can read it
or the baseline cannot be verified, the result returns the saved watch ID and names the gap.
The first completed read takes the baseline if one was never saved.
