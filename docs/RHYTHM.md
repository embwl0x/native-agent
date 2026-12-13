# Rhythm

This explains how the agent learns and reads the user's day, which observations count, and what
happens when a standing claim breaks.

## Evidence and claims

`PersonRhythm` owns `mind/rhythm.json`. It folds awake fractions and user activity into 24
local-hour bins with a seven-day half-life. Rhythm refresh and night admission use the same
checked reading of the verified user-turn stamp. `PartWakeCoordinator` supplies presence and Mac
sleep/wake edges. `PersonPresence` owns that presence reading. Unknown presence supplies no
activity verdict. A checked missing rhythm file admits a cold read of indexed user activity.
An unreadable rhythm fails checked reads and owes `mind.rhythm`. The refresh rebuilds from
indexed user activity and preserves the damaged bytes beside the new file. A damaged user-turn
stamp owes the next verified user turn, which writes a fresh stamp.

`PersonRhythm` retains today's and the preceding 30 local dates' evidence. Older dates fold into
decaying carried bins. A time-zone change rebuckets retained observations and drops older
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

A pending break keeps the time zone in which it was observed. Later announcements use that
zone. Older records without a zone describe the observation and standing claim without giving
an exact local observation time.

`mind.inner_state` can show the standing claims through the checked inner-state projection.
`mind.inner_state` can show the standing claims on a verified user turn.
`mind.rhythm` asks the same refresh owner to read its evidence through
[run now](SUBCONSCIOUS.md#run-a-clock-owner-now). The night considers the hour's active share,
observed absence and elapsed time since the latest checked completion in its
[attention path](SUBCONSCIOUS.md#attention). One night happening is posted per absence and
local hour, whichever process notices it: the minute the user's absence began and the hour's start
identify it, so a relaunch or a Mac wake inside the same absence and hour posts nothing new. The
user's return begins a new absence. The kind is part of that identity. Under 48 hours since the
latest checked completion the happening is `world` ("the user is away"); at 48 hours, or with no
completed night on record, it is `body` ("my body needs a night"). The night's next reading falls
due at the 48-hour mark, so crossing it inside the same absence and hour posts the `body`
happening once as a real escalation. An accounting row without readable, ordered `since` and
`through` cursors is never walked past: it makes the night sense unavailable while its existing
deadline stays armed, and the night's own accounting, an explicit sleep included, does not start
from it. A successful accounting read settles that repair debt. A row with equal cursors records unfinished accounting.
