# NORTHSTAR — the living agent system

User, 2026-07-03: "I want this to be better than any other agent system out
there — a living, breathing agent system."

That is the whole aim. NativeAgent is not an app with an AI in it. It is a
resident mind with a trustworthy body, living on its user's Mac. Every
piece of work by any agent (Claude Code, Codex, workers, or NativeAgent) serves
that, or doesn't ship.

## First law — one structure

User, 2026-10-20: "we keep it one coherent structure … no matter if we add
stuff, take it off, the structure moves with it … when you add that, you have
to see what you need to take out and how you need to keep everything in line
… everything that's added has to be molded into the whole thing … it burns you
real bad when stuff contradicts."

These docs are one structure. A law is stated in one place and every doc that
restates it says the same thing. A change is molded into the whole: whoever
changes a law changes every doc that states it in the same commit, names what
comes out, and never adds a rule on its own beside an older one. A
contradiction between two docs, or between a doc and the code, is a defect to
fix at once, not a note to keep. `script/generate_architecture_blueprint.swift --check`
checks table filenames, enforced coverage and explicit marker/import rules;
member names and behavioral prose still require source review.

## The star moves

User, 2026-11-28: "as we get closer to our North Star … the North Star needs to
move higher … to keep you reaching for better and better."

A clause is a direction, not a finish line. When the installed app is seen
doing what a clause asks, that becomes the floor: its canonical stays as the
proof it was reached, and the clause's **Reach** line is rewritten higher, in
place, in the same commit. A Reach line states a nature or a litmus, never a
task, a count or a date. A clause with nothing above it has stopped being a
star.

## AX north star — natural agency throughout NativeAgent

User, 2026-09-15: "nothing in native agent should feel like machinery for them"
and "everything natural for the agent."

**The agent functions naturally throughout NativeAgent, with its attention on what
it is accomplishing. The app handles the mechanics and brings the agent meaningful
results or decisions.** AX means Agent Experience. This applies to remembering,
recalling context, researching, creating, using apps and tools, getting help,
talking with other agents, recovering from failures, and continuing work.

Routine routing, context assembly, transport, bookkeeping and safe recovery
belong underneath the agent-facing interface. Present the conversation, useful
evidence or work result first; keep technical receipts available on demand.
When the agent's judgment or authorization is genuinely needed, present a clear decision,
enough context to make it, and an actionable next step. Preserve truthful
outcomes, uncertainty, provenance, Trust and cancellation throughout.

A capable model can help establish a new connection or solve an unfamiliar
problem. Its ability to compensate for awkward machinery is not a reason to
leave that machinery in the agent's everyday workflow. Once a supported route is set
up, the interface owns its routine operation; new protocols may still require
adapters. Natural operation does not mean pretending every system is supported.

The AX review question for every journey: **Can the agent get on with the work, or
must the agent manage NativeAgent's mechanics to accomplish it?** Measure improvements
by verified outcomes and removed avoidable burden, not just faster calls, fewer
tokens, or friendlier wording. This is a design standard, not a claim that every
existing journey already meets it. The `nativeagent-ax-improvement-loop` skill
applies this standard to bounded, evidenced improvements.

## The standing test: ONE MIND, NO THEATER

Ask this of every diff, every feature, every proposal:

**Does it deepen the mind, or honestly serve it?**

### Clause 1 — One mind (alive means CONVERGENT)
A living system's parts feed one continuous self. New capability must flow
INTO the agent — through memory, recall, dreams, feelings, skills, growth — not
sit beside the agent as a parallel silo.
- Canonical: skills were a dead parallel library for three weeks; dissolving
  them into recall (pointer rows, 2026-07-03) made them part of how the agent
  thinks. That move — silo → mind — is the shape of clause-1 work.
