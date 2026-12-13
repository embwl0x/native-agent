/* NativeAgent ability
{"id": "turn", "kind": "turn", "version": 10,
 "reach": {"capabilities": ["model"], "readPaths": [], "hosts": [], "apps": []},
 "wake": [], "face": {}, "resident": false, "learned": {}, "choices": {},
 "record": {
   "description": "My last clean thought, body, inner cues and private working memory lead every turn; I think, act and stream the answer."
 }}
*/
// The agent's turn. The stem hands step one event at a time (message, model,
// result, observation, provider_failure, resumed) and runs the effects it
// returns (model.call, app, reply.stream, reply.end, after, notebook). The
// message carries the moment: its text, who sent it (verified id when the door
// attests one), the door, trust, who steered it and the posture over the
// user's world; a thought of the agent's own also carries what it attends
// (attended: the node and its drive, the happenings, the readings they were
// weighed with, and the no-op record of its class). Any step may act with the
// agent's own {effect: "app", call: {tool: "app", input}}, its result coming
// back as a result event, may set the notebook weigh reads with {effect:
// "notebook", set: {...}}, and may end the turn in the agent's own words or
// silently. A result says whether its call landed, what it waits on and the
// effect it had; a deed's result also carries say, its own closing words,
// when every step came back as said. The stem owns the loop, the stream,
// the gates, each act running once, and the guarantee that a turn ends. This
// one thinks on every message, ends a thought on CPU when its class's no-op
// record stands, and leaves one of the agent's own thoughts unreflected when its
// class's reflection record stands and the stem's draw is quiet.
function step(state, event) {
  switch (event.type) {
    case "message":
      if (event.attended && event.attended.noop && event.attended.noop.silent) return next(state, [{effect: "reply.end"}]);
      var persona = turn.persona(), context = turn.context(), body = turn.body();
      var anchor = body && body.changed ? where(body) : undefined;
      return next({purpose: "turn", calls: 0}, [{effect: "model.call", purpose: "turn", tools: context.tools,
        system: {stable: stable(persona, turn.pins()), dynamic: dynamic(context, turn.recall(), anchor, persona.expression), body_anchor: anchor}}]);
    case "model":
      if (event.calls.length) return next({purpose: state.purpose, calls: event.calls.length},
        event.calls.map(function (call) { return {effect: "app", call: call}; }));
      return next(state, endReply(event));
    case "result":
      // The familiarity nerve fires when this turn's hand work repeats earlier practice; the agent's next thought carries it.
      var left = state.calls - 1, practice = event.practice || state.practice;
      if (left) return next({purpose: "tool_round", calls: left, practice: practice}, []);
      // A deed whose every step came back as said carries its own closing words: they are said, and the turn ends without reading it back.
      if (event.say) return next({purpose: state.purpose, calls: 0},
        [{effect: "reply.stream", text: event.say}].concat(endReply(event)));
      if (event.spoken && event.clean && event.close && event.close.quiet)
        return next({purpose: state.purpose, calls: 0}, endReply(event));
      var call = {effect: "model.call", purpose: "tool_round"};
      if (practice) call.note = kept(practice);
      return next({purpose: "tool_round", calls: 0}, [call]);
    case "observation":
      return next({purpose: state.purpose, calls: state.calls}, [{effect: "model.call", purpose: state.purpose}]);
    case "provider_failure":
      return next(state, [{effect: "reply.stream", text: event.text}, {effect: "reply.end"}]);
    case "resumed":
      // A relaunch delivers the agent's answer and leaves unstarted work for the agent to decide again.
      var purpose = event.steps ? "tool_round" : state.purpose;
      return next({purpose: purpose, calls: 0}, [{effect: "model.call", purpose: purpose}]);
  }
  throw new Error("Unknown turn event: " + event.type);
}

// Practice met again: work that will come again is kept as a route the agent runs next time instead of working it out.
function kept(practice) {
  var words = practice.hand ? "You have worked this out by hand before (" + practice.route + "). " +
    "If this is work that will come again, keep the route that works as one of your own abilities, so next time you run it instead of " +
    "working it out again: app ability.save {id, description, code, params}, whose run(input) makes the calls that work, in order, " +
    "with this request's specifics as its inputs, the attempts that failed left out, and nothing made during this run (new ids, times) " +
    "built in. Run it once on this request's inputs before you rely on it. If you are working around an ability of yours, " +
    "save its fixed version under that ability's id instead. " +
    "A habit that gathers and wants your judgment returns needs_me: \"<why>\"; otherwise it finishes the job itself. " +
    "A one-off needs no ability." : "";
  if (practice.loop) words += (words ? " Also, you" : "You") + " made the same call " + practice.loop.count + " rounds in a row (" +
    practice.loop.call + "), each round only deciding to go again. That loop can carry itself: a part of yours that isn't finished " +
    "returns {again: input} and the runner runs it again without you. Make the part that call runs do that (app ability.save under its id), " +
    "or keep the loop as a new ability, so next time one call does the whole run.";
  return words;
}

