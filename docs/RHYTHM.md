# Rhythm

How the agent learns and reads the user's day, which observations count, what happens when a standing
claim breaks, and when it notices that a night is due.

## Evidence and claims

`PersonRhythm` owns `mind/rhythm.json`. It folds awake fractions and user activity into 24
local-hour bins with a seven-day half-life. Rhythm refresh and night admission use the same
checked reading of the verified user-turn stamp. `PartWakeCoordinator` supplies presence and Mac
sleep/wake edges. `PersonPresence` owns that presence reading. The Mac's half is one clock, the same on
every Mac and with no permission: `MacPersonInput` reads the system's own time and count of hardware
input and leaves out what the agent posted, before each event it posts and as presence falls due (every
5 seconds while the user is away). A checked missing rhythm file admits a cold read of indexed user activity.
An unreadable rhythm fails checked reads until the refresh rebuilds it from
indexed user activity, keeping the damaged bytes beside the new file. The next verified user turn
writes a fresh stamp over a damaged one.

`PersonRhythm` retains today's and the preceding 30 local dates' evidence. Older dates fold into
decaying carried bins. A time-zone change rebuckets retained observations and drops
aggregates without timestamps. A complete date contributes its first activity at or after the
quiet run ends, or at or after midnight if there is no run. A date without qualifying activity has no
start.

`PersonRhythm` checks up to three weighted candidates. The longest quiet run requires at most
10% activity in each hour and uses the minimum sample size and minimum quiet rate across its
hours. Starts use the upper bound at 95% of observed weight. The strongest active hour becomes
a candidate after 21 retained dates. [Expectation](SURPRISE.md#the-law) receives the candidate
count with hit cost 1 and miss cost 0.5.

## A break is a fact the agent lived

An activity inside a standing quiet window or a missed standing start can produce one pending
break of that kind per local date. `NativeCognitionRuntime` checks current evidence and uses its
shared residual deadline for a due start. `CognitiveSubstrate.feelRhythmBreak` admits a felt event
only if it touches a live care. An unavailable care appraisal or switched-off cognition leaves
that break pending within the retained activity window.
Its story entry carries zero movement. The break itself opens no thought and sends no message.

A pending break keeps the time zone in which it was observed, and later announcements use it. One
without a zone gives no exact local time.

`mind.inner_state` can show the standing claims on a verified user turn.
`mind.rhythm` asks the same refresh owner to read its evidence through
[run now](SUBCONSCIOUS.md#run-a-clock-owner-now).

## When a night is due

While **An inner life** is off, automatic nights, dreams, weekly consolidation and overnight revision
are suspended. Old night invitations expire. Switching it back on brings the current absence
up for consideration again. Nothing is posted until the user has been away 30 minutes. The night considers the hour's active share,
observed absence and elapsed time since the latest checked completion in its
[attention path](SUBCONSCIOUS.md#attention). One night happening is posted per absence and
local hour, whichever process notices it: the minute the user's absence began and the hour's start
identify it, so a relaunch or a Mac wake inside the same absence and hour posts nothing new. The
user's return begins a new absence. The kind is part of that identity. Under 48 hours since the
latest checked completion the happening is `world` ("the user is away"); at 48 hours, or with no
completed night on record, it is `body` ("my body needs a night"). The night's next reading falls
due at the 48-hour mark, so crossing it inside the same absence and hour posts the `body`
happening once as a real escalation. The latest completed
night is the newest accounting row whose `since` comes before its `through`; equal ones record unfinished accounting. The next accounting, an
explicit sleep's included, starts where the newest row ended, or at that row's own time when its cursors do not read.
When the record itself cannot be read, no night is asked for and the failure [is a fault](EXPERIENCE.md#a-fault-is-read).
