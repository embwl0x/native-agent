# Rhythm

This explains how the agent learns and reads the user's day, which observations count, and what
happens when a standing claim breaks.

## Evidence and claims

`PersonRhythm` owns `mind/rhythm.json`. It folds awake fractions and user activity into 24
local-hour bins with a seven-day half-life. `NativeCognitionRuntime` consumes the verified
user-turn stamp, and `EnginePartWake` supplies presence and Mac sleep/wake edges. `PersonPresence`
owns that presence reading. Unknown presence supplies no activity verdict. A checked missing
rhythm file admits a cold read of indexed user activity. Unreadable existing evidence stays
unavailable and owes repair.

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
only if it touches a live care. Its story entry carries zero movement. The break does not itself
open a thought or send a message.

`mind.inner_state` can show the standing claims through the checked inner-state projection.
`mind.rhythm` asks the same refresh owner to read its evidence through
[run now](SUBCONSCIOUS.md#run-a-clock-owner-now). The night considers the hour's active share and
observed absence in its [attention path](SUBCONSCIOUS.md#attention).