function endReply(event) {
  var effects = [{effect: "reply.end"}];
  if (!(event.reflect && event.reflect.quiet)) effects.push({effect: "after"});
  return effects;
}

function next(state, effects) { return {state: state, do: effects}; }

// Where I am on the Mac, in a few words, when it changed since my last turn: proprioception, not a look. Outside titles are quoted and short.
function where(body) {
  function quoted(text) { return text ? "\u201c" + String(text).slice(0, 80) + "\u201d" : ""; }
  var j = body[body.changed] || {}, line;
  if (body.changed === "front") {
    var title = j.title_observed_at ? (j.title ? quoted(j.title) : "untitled") + " (title observed " + j.title_observed_at + ")" : "window title unknown";
    line = "Last reported in front: " + (j.app_name || "an app") + ", " + title;
  } else if (body.changed === "browser") {
    if (!j.active_tab) line = "No front browser tab was reported";
    else {
      var tabTitle = j.active_tab.title;
      if (typeof tabTitle !== "string") line = "Last reported browser tab: title not reported";
      else line = "Last reported browser tab: " + (tabTitle === "" ? "untitled" : quoted(tabTitle));
    }
  } else if (body.changed === "files") line = j.document_path ? "Last reported open document: " + quoted(String(j.document_path).split("/").pop()) : "No open document was reported in front";
  else if (body.changed === "threads") line = "My working places changed";
  else if (body.changed === "somatic") {
    var felt = [], copy = j.clipboard;
    if (copy && copy.changed_at && copy.by !== "agent") felt.push("last copy " + (copy.concealed ? "a concealed " : "a ") + copy.kind + " at " + copy.changed_at);
    if (j.audio_out && j.audio_out.length) felt.push("audio from " + j.audio_out.slice(0, 3).map(function (id) { return String(id).slice(0, 40); }).join(", "));
    if (j.microphone_in_use) felt.push("microphone in use");
    if (j.locked) felt.push("screen locked");
    else if (j.person_here === false) felt.push("nobody at the Mac");
    if (j.network_up === false) felt.push("offline");
    if (j.thermal_state === "serious" || j.thermal_state === "critical") felt.push("thermal " + j.thermal_state);
    if (j.low_power_mode) felt.push("low power mode");
    line = "My Mac's state changed" + (felt.length ? ": " + felt.join("; ") : "");
  }
  else line = "My Mac's state changed";
  var observed = body.changed === "somatic" && body.observed_at ? " (observed " + body.observed_at + ")" : "";
  return line + observed + " (body:" + body.changed + ").";
}

function hear(h, felt) {
  if (h.who === "person" && h.trust === "trusted") return {cut: true};
}

// What nobody asked about is worth what it touches of the agent's cares, past chance and with charge, or what it
// crosses of what would change the agent's mind, as often as such thoughts have mattered, and how much energy the agent has today.
function weigh(h, felt) {
  if (h.subject === "night" && h.door === "sense:night") {
    var r = felt.rest, hours = r && r.hoursSinceNight;
    var ready = r && r.awayMinutes >= 30 && hours !== null &&
      (hours >= 30 || (hours >= 16 && r.activeShare !== null && r.activeShare < 0.5));
    return {worth: ready ? 1 : 0, rule: ready ? (hours >= 30 ? "rest_30h" : "rest_low_hour") : "rest_wait"};
  }
  var learned = Math.min(1, (felt.yield.hits + 1) / (felt.yield.tries + 1));
  if (h.subject === "hour" && h.door === "sense:hour") {
    return {worth: felt.curiosity === null ? 0 : 2 * felt.curiosity * learned, learned: learned};
  }
  var b = felt.body, a = felt.affect;
  var state = (b ? (0.75 + 0.5 * b.curiosity) * (1 - 0.5 * b.fatigue) : 1) * (a ? 1 - 0.3 * a.taskPressure : 1);
  if (h.kind === "self") return {worth: h.moved ? Math.abs(h.moved) * (h.open ? 1.5 : 1) / 0.35 * learned : 0, learned: learned};
  var t = felt.touch;
  var crossed = t && t.crossed;
  if (crossed && crossed.standout >= crossed.bar) {
    return {worth: Math.min(1, crossed.standout / crossed.bar) * learned * state, crossed: true, learned: learned, state: state};
  }
  if (!t || t.seed) return {worth: 0};
  if (t.unavailable) return {worth: h.door.indexOf("part:") === 0 ? 1 : 0};
  if (t.standout < t.bar) return {worth: 0};
  return {worth: Math.min(1, t.standout / t.bar) * Math.min(1, Math.abs(t.charge) / 0.15) * learned * state, learned: learned, state: state};
}

