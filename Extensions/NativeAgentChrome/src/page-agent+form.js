// Blueprint: | `page-agent+form.js` | The controls a page read showed, the form, section and requested state an act is held to, and whether a form only searches |

globalThis.__nativeAgentForm = (page, fields) => {
  const { requireEnabledNode, requireModalAdmission, openModals, isVisible, isEditable, isSelectable, isCheckable, checkedState, composedParent,
    accessibleName, snapshotText, currentNodeIdentity, stableElementPath, generation, normalizedText, bounded, contentKey, pageError } = page;
  const { withholds, secretKind, readText, readField, holds, unfit } = fields;
  const ACTS = ["click", "fill", "type", "clear", "select", "set_checked"];
  const HEADINGS = "h1, h2, h3, h4, h5, h6, [role=heading], legend";
  const GROUPS = "fieldset, section, [role=group], [role=radiogroup], [role=region]";
  const HOLDABLE = "button, input, select, textarea, [role=button]";
  const SENDERS = "button:not([type]), button[type=submit i], input[type=submit i], input[type=image i]";
  const MOVED = ["node_stale", "node_identity_changed", "form_changed", "section_changed"];
  const CONTROLS = "input:not([type=hidden]), select, textarea, [contenteditable]:not([contenteditable=false])";
  let read = { captureId: null, controls: new Map() };
  let sections = { generation: null, known: new Map() };
  let held = null;
  let edits = new WeakMap();

  const takesValue = element => isEditable(element) || isSelectable(element) || isCheckable(element, element.getAttribute("role"));
  const quoted = text => `"${bounded(normalizedText(text), 120)}"`;

  function editingHost(element) {
    if (!element.isContentEditable) return element;
    let host = element;
    for (let parent = composedParent(host); parent?.isContentEditable; parent = composedParent(host)) host = parent;
    return host;
  }

  function knownAs(element, shown = null) {
    if (!takesValue(element)) return shown ?? currentNodeIdentity(element);
    return JSON.stringify([element.localName, element.type ?? null, element.getAttribute("role"), element.getAttribute("id"), element.getAttribute("name"),
      bounded(normalizedText(accessibleName(element, "")), 500)]);
  }

  function ownerOf(element) {
    if (element.form instanceof HTMLFormElement) return element.form;
    return page.settled(element, "formOwner", (current, above) =>
      current.matches("form, [role=form], [role=search]") ? current : above ?? null);
  }

  function headingIn(element) {
    const headings = element.matches(HEADINGS) ? [element] : [...element.querySelectorAll(HEADINGS)];
    return bounded(normalizedText(headings.length ? readText(headings.at(-1)) : ""), 160);
  }

  function sectionOf(element, owner = ownerOf(element)) {
    if (sections.generation !== generation()) sections = { generation: generation(), known: new Map() };
    const passed = [];
    let current = element, section = "";
    while (current) {
      if (sections.known.has(current)) { section = sections.known.get(current); break; }
      passed.push(current);
      const before = current.previousElementSibling;
      if (before) section = headingIn(before);
      current = before ?? composedParent(current);
      if (section || current === owner) break;
      if (!before && current?.matches(GROUPS)) section = bounded(normalizedText(accessibleName(current, "")), 160);
      if (section) break;
    }
    for (const element of passed) sections.known.set(element, section);
    return section;
  }

  function senderOf(element, owner) {
    if (element.matches(SENDERS)) return element;
    return page.once(owner, "sender", () => !owner.hasAttribute("id") ? owner.querySelector(SENDERS)
      : [...owner.getRootNode().querySelectorAll(SENDERS)].find(control => ownerOf(control) === owner) ?? null);
  }

  function isSender(element) { return element.matches(SENDERS) && ownerOf(element) !== null; }

  function onlySearches(element) {
    const owner = ownerOf(element);
    if (!owner) return element.matches("input[type=search i]");
    const method = senderOf(element, owner)?.getAttribute("formmethod") ?? owner.getAttribute("method");
    if ((method ?? "get").toLowerCase() !== "get" || owner.querySelector("input[type=password i], input[type=file i]")) return false;
    return owner.closest("search, [role=search]") !== null || owner.querySelector("input[type=search i]") !== null;
  }

  function sendingOf(element, owner) {
    const button = senderOf(element, owner);
    const said = name => button?.getAttribute(`form${name}`) ?? owner.getAttribute(name);
    let address = said("action");
    if (address) {
      try { address = new URL(address, document.baseURI).href; } catch {}
    } else if (owner instanceof HTMLFormElement) address = location.href;
    const name = button?.getAttribute("name");
    return JSON.stringify([address, (said("method") ?? "get").toLowerCase(), said("enctype"), said("target"),
      button && [button.localName, button.type, button.getAttribute("id"), name, name ? button.getAttribute("value") : null]]);
  }

  function boundTo(element) {
    const owner = ownerOf(element), sending = owner && sendingOf(element, owner);
    return { owner, sending };
  }

  function formKey(owner, sending) {
    return owner && JSON.stringify([owner.getAttribute("id"), owner.getAttribute("name"), owner.getAttribute("role"),
      contentKey(sending), normalizedText(accessibleName(owner, ""))]);
  }

  function factOf(element, shown = null) {
    const { owner, sending } = boundTo(element);
    return { known: knownAs(element, shown), owner, sending, key: formKey(owner, sending),
      section: owner || takesValue(element) || element.matches(HOLDABLE) ? sectionOf(element, owner) : null };
  }

  function submittedFields(owner) {
    const controls = owner instanceof HTMLFormElement
      ? Reflect.get(HTMLFormElement.prototype, "elements", owner)
      : owner.querySelectorAll("input, textarea, select");
    return Array.from(controls).filter(field => !field.matches("fieldset, output, button, input:is([type=submit i], [type=reset i], [type=button i])"));
  }

  function fieldValue(field) {
    if (field.type === "checkbox" || field.type === "radio") return field.checked;
    const value = field.localName === "select"
      ? JSON.stringify(Array.from(field.selectedOptions, option => [option.value, option.matches(":disabled")]))
      : field.value;
    return typeof value === "string" && fields.protectedField(field) ? contentKey(value) : value;
  }

  function edited(field) {
    edits.set(field, { value: fieldValue(field) });
    if (field.type === "radio" && field.checked && field.name && field.form) {
      for (const other of submittedFields(field.form)) {
        if (other !== field && other.type === "radio" && other.name === field.name) edits.set(other, { value: false });
      }
    }
  }

  function fieldIdentity(field) {
    return JSON.stringify([field.type, field.name, field.matches(":disabled"), field.dirName,
      field.dirName && field.matches(":dir(rtl)"), field.type === "checkbox" || field.type === "radio" ? field.value : null]);
  }

  function fieldProof(field) {
    const ref = new WeakRef(field), key = fieldIdentity(field), edit = edits.get(field);
    const opaque = !field.matches("input, textarea, select"), seen = generation();
    const value = fieldValue(field), files = Array.from(field.files ?? []);
    return (current, target, original) => {
      const previous = ref.deref();
      if (current !== previous && (opaque || current !== target || previous !== original)) return false;
      if (fieldIdentity(current) !== key || (opaque && generation() !== seen)) return false;
      const latest = edits.get(current);
      if (latest !== edit) return latest?.value === fieldValue(current);
      return value === fieldValue(current) && files.length === (current.files?.length ?? 0)
        && files.every((file, index) => current.files[index] === file);
    };
  }

  function submissionProof(owner) {
    return owner && page.once(owner, "submission", () => {
      const proofs = submittedFields(owner).map(fieldProof);
      return (form, target, original) => {
        const current = submittedFields(form);
        return current.length === proofs.length && proofs.every((matches, index) => matches(current[index], target, original));
      };
    });
  }

  function formName(owner) {
    const label = normalizedText(accessibleName(owner, ""));
    if (label) return bounded(label, 160);
    const heading = owner.querySelector(HEADINGS);
    return (heading && bounded(normalizedText(readText(heading)), 160)) || sectionOf(owner, null);
  }

  function observed(message, element, identity, shown, actions, fact) {
    const secret = secretKind(element);
    if (secret) return { secret };
    const control = actions.some(action => ACTS.includes(action)) || element.matches(HOLDABLE);
    const endpoint = actions.includes("drag") || actions.includes("drop");
    if (!control && !(endpoint && ownerOf(element))) return {};
    fact ??= factOf(element, shown);
    const { owner, key, section } = fact;
    if (control && message.passive !== true) {
      if (read.captureId !== message.captureId) read = { captureId: message.captureId, controls: new Map() };
      read.controls.set(identity, { ...fact, element: new WeakRef(element), owner: owner && new WeakRef(owner),
        submission: submissionProof(owner) });
    }
    if (!owner && !takesValue(element)) return {};
    const name = owner ? page.once(owner, "formName", () => formName(owner)) : "";
    return { form: { path: owner && stableElementPath(owner), key, name, section } };
  }

  function described(option) {
    const group = option.parentElement?.localName === "optgroup" ? option.parentElement : null;
    const value = String(option.value), label = normalizedText(option.label ?? option.textContent ?? value);
    return { option, value, label, group: group?.label ?? null, disabled: option.disabled || group?.disabled === true };
  }

  function describeChoice({ label, value, group }) {
    return quoted(label === value ? value : `${label}=${value}`) + (group === null ? "" : ` in ${quoted(group)}`);
  }

  function sameChoice(element, choice) {
    const { option, value, label, group, disabled } = choice;
    const now = described(option);
    return option.closest("select") === element && now.value === value && now.label === label && now.group === group && now.disabled === disabled;
  }

  function choose(element, words) {
    const plain = text => normalizedText(text).toLowerCase();
    const options = Array.from(element.options ?? [], described), withheld = withholds(element);
    if (!element.multiple && words.length !== 1) throw pageError("invalid_selection", "This list takes exactly one choice.");
    const chosen = words.map(word => {
      const named = same => options.filter(each => [each.value, each.label, `${each.label}=${each.value}`].some(text => same(text)));
      let matches = named(text => text === word);
      if (!matches.length) matches = named(text => plain(text) === plain(word));
      const open = matches.filter(each => !each.disabled);
      if (open.length === 1) return open[0];
      if (open.length) throw pageError("option_ambiguous", `More than one choice reads ${quoted(word)}${withheld ? "" : `: ${open.slice(0, 6).map(describeChoice).join(", ")}`}. Name it as label=value.`);
      if (matches.length) throw pageError("option_disabled", `The choice ${quoted(word)} is disabled.`);
      if (withheld) throw pageError("option_not_found", `No choice reads ${quoted(word)}. This list's choices are protected and are not shown.`);
      const near = options.filter(each => plain(word) && plain(each.label).includes(plain(word)));
      throw pageError("option_not_found", `No choice reads ${quoted(word)}. ${near.length ? "Close to it" : "The choices"}: `
        + ((near.length ? near : options).slice(0, 12).map(describeChoice).join(", ") || "none") + ".");
    });
    return [...new Set(chosen)];
  }

  function selectRead(element, offset) {
    const options = Array.from(element.options, option => ({ ...described(option), selected: option.selected }));
    const multiple = element.multiple, withheld = withholds(element);
    const shown = withheld ? [] : options.slice(offset, offset + 100);
    const info = { multiple, optionCount: withheld ? 0 : options.length,
      optionsTruncated: !withheld && (offset > 0 || shown.length < options.length),
      ...(withheld ? { optionsWithheld: true } : {}),
      options: shown.map(({ value, label, selected, disabled, group }) => ({
        value: value.length <= 1024 ? value : null, valueUnavailable: value.length > 1024,
        label: bounded(label, 500), selected, disabled, group: group === null ? null : bounded(group, 500),
      })) };
    return { info, proof: () => {
      const end = offset + info.options.length;
      const recorded = options.map(({ option, ...choice }) => choice);
      return (current, chosen) => {
        if (current.multiple !== multiple || current.options.length !== recorded.length || recorded.some((choice, i) => {
          const option = current.options[i];
          return choice.selected !== option.selected || !sameChoice(current, { ...choice, option });
        })) {
          throw pageError("node_stale", "The select choices changed. Read a fresh snapshot before selecting.");
        }
        if (!withheld && chosen.some(({ option }) => option.index < offset || option.index >= end)) {
          throw pageError("option_not_observed", "The requested choice was outside the bounded observed choices.");
        }
      };
    } };
  }

  function choicesFor(message, element) {
    if (!isHeld(message.snapshotId)) {
      const chosen = choose(element, message.values);
      page.requireChoices(message, element, chosen);
      return chosen;
    }
    const entry = held.entries.get(message.nodeId);
    return entry.choices ??= choose(element, entry.asked.choices);
  }

  function isChosen(element, choices) {
    return element.selectedOptions.length === choices.length && choices.every(choice => choice.option.selected && sameChoice(element, choice));
  }

  function selectionState(entry) {
    return { selected: entry.asked.act === "select" ? Array.from(entry.element.selectedOptions, described) : stateOf(entry),
      satisfied: satisfied(entry) };
  }

  function changedSince(entry, previous, current) {
    if (previous.satisfied !== current.satisfied) return true;
    if (entry.asked.act !== "select") return previous.selected !== current.selected;
    return !isChosen(entry.element, previous.selected);
  }

  function canEcho(choices) {
    return choices.every(({ label, value }) => label.length + value.length + 1 <= 1024);
  }

  function stateOf({ element, asked }) {
    if (asked.act === "select") return Array.from(element.selectedOptions ?? [], option => normalizedText(option.label)).join(", ");
    if (asked.act === "set_checked") return checkedState(element) === true ? "on" : checkedState(element) === false ? "off" : "neither on nor off";
    return readField(editingHost(element));
  }

  function satisfied({ element, asked, choices }) {
    if (!element.isConnected) return false;
    if (asked.act === "select") return Boolean(choices) && isChosen(element, choices);
    if (asked.act === "set_checked") return checkedState(element) === asked.checked;
    return holds(editingHost(element), asked.value);
  }

  function nameOf({ element, asked }) {
    return bounded(normalizedText(accessibleName(element, "") || (takesValue(element) ? "" : snapshotText(element)) || asked.label), 120);
  }

  function isWithheld(entry) { return entry.withheld ||= withholds(editingHost(entry.element)); }

  function reads(entry) { return isWithheld(entry) ? {} : { reads: bounded(stateOf(entry), 500) }; }

  function attempt(work) {
    try { work(); return null; }
    catch (error) { return { code: error.code ?? "page_action_failed", reason: error.message }; }
  }

  function requireSame(entry) {
    const { element, asked } = entry, name = quoted(nameOf(entry));
    if (!element.isConnected || element.ownerDocument !== document) throw pageError("node_stale", `${name} left the page.`);
    if (entry.isSubmit && entry.matchesContext && !entry.matchesContext(element)) {
      throw pageError("node_stale", `${name} is no longer in the same place or row.`);
    }
    const now = factOf(element);
    if (now.known !== entry.known) throw pageError("node_identity_changed", `${quoted(asked.label)} is no longer the control that was read; the page now shows ${name}.`);
    if (now.owner !== entry.owner) throw pageError("form_changed", `${name} now belongs to another form.`);
    if (now.sending !== entry.sending || now.key !== entry.key) {
      throw pageError("form_changed", `The form ${name} is in is no longer the one that was read, or sends somewhere else.`);
    }
    if (now.section !== entry.section) throw pageError("section_changed", `${name} now stands under ${quoted(now.section)}, not ${quoted(entry.section)}.`);
    for (const choice of entry.choices ?? []) {
      if (!sameChoice(element, choice)) {
        throw pageError("option_changed", `The choice ${isWithheld(entry) ? "" : `${describeChoice(choice)} `}of ${name} is no longer the one that was held.`);
      }
    }
    if (attempt(() => requireEnabledNode(element, asked.act))) throw pageError("node_disabled", `${name} is disabled.`);
  }

  function requireReachable({ element }, modals) {
    const secret = secretKind(element);
    if (secret) throw pageError("protected_field", `This is a ${secret === "code" ? "one-time code" : "password"} field: the user types it themself in Chrome.`);
    if (!isVisible(element)) throw pageError("node_not_visible", "It is not visible on the page.");
    requireModalAdmission(element, modals);
  }

  function requireFitting(entry, waitsOnEarlier) {
    const { element, asked } = entry;
    if (asked.act === "fill") {
      if (!isEditable(element)) throw pageError("node_not_editable", "It does not take text now.");
      const refused = unfit(element, asked.value);
      if (refused) throw pageError(refused.code, refused.message);
    } else if (asked.act === "set_checked") {
      const role = element.getAttribute("role");
      if (!isCheckable(element, role)) throw pageError("node_not_actionable", "It cannot be turned on or off.");
      if (!asked.checked && checkedState(element) === true && (element.type === "radio" || role === "radio" || role === "menuitemradio")) {
        throw pageError("radio_stays_on", "One choice of a group is turned off by turning on another; name the one to turn on.");
      }
    } else if (asked.act === "select") {
      if (!isSelectable(element)) throw pageError("node_not_actionable", "It is not a list to choose from now.");
      try { entry.choices = choose(element, asked.choices); }
      catch (error) { if (!waitsOnEarlier || error.code !== "option_not_found") throw error; }
    }
  }

  function hold(message) {
    const entries = new Map(), answers = [];
    let refused = false, waitsOnEarlier = false;
    held = null;
    const modals = openModals();
    for (const asked of [...message.fields, ...(message.submit ? [message.submit] : [])]) {
      const known = read.controls.get(asked.element), element = known?.element.deref(), isSubmit = asked === message.submit;
      if (!element) throw pageError("node_stale", `${quoted(asked.label)} is no longer on the page that was read.`);
      const entry = { ...known, id: asked.id, asked, element, isSubmit, owner: known.owner?.deref() ?? null };
      const changed = attempt(() => requireSame(entry));
      if (MOVED.includes(changed?.code)) throw pageError(changed.code, changed.reason);
      const issue = attempt(() => { requireReachable(entry, modals); if (!isSubmit) requireFitting(entry, waitsOnEarlier); }) ?? (isSubmit ? null : changed);
      const done = !isSubmit && !issue && satisfied(entry);
      if (issue) refused = true;
      if (asked.act === "select" && !done) waitsOnEarlier = true;
      entries.set(asked.id, entry);
      answers.push({ id: asked.id, name: nameOf(entry), ...(isSubmit ? { ready: !changed, ...(changed ?? {}) } : { satisfied: done, ...reads(entry) }),
        ...(entry.choices && !isWithheld(entry) && canEcho(entry.choices) ? { chosen: entry.choices.map(({ label, value }) => `${label}=${value}`) } : {}), ...(issue ? { issue } : {}) });
    }
    const [first, ...rest] = entries.values(), stranger = rest.find(entry => entry.owner !== first.owner && (entry.owner || !entry.isSubmit));
    if (stranger) throw pageError("forms_mixed", `${quoted(nameOf(first))} and ${quoted(nameOf(stranger))} do not stand in one form. Fill and send one form at a time.`);
    if (new TextEncoder().encode(JSON.stringify(answers)).length > message.replyBytes) {
      for (const answer of answers) delete answer.chosen;
    }
    if (refused) return { held: false, controls: answers };
    const owners = new Set(first.owner ? [first.owner] : []);
    held = { id: message.holdId, entries, owners, states: new Map(), controls: new WeakSet(controlsIn(owners)),
      submission: first.submission && (() => first.submission(first.owner)) };
    for (const entry of entries.values()) if (!entry.isSubmit) held.states.set(entry.id, selectionState(entry));
    return { held: true, controls: answers };
  }

  function controlsIn(owners) {
    return [...owners].flatMap(owner => [...owner.querySelectorAll(CONTROLS)]).filter(isVisible);
  }

  function isHeld(id) { return held !== null && held.id === id; }

  function requireHeld(id, action, modals) {
    const entry = held.entries.get(id);
    if (!entry) throw pageError("node_stale", "That control is not one of the ones this form is held to.");
    requireSame(entry);
    requireReachable(entry, modals);
    if (![entry.asked.act, "keypress"].includes(action)) throw pageError("node_not_actionable", `${quoted(nameOf(entry))} is held for another act.`);
    return entry.element;
  }

  function requireRequested() {
    const fields = [...held.entries.values()].filter(entry => !entry.isSubmit);
    for (const entry of fields) requireSame(entry);
    const differing = fields.filter(entry => !satisfied(entry));
    if (differing.length) throw pageError("requested_state_differs", "Not sent: " + differing.map(entry => quoted(nameOf(entry)) + (isWithheld(entry)
      ? " does not hold what was asked" : ` reads ${quoted(stateOf(entry))}, which is not what was asked`)).join("; ") + ".");
    if (held.submission && !held.submission()) throw pageError("form_changed", "The form would send different values. Read it again before sending.");
  }

  function after(id) {
    const changed = [];
    for (const entry of held.entries.values()) {
      if (entry.isSubmit) continue;
      const state = selectionState(entry);
      if (entry.id !== id && changedSince(entry, held.states.get(entry.id), state)) {
        changed.push({ id: entry.id, name: nameOf(entry), satisfied: state.satisfied, ...reads(entry) });
      }
      held.states.set(entry.id, state);
    }
    const appeared = controlsIn(held.owners).filter(element => !held.controls.has(element));
    for (const element of appeared) held.controls.add(element);
    const order = [...held.entries.values()], at = order.findIndex(entry => entry.id === id);
    const next = order.slice(at + 1).find(entry => entry.isSubmit || !satisfied(entry));
    const blocked = next && attempt(() => requireHeld(next.id, next.asked.act));
    return { changed, ...(next ? { next: { id: next.id, name: nameOf(next), ready: !blocked, ...(blocked ?? {}) } } : {}),
      ...(appeared.length ? { appeared: appeared.slice(0, 6).map(element => bounded(normalizedText(accessibleName(element, "")), 80) || "an unnamed field") } : {}) };
  }

  async function withForm(message, result) {
    const value = await result;
    return isHeld(message.snapshotId) ? { ...value, form: after(message.nodeId) } : value;
  }

  function letGo(id) { if (isHeld(id)) held = null; }

  function release() { held = null; edits = new WeakMap(); read = { captureId: null, controls: new Map() }; }

  return { observed, factOf, submissionProof, edited, editingHost, boundTo, takesValue, isSender, onlySearches, selectRead, canEcho,
    choicesFor, isChosen, hold, isHeld, requireHeld, requireRequested, withForm, letGo, release };
};
