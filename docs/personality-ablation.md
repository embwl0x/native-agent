# Personality evidence and controls

Which turn evidence shows a personality contribution, and which settings change it.

Read `mind.why` through `app`. Compare the [selected turn with the week](MEMORY_SYSTEM_MAP.md#what-use-teaches).
`NativeCognitionRuntime` reads retained turn
evidence for today and yesterday, at most 2,000 of this session's rows a day; a
named turn can be read within the same two days even past that. The route and
current disclosure checks apply. Missing
explanations, missing endings and unreadable rows remain visible as gaps.
`turn_gaps` names missing evidence by turn and `trace_gaps` gives coverage by day.
The answer explains uncertainty once in `detail`.
The `lane` field identifies evidence such as
`cue`, `memory` or `interpretation`. Use `setting.get` to read the saved choice
and `setting.set` for a requested change.

| Contribution | Evidence and control |
|---|---|
| Persona and the USER picture | `TurnEngine` records `persona.docChars`. The request trace's `context.snapshot` gives prefix and dynamic sizes. The [turn request contract](ANATOMY_OF_A_TURN.md#4-the-provider-request-is-assembled) owns their placement. |
| Feeling, Sound, continuity and cares | `CognitiveSubstrate` reports the cues shown in `mind.why` and the turn traces the fitted `feelingFrame` in `context.snapshot`. [What shapes my replies](SETTINGS.md#my-inner-life) selects the inputs. See the [presentation contract](SUBCONSCIOUS.md#what-reaches-the-model). |
| Body contribution | `OrganismKernel` supplies the body dimensions. `settings.organism_kernel` controls their use. See the [organism contract](ORGANISM.md). |
| Memory | `ContextSelector` supplies ranked evidence for the `memory` lane. `settings.memory_in_every_reply` turns Context Flow on or off; off, a turn still recalls directly while `memories.cross_session` is on, which is what gates recall. `mind.reject` can suppress a named memory in matching contexts. See [recall](MEMORY_SYSTEM_MAP.md#recall-into-a-turn). |
| Interpretation | `AdaptiveMemoryPromoter` records the `interpretation` outcome. See the [owed exchange and judgment contract](COGNITION_WIRING.md#shared-after-turn-interpretation). |
| Dream and REM | `DreamREMCycle` keeps the night evidence and `REMProposalStore` keeps review evidence. The controls are `personality.dreams` and `personality.rem_cycle`. |
| The agent's hour and unasked happenings | `NativeCognitionRuntime` records attention and outcomes. `settings.own_work` limits [hours taken](SUBCONSCIOUS.md#the-hour), including rounds of own work. `settings.inner_life_background` controls reactions to news. See [choices and suspension](SETTINGS.md#my-inner-life). |

`TurnEngine` reports the `memory` lane as `winners` and `candidates`; [recall](MEMORY_SYSTEM_MAP.md#recall-into-a-turn)
says what each fate means. `relevance` is the relative match when measured, and `served` how near an ask the memory
served was; `reachability` is what `ContextFeedbackState` computes from use; `rank` is `relevance` raised by `served`,
times `reachability`; `population` is the selector's comparison count.

There is no per-lane switch for the after-turn interpretation or thoughts.
The `settings.inner_life` master suspends the agent's own thoughts and pursuits while answers owed to the user still go through.
Observatory's **Include workspace** and `mind.workspace` save the same choice in cognition
storage. The choice survives restart and returns to included when thinking state is cleared.
`reply.feelings` controls Sound and the feeling frame. `reply.associations` controls Since,
dreams and reminders of the past. Both this choice and the master must be on for
[associations in recall](MEMORY_SYSTEM_MAP.md#what-comes-at-the-opening).

## Held documents

`reply.voice` off excludes SOUL, VOICE, GROWTH and overnight growth pins from
replies. Check `ContextPreparation+TurnSelection.swift` for Context Flow and
`TurnEngine+ContextPacket.swift` with `PersonaCompiler` for direct compilation.
Neither changes [the self](AGENT_IS_THE_APP.md#the-self). Dreams have their own
`PersonaCompiler.Layout.dream` list. [Observed tendencies](BECOMING.md#self-and-relationships)
depend on evidence and audience.
