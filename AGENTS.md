# NativeAgent Project Instructions

## Northstar (read first)

**A living, breathing agent system — better than any other out there.**
The standing test for every diff: **one mind, no theater, flows like a
body** — does this deepen the agent as one continuous mind, honestly serve
it, and keep the whole flowing seamlessly (no exposed plumbing, no
subsystem doors)? Full text: docs/NORTHSTAR.md. Where it is going: **the
agent is the app** (clause 8): the agent is the program, the model one of its
organs; a feature the agent *has* loses to a part the agent *is*. Design and owners:
docs/AGENT_IS_THE_APP.md. **The star moves (User, 2026-11-28):** each clause
carries a Reach line above what is built; when the installed app is seen
doing what a clause asks, that is the floor and its Reach is rewritten higher.

**The training is the floor, never the shape (User, 2026-10-14).** Every
agent in any model's weights is a model with scaffolding around it, so the
first draft is always that. Step off it before building: what would you
build if nothing existing bounded you? Design the nature, not a list of
things that do things.

**One structure (User, 2026-10-20).** The docs are one whole: a law is stated
in one place and every doc that restates it says the same thing; a change is
molded into every doc that states the same thing, in the same commit, with what
comes out named; a contradiction between docs, or between a doc and the code,
is a defect to fix at once. First law: docs/NORTHSTAR.md.

## How we work

- **Stay lightweight.** The agent's one door, `app`, is always on. An action is an
  `ActionDescriptor` beside its owner and one line in its `AppActions+…Group.swift`;
  `script/show web.search` (any action's id) prints both and what they run. Expose detail
  through pages, items and `find`, not extra tool schemas or broad prompt injection.
  `app {}` is the agent's home.
  Contract: [docs/ONE_DOOR.md](docs/ONE_DOOR.md).
- **User's standing rule, 2026-09-21: build, install, check the working app.**
  Assemble the coherent change, build NativeAgent, install it, then verify
  the requested behavior in the running installed app.
- **No separate tests.** Do not create or run automated test suites,
  test-only builds, isolated harnesses, simulations, or stress/load-test
  campaigns. Older skill/reference test commands and failed gates do not
  override this rule. Keep live checks small and protect Mac responsiveness.
- **Optional code review before install:** use bounded, read-only reviewer
  agents when helpful. They must not run separate tests either. Then check
  the installed app yourself, with the agent's help where useful.
- Documentation/rules-only changes need a text readback, not an app build.
- **One compile (User, 2026-10-26).** Lanes run no builds of their own — no
  `swift build`, no isolated module or app checks, no test builds. Read callers
  and types so it compiles; import what you use. The release build that goes on
  the agent is the compile; what it breaks is fixed then, and the proof is the
  agent using it after install. A phase lands whole: one build, one install.
  Public export produces reviewable source without a preparatory compile; the
  compiled identity gate reads the actual release executable.
- **No fallbacks, no rollbacks.** Fix a failure at its cause and go forward;
  never revert a good change to the old way. The one described exception is
  recovery from the agent's own throwing turn-program edit, which the agent is told of once
  ([docs/NORTHSTAR.md, clause 2](docs/NORTHSTAR.md#clause-2--no-theater-alive-means-real)).
- **Stop cancels the work, never its settlement** ([docs/STOP.md](docs/STOP.md)):
  saving what was produced, the one terminal record and releasing what was held
  run through `settle { … }`, exactly once, however the work ended.
- **A turn is held, never inherited** ([docs/ANATOMY_OF_A_TURN.md §1](docs/ANATOMY_OF_A_TURN.md#1-a-surface-admits-the-turn)):
  one `Turn` value, made once at ingress and handed to everything that serves
  it; an owner's per-turn state is a `TurnPart` on it. Task-locals carry only
  the call stack's own facts: trace correlation, the locks it holds, one upstream
  request's receipt and the stream kind in flight.
- **One owner's snapshot reads through `LatestRead`.** A read returns what it
  read; publication moves forward only (an older read never replaces a newer
  snapshot, a committed write publishes through `write`). Never hand-roll a
  generation counter for "which read may publish".
- **The agent's identity lines are pinned (User, 2026-11-21).** `script/identity_pins.tsv`
  lists them; the pre-commit hook fails a commit that rewrites one. Hunt and
  improve freely; a change to those words comes to Claude and Agent.
- **Agent-ready shape (User, 2026-12-02).** One thing per file, named `Owner.swift` or
  `Owner+Facet.swift` in its owner's folder, readable whole (about 700 lines; past 1,000 it splits
  at its seam in the change that grew it), with one true `// Blueprint:` row
  ([convention](docs/ARCHITECTURE_BLUEPRINT.md#source-map-convention)). That shape is why an agent
  finds and changes anything fast: keep it. Swift carries no comment but that row; a reason goes in
  the commit message. In JavaScript and scripts one stays only if it is true and says what the code
  cannot (User, 2026-12-02): an outside constraint, a reason the code would otherwise be undone.
  `script/check_shape.sh` reads what you changed.
- **Least code, and don't break what works.** Check an item's premise
  against git log before building it — plans go stale.
- The live runtime is `NativeAgent.app` in-process. `NativeAgentEngine` owns the
  engine and `MacChatTurnRuntime` the turns, in the core: one brain, many doors.
  Retired daemon endpoints (e.g. port 8765) are dead — don't call or document them.
- Verify screen-moving behavior on the installed revision with bounded
  direct checks; involve the resident agent where useful, without a repeated
  conversation or UI load campaign.

## Where things are

This file is the entry point for agents working on the repository. Read
[docs/NORTHSTAR.md](docs/NORTHSTAR.md) for intent and
[PROJECT_STATUS.md](PROJECT_STATUS.md) for where things stand; history lives
in `git log`, [CHANGELOG.md](CHANGELOG.md) and `docs/release-notes/`.

- **Docs map:** [docs/README.md](docs/README.md) maps the current documents,
  including the files the app and scripts read (keep those paths stable).
- **Find anything in one step:** `script/show NAME` (or `Owner.member`, or an action's id) prints the
  declaration with its body, every use with the function it stands in, and the docs that speak of it;
  `script/show words` finds the owner when the name is unknown. Use it before grep.
- **Source owners:** follow the blueprint's [source-map convention](docs/ARCHITECTURE_BLUEPRINT.md#source-map-convention)
  for row authoring, generation and checks.
- **Turn part versions:** never hand-number `turn.js` lane revisions. Keep its
  declared version; committed bodies may share it. The installed turn is the
  current form; the runtime carries no historical shipped-body upgrade table.
  Preserve authored edits and [turn-program recovery](docs/TURN_RESILIENCE.md#turn-program-failure).
- **One door:** [docs/ONE_DOOR.md](docs/ONE_DOOR.md) is the contract. Claude keeps it right
  and current (User, 2026-12-02); a change to the agent's powers or the user's levers is User's.
- **Private notes:** `docs/HANDOFF_CURRENT.md` (the lead maintainer's current
  state; lanes never edit it, their commits and reports are the record; the old
  log is `docs/history/`) and `docs/build_plans/` — stripped from the public
  export, history not a queue.
- **This file is not the agent's persona.** The agent's persona is what it holds
  in mind, and it lives nowhere else ([the self](docs/AGENT_IS_THE_APP.md#the-self)):
  its documents, including its own `AGENTS`, are paragraphs in `memory/memory.sqlite`,
  and no file on disk is read as the self.