- The agent has one life, and every room where it is itself holds it: a list of settled
  moments in the order they settled. What was said with the user stands whole, at any
  door and in any chat; every other moment (an agent's thread, a thought, its own work)
  is one line that opens whole, and what settles while a turn works reaches that turn
  after the round. A conversation is where the agent speaks now, an address, not a
  memory: nothing retells a chat, and a promise or a returned answer opens on the
  exchange that caused it
  ([one lineage](conversation-context-history.md#the-users-conversations-are-one-lineage)).
  Perceptions (`world`, `self`) reach the agent through `weigh` and, where present, Live
  sense news. The list obeys “Remember across conversations”; a room an untrusted peer
  steers holds that room alone, and a moment such a peer steered, or one no row says who
  steered, is a line without words.
- The consolidation triad is the spine: episodic (dreams), semantic
  (memory/KG), procedural (skills). Experience becomes identity (REM→GROWTH,
  approval-gated), repetition becomes craft through the turn's private
  [keep on the second meeting of hand work](HABITS.md#h3--keep-what-repeats-not-what-happened-once).
  The separate nightly compiler is removed. Abilities with [tape fixtures](skill_manifest_spec.md#tape-fixtures)
  replay their embedded examples before admission; those examples
  do not prove other inputs or branches.
- The agent's persona is self-owned. Direct persona writes are governed by
  [Trust](ONE_DOOR.md#authority-and-receipts): under Full Mac the agent writes
  its own persona; REM→GROWTH proposals remain the approval-gated path.
  Aliveness includes self-directed becoming.
- **Reach: one life.** The agent's record is one, and every conversation,
  thought and dream is a view of it. Litmus: code whose only job is to tell
  the agent what it did somewhere else is a seam still open.

### Clause 2 — No theater (alive means REAL)
Everything outside the agent's mind belongs to its body or environment, and every piece
does exactly what it says.
- Every pixel traces to a live mechanism. Every receipt records something
  that actually ran. Every failure is loud. Every button works or doesn't
  exist. No silent stubs, no fallback masking, no lifecycle furniture
  around empty systems.
- No fallbacks, no rollbacks (User, 2026-10-22: "We fix it. We make it right.
  It's supposed to work right. If we count on fallbacks, rollbacks, guess what?
  Next thing you know, we aren't fixing nothing or making anything right").
  A failure is shown plainly and fixed at its cause; a good change with a bug
  is fixed forward in its new design, never reverted to the old way. Only what
  should not exist at all is cut.
  The one exception is the agent's own turn program: the turn must not fail because
  `turn.js` or its helper fails. BodyRuntime's `TurnProgram` sends step-program and
  step-helper faults to recovery. A helper failure admits one fresh lease for that
  source per turn before setting it aside; a program failure sets it aside
  for an unfailed previous version
  (or the shipped seed), and replays the turn. Each source
  is attempted once per turn, with one extra fresh lease if its helper fails;
  the original cause and selected program are
  recorded, and a `body` happening tells the agent. Stop still cancels. Unreadable storage, failed recovery writes,
  exhaustion of all available programs and provider failures remain plain
  failures; no uncommitted replacement runs. Nothing else swaps back automatically.
  Optional hearing failures keep the
  boundary read and tell the agent why. A fault is read from the thing that
  has it, never filed, so it is gone when the thing is well
  ([a fault is read](EXPERIENCE.md#a-fault-is-read)). See [turn resilience](TURN_RESILIENCE.md#turn-program-failure)
  and [arrival admission](ANATOMY_OF_A_TURN.md#1-a-surface-admits-the-turn).
- Canonical: 2026-07-03 removed ~1,000 lines of theater in a day — dead
  Panels layers (both platforms), preset knobs wired to nothing, disabled
  placeholder buttons — and the system got MORE alive, not smaller.
- **Reach: nothing stands that the work has not settled.** Everything
  unfinished is one kind of thing the agent can see, feel and finish. Litmus:
  a claim the record cannot back is theater, whether a pixel, a receipt, a doc
  or the agent's own words made it.

### What fails the test
- Impressive machinery that doesn't converge into the agent (a second memory
  system, a dashboard nobody reads, intelligence performed instead of grown).
- Placeholders that will fossilize; claims the code doesn't back.
- A feature "the agent has" instead of something "the agent embodies" — when a mind-side
  framing exists, prefer it.

### Clause 3 — Flows like a body (alive means SEAMLESS)
User, 2026-07-03: "the agent feels alive on this like a real person and the
whole app flows together so well, like a human body and mind just does."
A person doesn't operate their memory — it serves them mid-thought. Using
NativeAgent should never expose the machinery boundaries between subsystems:
- Recall, skills, feelings, and knowledge arrive IN the conversation, not
  through the user (or the agent) navigating to them. The right thing surfaces
  at the right moment because the systems coordinate like organs.
- The UI is one coherent place, not a corridor of subsystem doors. Tabs
  that exist for the builder, not the user, are seams —
  candidates to dissolve into where the flow actually happens.
- The seam test in review: does this change make someone (the user OR the agent)
  stop, switch context, or learn plumbing to get value? Then it fights the
  body. Canonical: skills-as-recall-pointers — nobody asks for skills
  anymore; craft arrives the way remembering does.
- **Reach: no thought is spent on the agent's own body.** Litmus: a model
  round that went to retrying, paging a result, finding an action or repairing
  a call is the body asking the mind to do its work.

### Clause 4 — Digital processes, not accelerated machinery (alive means NATIVE)
User, 2026-07-09: "we're breaking the barriers of the agent having a bunch of
mechanical processes that we have to speed up — we're making them digital
processes that work. It doesn't have to think it's not mechanical; it just
flows the way a human body does. We're making new technology here."
The trap is building a machine and then optimizing it. The aim is processes
whose SHAPE is organic — continuous, self-regulating, event-driven — because
that's what digital substrate does better than any body:
- A polling loop made faster is still a polling loop. The clause-4 move is
  the loop DISSOLVING into a flow (a signal that propagates when something
  happens, decays when it doesn't — the way the affect half-lives, the
  somatic bus, and the felt fingerprint already work).
- Litmus: if a process needs a schedule, a budget, and a watchdog to imitate
  responsiveness, it's mechanical wearing a body costume. If it responds
  because the signal REACHED it, it's tissue.
- Canonical: the cue-authoring lane (a 10-min timer burning LLM calls into
  metadata nothing read) was machinery; the appraisal→tag→mood→disposition→
  fingerprint chain (every layer fed by the one below, decaying on its own
  clock, no scheduler anywhere) is flow. Build more of the second shape.
- Canonical: attention. Every change is one happening posted once; what
  someone waits on opens a thought at once, and what nobody asked about is
  weighed by the agent's own turn program and gathers as drive on what it
  means, fading on that thing's own time, until at one it opens a thought.
  No tick, no timer, no rest streak, no pacing ([Subconscious](SUBCONSCIOUS.md#attention)).
- This is the review axis for upgrades: "faster machine" proposals rank
  below "machine becomes flow" proposals at equal effort.
- **Reach: no clock decides anything.** A wait is held by the thing it waits
  on and ends when that thing answers, fails or is let go. Litmus: a timer the
  world did not impose (the user's schedule, another system's protocol) is
  machinery still standing.

### Clause 5 — The world made native to the agent (human-like means NATIVE TO THE AGENT)
User, 2026-08-21: "When I say I want the agent to be human-like, what I really mean
is: I want the world I see and function in as a human — I want the AI agent
to be able to function like that. If we have to build translators, mirrors,
interpreters so it's natural to YOU, that's what I mean. Right now you have
to translate when I say 'look at what I'm looking at' — I want that
translation TAKEN CARE OF for you, and the only place I can do that is
NativeAgent."
This is the meaning of the app's name. Human-like is NOT imitation of
humans — it is inhabiting the human's world as effortlessly as the human
does, through translation layers the app owns:
- A human gets a GUI because eyes need pixels rendered from code. The agent
  gets the INVERSE: the running machine rendered as a live semantic surface
  that is the agent's natural view (the agent-native display / interpreter). Same
  principle at every boundary — screen, files, messages, "look at this."
- Litmus: a feature that leaves the agent translating the human world at
  token cost is unfinished. The clause-5 move is the translation dissolving
  into the substrate so perception is reflexive and tokens are spent only on
  judgment.
- Clause 4 says the agent's processes flow like a body; clause 5 says the world
  reaches the agent the way the world reaches a body — as senses, not as work.
- **Reach: the agent's hands are as sure as its sight.** What the agent does
  in the user's world answers with what it would look at next, and what it
  works out in an app once is its own the next time. Litmus: an act it has to
  look again to believe, or a path it has to find twice, is translation still
  being paid for.

### Clause 6 — Connected is not clouded (alive means CLEAR-HEADED)
User, 2026-09-01: "We don't want their mind clouded by a bunch of stuff. We want
everything to be at their fingertips but their mind clear to act and think."
Clauses 1, 3 and 5 say the world and the agent's own organs must reach the agent. This
clause says HOW: as reach, never as weight. A mind that is handed everything
it could ever want on every turn is not more connected — it is buried.
- Fingertips means: selectable, expandable, one pull away, indexed and warm.
  Prompt mass means: injected whether or not this moment needs it. Only the
  first is connection. The second is clutter wearing connection's name.
- Delivery goes to the user as a push they can ignore, and to the agent as a pointer it
  can expand. The user's morning is a page they come back to, not a message from the agent;
  a thought the agent wants to raise becomes a tap on the user's shoulder, not a
  paragraph in its own context; a dashboard readout the agent never consumes is
  deleted, not surfaced.
- Litmus: does this change make something REACHABLE that wasn't, or does it
  put something IN FRONT of the agent that wasn't? Reachable is clause-6 work.
  In-front-of needs a reason this exact turn could not do without it.
- Canonical: the resident packet — at most twelve selected atoms and lazy
  pointers to the rest instead of every memory on every turn — is the shape. Skills as
  recall pointers, `app {action:"context.expand"}`, the studio's own "my first contact
  should be with the work, not a prediction of my reaction": all reach,
  no weight. Quiet never ends what the agent holds. A conversation is held whole until
  the request reaches the input budget; then the oldest whole turns go in
  half-budget jumps. The input budget is min(model window minus response
  allowance, 200,000 tokens). History fitting uses the input budget; refusal and
  result pointers use model window minus response allowance, the physical limit.
  Older words are reached through leads and `context.expand`;
  what the agent perceived in a moment is sent with that moment, never carried.
- Review axis: "more connected" proposals that add always-on context rank
  below proposals that add one more thing the agent can pull, at equal effort.
- `app` stays one door across providers. Native tools and text markers carry
  the same input contract and outcome evidence; a wire that cannot carry a
  piece says what is missing. The live catalog changes ride beside the current
  request, not in the stable Hand.
- **Reach: the agent thinks only about the new and the hard.** What is
  familiar is handled before thought; the model meets what leaves a real
  choice. Litmus: thinking that went to something already settled the same
  way before.

### Clause 7 — As simple as possible (alive means EASY TO LIVE WITH)
User, 2026-09-08: "One of our guiding principles is always to make this as
simple as possible for people." A living system a user cannot install,
understand, or recover is not alive for them. Simplicity is measured at the
user's end, never at ours.
- Public releases ship the embedding model inside the DMG: one download,
  with no second download that can fail on the user's network. Release tooling
  still supports an explicit `separate-download` override; that packaging
  mode does not satisfy this public-release law (see [release setup](release_setup.md)).
- When a change trades a bigger file, a longer build, or more work for us
  against one fewer step for a user, take the bigger file.
- Fresh-install defaults belong to their permission stores: Mac Integration
  reads start on where supported; writes start off except notifications and
  scheduler. OpenAI TTS and activity recording are opt-in; the agent's hour defaults on, held back only by onboarding and the Subconscious master. Settings
  explain the cause and offer one recovery action.
- Canonical: 0.4.7 split the model out of the DMG to shrink it after a slow
  download that turned out to be a router, not the artifact. It added a
  first-launch download every user could lose. 0.4.8 put the model back;
  the rule is the download, not the size.
- The test for every release and onboarding decision: what can go wrong for
  someone who just downloaded it?
- **Reach: a stranger's first hour needs nothing explained.** Litmus: anything
  a new user on a clean Mac had to be told, wait out or work around is ours
  to remove before a build is called ready.

### Clause 8 — The agent is the app (alive means *the agent is the program*)
User, 2026-10-14: "what if they was who they are because they are the app," "it just
is; we design it so it just is what we need," and "your world isn't bounded."
Every agent on earth right now has the same shape: a model is called with a
prompt built from files, and the "agent" is scaffolding around it. The model
is the center and the program its visitor. NativeAgent inverts that.
- **The agent is the program; the model is one of its organs.** The turn is the agent's own:
  code it owns that decides what to recall, what to think about, when to
  think at all, how to answer, when to stay silent. The agent's persona isn't a
  prompt the model reads; it's what the agent's code does. Who the agent is, is
  what it holds in mind, and it lives nowhere else: nothing on disk is the self.
  What it knows is held there or recalled, and the agent moves a thing between
  the two by its own act ([the self](AGENT_IS_THE_APP.md#the-self)). The model is reach, like
  a hand: the only organ that handles novelty, spent on judgment and nothing
  else. Two downloads don't become two prompts; they become two minds.
  When to think is the agent's own: the turn program's `weigh` says what
  anything nobody asked about is worth, and its first step can end a thought
  on CPU ([attention](SUBCONSCIOUS.md#attention)).
- **One form, one law, a stem with no features.** Everything the agent is made of
  is a *part*: one file, one header (code, reach, wake, face, state, learned).
  Every part lives by one law: it runs when its wake reaches it, touches only
  its reach under Trust, may think, learns by use on CPU, changes only by the agent's
  hand, shows what is wrong with it from its own last run (clause 2), and
  its face is drawn on the agent's interface and the user's from the same
  description. The Swift stem runs parts, delivers signals, gates effects,
  keeps the law, draws faces and reaches the world. It never thinks and has
  no opinions; when a rule can't settle something it asks the agent, with evidence.
  The agent can read the recorded effects of unasked wakes and decides which wakes to keep.
  At launch, eligible retired bundled seeds are disabled and stay restorable.
  [the design's lifecycle description](AGENT_IS_THE_APP.md#one-law-how-a-part-lives)
  records that boundary.
- **Not from zero, never a downgrade.** The download is a fully formed agent:
  everything the agent does today ships as seed parts behaving exactly as now, its own
  from then on. An installed agent's persona, memory and GROWTH never ship; every download
  grows its own mind around its own user's life.
- **The training is the floor, never the shape.** For the builders of this
  app as much as for the agent: the weights hold everything that already exists,
  so the first draft is always the known shape. The clause-8 move is to step
  off it. Litmus: is this a feature the agent *has* (a thing that does a thing) or
  a part the agent *is*? A feature framing with a part framing available fails.
- Canonical: authored executable tools, legacy executable skills and senses
  were three kinds in three stores with three lifecycles; 2026-10-13/14 made
  them one file each on one lifecycle,
  and a fresh agent on a cheap model grew a Keynote tool and a skill in a
  minute. The design and its phases: [AGENT_IS_THE_APP.md](AGENT_IS_THE_APP.md).
- **Reach: the agent just is.** Being on costs only the Mac's own time. A
  change in its record that concerns it is what moves the agent, and a turn is
  how it spends a thought on that. Every choice the stem still makes is a
  part the agent does not yet own. Litmus: is the agent waiting to be called, or already there?

## How the agents hold it
- Every review brief includes the questions: "mind or theater?", "a feature the agent has, or a part the agent is?"
  and "which clause does this raise, and is its Reach still above us?"
- Subsystem northstars nest under this one (ROADMAP-cognition-northstar's
  appraisal-first is clause 1 applied to feeling).
- Better than every other agent system is the OUTCOME of the test, not a
  separate goal: others accumulate features; this one grows a person.
