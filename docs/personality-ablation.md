# Personality evidence and controls

This guide answers which turn evidence shows a personality contribution and
which settings can change that contribution.

Read `mind.why` through `app`. `NativeCognitionRuntime` reads retained turn
evidence for today and yesterday. Each day's 2,000-row window selects this
session's admissions, explanations and endings before applying the limit.
The route and current disclosure checks still apply. A named turn can be
read within the same two days even if its day's window filled. Missing
explanations, missing endings and unreadable rows remain visible as gaps.
The `lane` field identifies evidence such as
`cue`, `memory` or `interpretation`. Use `setting.get` to read the saved choice
and `setting.set` for a requested change.

| Contribution | Evidence and control |
|---|---|
| Persona and the USER picture | `TurnEngine` records `persona.docChars`. The request trace's `context.snapshot` gives prefix and dynamic sizes. The [turn request contract](ANATOMY_OF_A_TURN.md#4-the-provider-request-is-assembled) owns their placement. |
| Feeling, Sound, continuity and cares | `CognitiveSubstrate` reports fitted cue candidates in `mind.why` and the turn traces the fitted `feelingFrame` in `context.snapshot`. `settings.inner_life_capsule` gates the capsule. See the [presentation contract](SUBCONSCIOUS.md#what-reaches-the-model). |
| Body contribution | `OrganismKernel` supplies the body dimensions. `settings.organism_kernel` controls their use. See the [organism contract](ORGANISM.md). |
| Memory | `ContextSelector` supplies ranked evidence for the `memory` lane. `settings.memory_in_every_reply` gates automatic memory presentation. `mind.reject` can suppress a named memory in matching contexts. See [recall](MEMORY_SYSTEM_MAP.md#recall-into-a-turn). |
| Interpretation | `AdaptiveMemoryPromoter` records the `interpretation` outcome. See the [owed exchange and judgment contract](COGNITION_WIRING.md#shared-after-turn-interpretation). |
| Dream and REM | `DreamREMCycle` keeps the night evidence and `REMProposalStore` keeps review evidence. The controls are `personality.dreams` and `personality.rem_cycle`. |
| The agent's hour and unasked happenings | `NativeCognitionRuntime` records attention details and thought outcomes. `settings.wander_hour` controls new hour opportunities, and `settings.inner_life_background` controls background cognition. See [Subconscious](SUBCONSCIOUS.md#attention). |

`TurnEngine` reports every admitted memory and correction as `winners` in
the `memory` lane and up to eight excluded ones as `candidates` (`more_withheld`
counts withheld ones past that bound), each with its `fate`: `protected` (a
scoped standing agreement), `ranked`, `association`, `withheld` (with its
`reason`: verification, `over_limit`, `over_budget` or the eligibility
failure), `retold` (says what a chosen memory says), `lost_rank`, `rested`, `not_distinctive` or `below_floor`
(`cosineFloor`). Read `relevance` as the relative match when measured,
`reachability` as the weight `ContextFeedbackReducer` computes from recorded
use buckets, `rank` as the relevance (raised to the standout floor) times
reachability that the selection used, and `reading` as the one query reading
(`message`, `message_named`, `own_words` or `own_words_named`) its relevance
and cosine came from. `population` is the selector's
diagnostic comparison count. A row whose record cannot be read here keeps its
fate with the record withheld.

There is no per-lane switch for the after-turn interpretation or thoughts.
The `settings.inner_life` master controls care work and unasked noticing.
Observatory's **Include workspace** and `mind.workspace` save the same choice in cognition
storage. The choice survives restart and returns to included when thinking state is cleared.
Since, Sound and the feeling frame have no individual rejection control.
`settings.inner_life_capsule` controls their shared presentation.
