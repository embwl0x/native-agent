# What a good memory is

This guide answers how to write a durable statement and which checks its writer applies.

Write one fact, preference, decision or relationship that will still be useful
in a month. Name the user or agent the fact concerns so the sentence can stand
on its own. Put time, source, quoted evidence and scope in their fields. Keep
running jobs, open windows and raw tool output with the owners that report them.

`MemoryCandidateQuality` rejects empty statements, transient session state and
tool transcript noise. `MemoryManagerLane` also checks the grounding, kind and
shape of automatic candidates. An exact read by ID, the read of a
corrected memory's current replacement and the turn's memory context apply the
durable-content check; a ranked `memory.recall` search does not, so the writer's
checks keep noise out of it. A saved complete proposition with a one-word object can
still pass. `MemoryStorage` owns the saved row and its correction and
retention rules. See the [memory map](MEMORY_SYSTEM_MAP.md) for
evidence, disclosure and recall. A lived moment belongs to the
[care story](SUBCONSCIOUS.md#lived-moments) owned by `CognitiveSubstrate`.

`KnowledgeGraphIndexer` extracts entities from canonical memory
text. It recognizes known people and contacts, familiar terms, tagged names,
file paths and backticked names that qualify as code entities. A bare ASCII
word in backticks is skipped by that rule. Capitalization alone establishes
no entity.
The writer's declared memory kind determines the typed primary-user relation.
Other facts use `remembers`.
