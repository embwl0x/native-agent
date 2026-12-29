// Blueprint: | `page-agent+waits.js` | A wait held by one element, one region or one text, answered by the page's own changes |

globalThis.__nativeAgentWaits = (page, fields) => {
  const { requireActionableSnapshotNode, snapshotTab, controlIdentity, elementKind, accessibleName, snapshotText, safeValue, checkedState,
    linkURL, isVisible, isEffectivelyDisabled, stableElementPath, composedElementWalk, reading, normalizedText, contentKey, bounded,
    nextTask, pageError, activeRuns, cancelledActions, elementLimit } = page;
  const { protectedField, readText } = fields;
  // A text wait reads the whole page at each change; it takes at most a twentieth of the page's time.
  const CHECK_SHARE = 20;
  const EVENTS = ["transitionend", "animationend", "load", "visibilitychange", "focusin", "focusout", "input", "change"];

  let lastWait = null;

  function hold(message, { roots, sized, spaced }, answer) {
    const run = { tabId: message.tabId, actionId: message.actionId, stopReason: null };
    return new Promise((resolve, reject) => {
      const sizes = new ResizeObserver(() => run.changed());
      let nextRead = null, expired = false, cost = 0;
      const end = (settle, value) => {
        clearTimeout(deadline);
        clearTimeout(nextRead);
        sizes.disconnect();
        window.removeEventListener("resize", run.changed);
        for (const root of roots) for (const event of EVENTS) root.removeEventListener(event, run.changed, true);
        activeRuns.delete(run);
        cancelledActions.delete(run.actionId);
        settle(value);
      };
      const read = () => {
        clearTimeout(nextRead);
        nextRead = null;
        if (!activeRuns.has(run)) return;
        try {
          if (run.stopReason) throw pageError(run.stopReason, `The wait stopped: ${run.stopReason}.`);
          const began = performance.now();
          const { again, ...found } = answer();
          cost = performance.now() - began;
          if (found.ended !== "deadline" || expired) end(resolve, found);
          else if (again !== undefined) nextRead = setTimeout(read, again);
        } catch (error) { end(reject, error); }
      };
      let due = false;
      run.changed = () => {
        if (due) return;
        due = true;
        const next = () => { due = false; read(); };
        if (spaced) setTimeout(next, cost * CHECK_SHARE);
        else void nextTask().then(next);
      };
      run.wake = read;
      const deadline = setTimeout(() => { expired = true; read(); }, message.timeoutMs);
      activeRuns.add(run);
      for (const root of roots) for (const event of EVENTS) root.addEventListener(event, run.changed, true);
      window.addEventListener("resize", run.changed);
      if (sized) sizes.observe(sized);
      read();
    });
  }

  function waitForNodeState(message) {
    const element = requireActionableSnapshotNode(message.snapshotId, message.nodeId, "wait");
    if (snapshotTab(message.snapshotId) !== message.tabId) throw pageError("tab_not_owned", "The node wait stopped: tab_not_owned.");
    const began = { element, control: controlIdentity(element), label: controlLabel(element), path: stableElementPath(element),
      ...(message.state === "changed" ? { content: rowContent(element) } : {}),
      ...(message.state === "settled" ? { region: regionContent(element), since: performance.now() } : {}),
      present: new WeakSet(composedElementWalk(document, elementLimit).elements.filter(other => other.localName === element.localName)) };
    lastWait = { began, message };
    const roots = [];
    for (let root = element.getRootNode(); root; root = root.host?.getRootNode()) roots.push(root);
    return hold(message, { roots, sized: element, spaced: message.state === "settled" }, () => {
      const answer = waitAnswer(began, message);
      const label = element.isConnected ? controlLabel(element) : null;
      return { snapshotId: message.snapshotId, nodeId: message.nodeId, state: message.state, ...answer,
        ...(label !== null && began.label !== null && label !== began.label ? { nameBefore: began.label, nameNow: label } : {}) };
    });
  }

  function holdsNow(actionId) {
    if (lastWait?.message.actionId !== actionId) return undefined;
    const { began, message } = lastWait;
    return message.state === "settled" && began.element.isConnected ? regionContent(began.element) === began.region
      : waitAnswer(began, message).matched;
  }

  function waitForText(message) {
    const needle = normalizedText(message.text).toLocaleLowerCase();
    return hold(message, { roots: [document], sized: document.documentElement, spaced: true }, () => {
      const matched = reading(() => composedElementWalk(document.body ?? document, elementLimit).elements
        .some(element => isVisible(element) && !protectedField(element)
          && normalizedText(snapshotText(element) || accessibleName(element, "")).toLocaleLowerCase().includes(needle)));
      return { text: message.text, matched, ended: matched ? "text_shown" : "deadline",
        ...(matched ? {} : { reason: "The page did not show this text in the time given." }) };
    });
  }

  function rowContent(element) {
    if (protectedField(element)) return null;
    const text = snapshotText(element);
    return JSON.stringify([text, accessibleName(element, text), safeValue(element), checkedState(element), linkURL(element),
      element.getAttribute("aria-expanded"), element.getAttribute("aria-selected"), isEffectivelyDisabled(element), regionContent(element)]);
  }

  function regionContent(element) { return contentKey(normalizedText(readText(element))); }

  function controlLabel(element) {
    return ["button", "link", "input", "select", "option", "menuitem", "tab"].includes(elementKind(element)) && isVisible(element)
      ? bounded(normalizedText(accessibleName(element, snapshotText(element))), 160) : null;
  }

  function waitAnswer(began, { state, settleMs }) {
    const { element, control, path, present } = began;
    if (!element.isConnected || element.ownerDocument !== document) {
      const successor = composedElementWalk(document, elementLimit).elements.find(other => !present.has(other)
        && controlIdentity(other) === control && isVisible(other) && stableElementPath(other) === path);
      if (successor) return { matched: false, ended: "replaced",
        reason: "The page replaced this element with a new copy of it. Read the page and wait on the new one." };
      return { matched: state === "hidden", ended: "gone", ...(state === "hidden" ? {} : { reason: "The element left the page during the wait." }) };
    }
    if (controlIdentity(element) !== control) {
      return { matched: false, ended: "became_another", stateHoldsNow: holds(began, state),
        reason: "The element became another kind of control, or its link another address, during the wait. Read the page before relying on it." };
    }
    if (state === "settled") {
      const region = regionContent(element);
      if (region !== began.region) { began.region = region; began.since = performance.now(); }
      const left = settleMs - (performance.now() - began.since);
      return left <= 0 ? { matched: true, ended: "state_reached" }
        : { matched: false, ended: "deadline", again: left, reason: `This part of the page did not stay unchanged for ${settleMs} ms.` };
    }
    const matched = holds(began, state);
    return matched ? { matched, ended: "state_reached" }
      : { matched, ended: "deadline", reason: state === "changed" ? "This part of the page did not change in the time given."
        : `The element did not become ${state} in the time given.` };
  }

  function holds(began, state) {
    const { element } = began;
    switch (state) {
      case "visible": return isVisible(element);
      case "hidden": return !isVisible(element);
      case "enabled": return !isEffectivelyDisabled(element);
      case "disabled": return isEffectivelyDisabled(element);
      case "changed": return rowContent(element) !== began.content;
      case "settled": return false;
      default: throw pageError("invalid_wait_state", "The requested element wait state is unsupported.");
    }
  }

  return { waitForNodeState, waitForText, holdsNow };
};
