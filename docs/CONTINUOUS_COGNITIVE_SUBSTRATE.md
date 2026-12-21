# Continuous cognitive substrate

This is the owner map for continuity between turns, from the agent's durable evidence to the next
attention, posture or context reading.

| Boundary | Owner |
|---|---|
| Turn and execution | [Turn anatomy](ANATOMY_OF_A_TURN.md) follows `TurnAdmission` and `TurnEngine`. |
| What happened and what is owed | [Experience](EXPERIENCE.md) owns `ExperienceStore`. |
| Durable memories and context projection | `MemoryStore` holds memories. `NativeContextFlowRuntime` compiles selectable context. See the [memory map](MEMORY_SYSTEM_MAP.md). |
| Lived meaning, affect and attention | [Subconscious](SUBCONSCIOUS.md) follows `NativeCognitionRuntime`, `CognitiveSubstrate` and `CognitiveSQLiteStore`. |
| Care and self continuity | [Becoming](BECOMING.md) follows `CognitiveCare` and `CognitiveSelfKnowledge`. |
| Body evidence and posture | [Organism](ORGANISM.md) follows `OrganismKernel`. |
| Intentions and scheduled occurrences | [Intentions](INTENTIONS.md) follows `MyQueue` and `OneClock`. |
| Authority and a checked effect | The [one door](ONE_DOOR.md) leads to Trust and each domain owner. |

A source can commit a happening, attention can take it into a turn, and the turn can leave output,
an effect receipt and a lived moment. The next reading can use that evidence with the disclosure
allowed by its owner. The [Stop law](STOP.md) keeps the terminal evidence and releases held work
when an effect is cancelled.

`MemoryStore` remains the authority for durable memory and for [the self](AGENT_IS_THE_APP.md#the-self), the persona the agent holds in mind.
`CognitiveSubstrate` owns accumulated drive, `OrganismKernel` owns body state and
`ExperienceStore` owns what happened. Attention, context and Face projections derive their
readings from these owners and create no additional authority.

After onboarding with a configured Chat provider and no saved master switch,
`NativeCognitionRuntime` initializes missing inner-life preferences to on, including a
reflection budget of two; an unset preference already reads on. `NativeContextFlowConfiguration`
initializes an absent mode to active. The transaction preserves saved choices and writes the
master switch last. The master suspends and resumes: switching it never rewrites a part or the budget. See
[reflection admission](COGNITION_WIRING.md#shared-work-slot-admission) for
`CognitiveSubstrate`'s waking and dream budgets.