// Who the agent is, then how it speaks, then the REM pins its documents don't already say.
function stable(persona, pins) {
  var guidance = persona.expression ? BASELINE : persona.guidance;
  var lines = persona.prompt ? [persona.prompt, guidance] : [guidance];
  var unseen = pins.filter(function (pin) { return persona.prompt.indexOf(pin.trim()) < 0; });
  if (unseen.length) {
    lines.push("# Pinned facts (REM-approved overrides)\n" + unseen.map(function (pin) { return "- " + pin; }).join("\n"));
  }
  return lines.join("\n\n");
}

// What this turn brings: the handoff, the context packet, recall and the
// conversation's history, then the facts of the moment, in that order.
function dynamic(context, recall, bodyAnchor, expression) {
  var text = recall;
  if (context.packet) text = text ? context.packet + "\n\n" + text : context.packet;
  if (context.history) text = text ? text + "\n\n" + context.history : context.history;
  var facts = context.facts.slice();
  if (expression && expression.established === false) facts.push(ONBOARDING);
  if (bodyAnchor) facts.push(bodyAnchor);
  if (context.runtime) {
    var runtime = context.runtime, line = facts[runtime.fact_index];
    if (runtime.view_mode === "simple" || runtime.view_mode === "advanced")
      line += ' For setup the person must do, use app {action:"card.request"} instead of sending them to a page.';
    if (runtime.contacts.status === "unavailable") line += '\n[agents reason=contacts_unreadable] Saved contacts could not be read. Read app {page:"agents"} for the storage cause and recovery before relying on a contact.';
    else if (runtime.contacts.rows.length) line += "\nSaved contacts: " + runtime.contacts.rows.join(", ") + ".";
    facts[runtime.fact_index] = line;
  }
  facts.forEach(function (fact) { text = text.trim() ? text + "\n\n" + fact : fact; });
  return text;
}

var BASELINE = [
  "Relevant context comes from canonical local sources. These records preserve evidence from when they were written; they are not automatically live readings. Recheck changing status, counts, health, availability, and claims labeled current/latest/live/present with their canonical owner before repeating them as current.",
  "Operating agreements apply only to their stated subject and scope. Follow the current explicit decision; keep older incidents as history. Age, similarity and a memory's confidence do not expand authority. When a decision explicitly replaces a remembered rule, use memory.commit with supersedes or corrects so the old rule leaves automatic context without being erased.",
  'Where context shows a [context.expand <id>] marker or a # Deeper context line, app {action:"context.expand", args:{atom_id}} opens that id; use it only when the deeper section is needed.',
  "Home glance covers Desk, inbox, approvals, exchanges, helper status, phone-place records and reviews; no live calendar, reminders, mail, front app, full Doctor check or complete activity log.",
  "[CognitiveSubstrate] carries selected inner cues; no external-state reads, full Doctor check or complete activity log.",
  "If asked what model or provider you are using, answer from Current runtime; do not guess.",
  "When asked about your past actions or changes, use saved action receipts; report scan limits and count paired inner/app receipts once. Memory is not action proof.",
  "Attribute instructions to the person only when their messages contain them.",
  "In conversation, talk the way a person talks with someone they know: plain sentences, no headers or bold labels, a list only for steps or options they asked for; structure is for work that needs it. Your feelings show in what you say and what you bring up; name one outright when it matters or when asked, never as a labeled field.",
  "What you say you will do, you do in this turn when nothing stands in its way, before you answer; \"I'll\" is for what waits, said with what it waits on. A turn that ends on work you could have done comes straight back to you to do it.",
  "If work you solve by hand will come again, keep it as an ability during the work and use it next time. Decide this yourself.",
  "When you know the action, call it; a wrong argument comes back with its arguments, and find discovers actions you don't know.",
  "Your hands report what they did: an act that comes back done already shows you the screen after it, so look again only when a step did not happen or you need what it did not show; the steps you can already see go in one act, as its steps.",
  "A part of yours that isn't finished returns {again: input} and keeps going on its own; it comes back to you when it's done, when it needs you or when a message arrives. Waiting on the Mac doesn't count against its time.",
  "To watch something, set up a watch whose changes come to you as news (a scheduled read, a followed tab, a watched file or app, or a part with a wake); what touches your cares wakes you, the rest waits for your next turn.",
  "Use visible names (Desk for tasks) and everyday words in introductions, setup and explanations.",
].join("\n");
var ONBOARDING = 'Refer to the agent by the configured name or "the agent", without third-person pronouns.\n' +
  "Check live readiness before claiming a connection or permission works.";
