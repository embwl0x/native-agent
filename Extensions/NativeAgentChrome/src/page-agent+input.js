// Blueprint: | `page-agent+input.js` | Clicks, drags, text, choices and switches on a page's own controls, whether the page itself shows that a press leaves nothing behind it, and the receipt of what each did |

globalThis.__nativeAgentInput = (page, fields, form) => {
  const { requireActionableSnapshotNode, requireEnabledNode, requireModalAdmission, isVisible, isEditable, isSequentialEditable,
    isCheckable, checkedState, controlIdentity, composedParent, elementShadowRoot, openModals, modalName,
    linkURL, bounded, nextTask, pageError } = page;
  const { withholds, secretKind, readField, discloseField, landing, unfit, refusal, unexpectedPlace } = fields;
  const MOVING_KEYS = ["Tab", "Escape", "ArrowUp", "ArrowDown", "ArrowLeft", "ArrowRight", "Home", "End", "PageUp", "PageDown"];
  const { editingHost, boundTo } = form;
  const targets = new Map();
  let press = null;

  function release(actionId) {
    targets.get(actionId)?.listening.abort();
    targets.delete(actionId);
  }

  function releaseAll() { press = null; for (const id of [...targets.keys()]) release(id); }

  function forgetKey(actionId) {
    const target = targets.get(actionId);
    if (target) target.expectedKeydown = null;
  }

  function invalidate() { press = null; for (const target of targets.values()) { target.expectedKeydown = null; target.invalidated = true; } }

  function takesKeydown(event) {
    for (const target of targets.values()) {
      const expected = target.expectedKeydown;
      if (expected && activeElement() === target.host && performance.now() < target.expiresAt
        && Object.keys(expected).every(key => event[key] === expected[key])) {
        target.expectedKeydown = null;
        return true;
      }
    }
    return false;
  }

  function controlState(element) {
    return { checked: typeof element.checked === "boolean" ? element.checked : null,
      ...Object.fromEntries(["aria-checked", "aria-expanded", "aria-pressed", "aria-selected"].map(name => [name, element.getAttribute(name)])) };
  }

  function controlChange(before, element) {
    const changed = Object.entries(controlState(element)).filter(([name, to]) => to !== before[name]);
    return changed.length ? Object.fromEntries(changed.map(([name, to]) => [name, { from: before[name], to }])) : null;
  }

  function enclosingLink(element) {
    for (let current = element; current; current = composedParent(current)) {
      if (["a", "area"].includes(current.localName)) return current;
    }
    return null;
  }

  function opensAnotherTab(link) {
    if (!link || link.hasAttribute("download") || !linkURL(link)) return false;
    const target = (link.getAttribute("target") ?? document.querySelector("base[target]")?.getAttribute("target") ?? "").trim();
    return target !== "" && !/^_(self|parent|top)$/i.test(target) && !document.querySelector(`iframe[name="${CSS.escape(target)}"], frame[name="${CSS.escape(target)}"]`);
  }

  function onlyOpens(link) {
    const address = linkURL(link);
    if (!address || link.getAttribute("role") === "button"
      || [...link.attributes].some(({ name, value }) => /^(post|put|patch|delete)$/i.test(value) || /-(post|put|patch|delete)$/i.test(name))) return false;
    const to = new URL(address), here = new URL(location.href);
    return to.origin !== here.origin || to.pathname !== here.pathname || to.search !== here.search
      || (to.hash.length > 1 && document.getElementById(to.hash.slice(1)) !== null);
  }

  function pressStaysInside(element) {
    for (let current = element; current; current = composedParent(current)) {
      if (form.isSender(current)) return form.onlySearches(current);
      if (["a", "area"].includes(current.localName)) return onlyOpens(current);
      if (form.takesValue(current) || current.matches("summary, option, [role=option], [role=tab], [aria-expanded], [aria-haspopup]")) return true;
      if (current.localName === "label" && current.control) return form.takesValue(current.control);
      if (current.matches("button, input, [role=button], [role=link], [role=menuitem]")) return false;
    }
    return false;
  }

  function keyStaysInside(host, spec) {
    const [, held, key] = /^((?:(?:Alt|Control|Meta|Shift)\+)*)([^]+)$/.exec(spec);
    if (/Alt|Control|Meta/.test(held)) return false;
    if (MOVING_KEYS.includes(key)) return true;
    const enter = key === "Enter" || key === "NumpadEnter", editable = isEditable(host);
    if (enter && host.localName === "input") return form.onlySearches(host);
    if (editable) return !enter;
    return (enter || key === "Space") && pressStaysInside(host);
  }

  function requireInside(asked, stays) {
    if (asked === true && !stays()) throw pageError("effect_not_shown", "The page does not show what this sets off; nothing was sent.");
  }

  function activateControl(element) {
    if (element instanceof SVGElement) {
      element.dispatchEvent(new MouseEvent("click", { bubbles: true, composed: true, cancelable: true, button: 0 }));
    } else {
      element.click();
    }
  }

  async function clickNode(message, action) {
    const double = action === "double_click";
    const modals = double || form.isHeld(message.snapshotId) ? openModals() : [];
    const element = requireActionableSnapshotNode(message.snapshotId, message.nodeId, action, modals, message);
    if (form.isHeld(message.snapshotId)) form.requireRequested();
    requireInside(message.onlyInside, () => pressStaysInside(element));
    const link = enclosingLink(element), destination = link && linkURL(link);
    const parent = composedParent(element);
    let openIn = null;
    const away = event => {
      if (event.isTrusted || event.defaultPrevented || !event.composedPath().includes(link)) return;
      event.preventDefault();
      openIn = linkURL(link);
    };
    const intercepts = opensAnotherTab(link);
    watchPress(message, element, modals, destination);
    if (intercepts) window.addEventListener("click", away);
    try {
      activateControl(element);
      if (double) {
        const recheck = () => {
          if (composedParent(element) !== parent || requireActionableSnapshotNode(message.snapshotId, message.nodeId, action) !== element) {
            throw pageError("node_identity_changed", "The double-click target changed.");
          }
        };
        try {
          recheck();
          activateControl(element);
          recheck();
          element.dispatchEvent(new MouseEvent("dblclick", { bubbles: true, composed: true, detail: 2, button: 0 }));
        } catch {
          throw pageError("action_outcome_unknown", "A click was dispatched but the full double click could not be confirmed. Observe before acting again.");
        }
      }
    } catch (error) {
      if (error.code === "action_outcome_unknown") throw error;
      throw pageError("action_outcome_unknown", "The click began but its effect could not be confirmed. Check before repeating it.");
    } finally { if (intercepts) window.removeEventListener("click", away); }
    await nextTask();
    return { snapshotId: message.snapshotId, nodeId: message.nodeId, [double ? "doubleClicked" : "clicked"]: true,
      ...whatFollowed(message), ...(openIn && openIn.length <= 8_192 ? { openIn } : {}), outcome: "succeeded" };
  }

  function watchPress({ actionId, tabId, userSequence, snapshotId, nodeId }, element, dialogs, destination) {
    press = { actionId, tabId, userSequence, snapshotId, nodeId, element, before: controlState(element),
      address: location.href, destination, dialogs: new Set(dialogs) };
  }

  function whatFollowed(message) {
    if (!press || !["actionId", "tabId", "userSequence", "snapshotId", "nodeId"].every(key => press[key] === message[key])) {
      throw pageError("action_outcome_unknown", "The press can no longer be matched to this control.");
    }
    const { element, before, address, destination, dialogs } = press;
    const here = element.isConnected && element.ownerDocument === document;
    const change = here ? controlChange(before, element) : null;
    let opened;
    try { opened = openModals().find(modal => !dialogs.has(modal)); }
    catch { throw pageError("action_outcome_unknown", "The page could not be fully checked for a dialog after the press."); }
    return { targetChanged: !!change, ...(change ? { targetChange: change } : {}),
      consequence: change ? "state_changed" : opened ? "dialog_opened" : here ? "none_seen" : "target_gone",
      verification: change || opened ? "verified" : "page_acknowledged",
      ...(opened ? { dialog: modalName(opened) } : {}), ...(destination && destination.length <= 2_048 ? { destination } : {}),
      ...(location.href !== address ? { movedTo: bounded(location.href, 2_048),
        ...(destination ? { reachedDestination: location.href === destination } : {}) } : {}) };
  }

  function followed(message) {
    if (press?.actionId !== message.actionId) return { watched: false };
    const seen = whatFollowed(message);
    press = null;
    return { watched: true, ...seen };
  }

  function activeElement() {
    let active = document.activeElement;
    for (let nested = elementShadowRoot(active)?.activeElement; nested; nested = elementShadowRoot(active)?.activeElement) active = nested;
    return active;
  }

  function prepareInput(message) {
    const element = requireActionableSnapshotNode(message.snapshotId, message.nodeId, message.action, undefined, message);
    const host = editingHost(element);
    if (!isVisible(element) || !isVisible(host)) throw pageError("node_not_visible", "The editing target is no longer visible.");
    requireEnabledNode(host, message.action);
    requireNoSecret(host);
    if (message.action === "keypress") requireInside(message.onlyInside, () => keyStaysInside(host, message.key));
    const atomic = message.action === "fill" && !isSequentialEditable(host);
    if (atomic) requireFit(host, message.value);
    for (const [id, target] of targets) if (performance.now() >= target.expiresAt) release(id);
    const target = { host, before: readField(host), withheld: withholds(host), action: message.action, key: message.key, onlyInside: message.onlyInside,
      identity: inputIdentity(host), parent: composedParent(host), bound: boundTo(host), atomic, offered: null, listening: new AbortController(),
      held: form.isHeld(message.snapshotId) ? message.snapshotId : null, expectedKeydown: null, expiresAt: performance.now() + 20_000 };
    targets.set(message.actionId, target);
    return { prepared: true, mode: atomic ? "atomic" : "keyboard" };
  }

  function requireNoSecret(host) {
    const secret = secretKind(host);
    if (secret) throw pageError("protected_field", `This is a ${secret === "code" ? "one-time code" : "password"} field: the user types it themself in Chrome.`);
  }

  function requireFit(host, value) {
    const refused = unfit(host, value);
    if (refused) throw pageError(refused.code, refused.message);
  }

  function focusInput(message) {
    const { host, target } = pinInput(message);
    host.addEventListener("beforeinput", event => { if (event.isTrusted) target.offered = event; }, { capture: true, signal: target.listening.signal });
    focusWithoutActivation(host);
    if (activeElement() !== host || !document.hasFocus()) throw pageError("focus_failed", "The exact target did not take focus; no keys or text were sent.");
    target.before = readField(host);
    return { focused: true, selection: message.action === "keypress" ? null : placeCaret(host, message.action) };
  }

  function placeCaret(host, action) {
    if (!isSequentialEditable(host)) throw pageError("node_not_editable", "This target does not support sequential text editing.");
    if (host.isContentEditable) {
      const selection = window.getSelection();
      if (!selection) throw pageError("selection_unavailable", "The editing host has no readable selection.");
      const range = document.createRange();
      range.selectNodeContents(host);
      if (action === "type") range.collapse(false);
      selection.removeAllRanges(); selection.addRange(range);
      return null;
    }
    // Email/number expose no range setter. Chrome positions their caret.
    if (typeof host.setSelectionRange !== "function" || ["email", "number"].includes(host.type)) return "native_selection";
    const end = readField(host).length;
    host.setSelectionRange(action === "fill" ? 0 : end, end);
    return null;
  }

  function pinInput(message) {
    const target = inputTarget(message);
    const live = requireActionableSnapshotNode(message.snapshotId, message.nodeId, target.action, undefined, message);
    const host = editingHost(live);
    if (host !== target.host && !target.host.isConnected && !target.held && target.action !== "type"
      && inputIdentity(host) === target.identity && target.atomic === (target.action === "fill" && !isSequentialEditable(host))) {
      target.host = host;
      target.parent = composedParent(host);
      target.before = readField(host);
    }
    if (host !== target.host) throw pageError("node_identity_changed", "The exact editing host changed before input.");
    checkInput({ ...message, requireFocus: false }, true);
    return { host, target };
  }

  function inputTarget(message) {
    const target = targets.get(message.actionId);
    if (!target || target.invalidated || performance.now() >= target.expiresAt) throw pageError("input_target_expired", "The admitted input target expired; no further input was sent.");
    return target;
  }

  function checkInput(message, pinning = false) {
    const target = inputTarget(message);
    const { host } = target;
    if (!host.isConnected || host.ownerDocument !== document || editingHost(host) !== host
      || inputIdentity(host) !== target.identity || composedParent(host) !== target.parent) throw pageError("node_identity_changed", "The admitted editing host changed; no further input was sent.");
    const bound = boundTo(host);
    if (bound.owner !== target.bound.owner || bound.sending !== target.bound.sending) {
      throw pageError("form_changed", "The form this field is in changed, or sends somewhere else; no further input was sent.");
    }
    if (!isVisible(host)) throw pageError("node_not_visible", "The editing host is no longer visible.");
    requireEnabledNode(host, target.action);
    requireNoSecret(host);
    target.withheld ||= withholds(host);
    if (target.action === "keypress") requireInside(target.onlyInside, () => keyStaysInside(host, target.key));
    const dialogs = target.action === "keypress" && message.expectedKeydown ? (target.held ? openModals() : []) : undefined;
    if (!pinning && (target.action === "keypress" || (target.action === "fill" && !target.started))) {
      const live = requireActionableSnapshotNode(message.snapshotId, message.nodeId, target.action, dialogs, message);
      if (editingHost(live) !== host) throw pageError("node_identity_changed", "The exact editing host changed before input.");
    } else if (target.started) requireModalAdmission(host);
    if (message.requireFocus !== false && (activeElement() !== host || !document.hasFocus())) throw pageError("focus_changed", "The admitted editing host lost focus; no further input was sent.");
    if (target.action !== "keypress" && !(target.atomic ? isEditable(host) : isSequentialEditable(host))) throw pageError("node_not_editable", "The target is no longer editable.");
    if (typeof message.sentText === "string") {
      let misplaced = unexpectedPlace(target, message.sentText);
      if (misplaced && !message.sentText) {
        placeCaret(host, target.action);
        misplaced = unexpectedPlace(target, "");
      }
      if (misplaced) throw pageError(misplaced.code, misplaced.message);
    }
    if (target.action === "keypress" && target.held) {
      if (!form.isHeld(target.held)) throw pageError("node_stale", "The form this key was held to was released; nothing was sent.");
      form.requireRequested();
    }
    if (dialogs) watchPress(message, host, dialogs);
    target.expectedKeydown = message.expectedKeydown ?? null;
    return { current: true };
  }

  function readInput(message) {
    const target = targets.get(message.actionId);
    if (!target) throw pageError("input_readback_unavailable", "The exact input target is unavailable. Observe the page before doing anything further.");
    const { host, before, action } = target;
    if (target.atomic) throw pageError("input_readback_unavailable", "Atomic fill requires the setter receipt.");
    const withheld = target.withheld ||= withholds(host), key = action === "keypress" && !withheld ? { key: message.key } : {};
    if (!message.arrived) return { outcome: "refused", verification: "not_verified", landed: "not_sent", ...key };
    const effect = action === "keypress" ? whatFollowed(message) : null;
    if (!host.isConnected || host.ownerDocument !== document) {
      if (effect?.dialog !== undefined) return { ...effect, outcome: "succeeded", landed: "gone", ...key };
      return { outcome: "outcome_unknown", verification: "outcome_unknown", landed: "gone", ...key,
        reason: "The field left the page after the input was sent; what it kept cannot be read." };
    }
    const after = readField(host);
    const seen = action === "keypress"
      ? { ...effect, outcome: "succeeded", landed: withheld ? "unreadable" : after === before ? "no_value_change" : "landed" }
      : target.offered?.defaultPrevented && after === before ? refusal(target, message.sentText, after, "not_landed")
      : landing(target, message.sentText, after);
    if (action !== "keypress" && seen.outcome === "succeeded") form.edited(host);
    return { ...seen, ...key, ...discloseField(target, after), focused: activeElement() === host };
  }

  function inputIdentity(host) {
    return JSON.stringify([host.tagName, host.type, host.isContentEditable,
      ...["id", "name", "role", "aria-label", "aria-labelledby"].map(key => host.getAttribute(key))]);
  }

  async function fillAtomic(message) {
    const { host: element, target } = pinInput(message);
    requireFit(element, message.value);
    const check = { ...message, requireFocus: false };
    let filled = false, vetoed = false;
    try {
      vetoed = !element.dispatchEvent(new InputEvent("beforeinput", {
        bubbles: true, composed: true, cancelable: true, inputType: element.type === "file" ? "deleteContent" : "insertReplacementText",
      }));
      checkInput(check);
      if (!vetoed) {
        target.started = true;
        setNativeValue(element, message.value);
        filled = true;
        dispatchEditableEvent(element, "input");
        checkInput(check);
        dispatchEditableEvent(element, "change");
        checkInput(check);
      }
      await nextTask();
      checkInput(check);
    } catch (error) {
      const code = typeof error?.code === "string" ? error.code : "action_outcome_unknown";
      return { mode: "atomic", filled, vetoed, landed: element.isConnected ? "unknown" : "gone", outcome: "outcome_unknown", verification: "outcome_unknown",
        readbackError: { code, message: "The atomic edit could not be confirmed. Observe the control before acting again." } };
    }
    const after = readField(element);
    const seen = vetoed ? refusal(target, message.value, after, "not_sent") : landing(target, message.value, after);
    if (seen.outcome === "succeeded") form.edited(element);
    return { mode: "atomic", filled, vetoed, ...seen, ...discloseField(target, after) };
  }

  async function selectNode(message) {
    const element = requireActionableSnapshotNode(message.snapshotId, message.nodeId, "select", undefined, message);
    if (!isVisible(element)) throw pageError("node_not_visible", "The snapshot node is no longer visible.");
    requireEnabledNode(element, "select");
    const chosen = form.choicesFor(message, element);
    const withheld = withholds(element), wanted = new Set(chosen.map(({ option }) => option));
    try {
      for (const option of Array.from(element.options)) option.selected = wanted.has(option);
      dispatchEditableEvent(element, "input");
      dispatchEditableEvent(element, "change");
      await nextTask();
      if (!element.isConnected || !form.isChosen(element, chosen)) throw new Error("selection_readback_mismatch");
    } catch {
      throw pageError("action_outcome_unknown", "Selection was dispatched but its immediate state could not be confirmed. Observe before retrying; do not blindly repeat the selection.");
    }
    form.edited(element);
    return {
      snapshotId: message.snapshotId,
      nodeId: message.nodeId,
      selected: true,
      outcome: "succeeded", verification: "verified",
      ...(withheld || withholds(element) ? { valueWithheld: true } : !form.canEcho(chosen) ? {} : { values: chosen.map(({ value }) => value), labels: chosen.map(({ label }) => label) }),
    };
  }

  async function setCheckedNode(message) {
    const element = requireActionableSnapshotNode(message.snapshotId, message.nodeId, "set_checked");
    if (!isVisible(element)) throw pageError("node_not_visible", "The snapshot node is no longer visible.");
    requireEnabledNode(element, "set_checked");
    const before = checkedState(element);
    if (!isCheckable(element, element.getAttribute("role"))) throw pageError("node_not_actionable", "The checkable state is no longer available.");
    let after;
    try {
      if (before !== message.checked) {
        const identity = controlIdentity(element);
        const requireSameControl = () => {
          if (!element.isConnected || element.ownerDocument !== document || !isCheckable(element, element.getAttribute("role"))
            || controlIdentity(element) !== identity) throw new Error("checked_readback_unavailable");
        };
        activateControl(element);
        requireSameControl();
        await nextTask();
        requireSameControl();
      }
      after = checkedState(element);
      if (typeof after !== "boolean") throw new Error("checked_readback_unavailable");
    } catch {
      throw pageError("action_outcome_unknown", "Checkable control was dispatched but its immediate state could not be confirmed. Observe before retrying; do not blindly repeat the action.");
    }
    if (before !== after && after === message.checked) form.edited(element);
    return {
      snapshotId: message.snapshotId,
      nodeId: message.nodeId,
      setChecked: after === message.checked,
      ...(after === message.checked ? { outcome: "succeeded", verification: "verified" } : { outcome: "refused", verification: "not_verified" }),
      ...(after === message.checked ? {} : { reason: `The control reads ${after ? "on" : "off"} after its click.` }),
      requestedChecked: message.checked,
      checked: after,
      changed: before !== after,
    };
  }

  function focusWithoutActivation(element) {
    if (typeof element.focus !== "function") throw pageError("focus_unavailable", "The target cannot take focus.");
    try { element.focus({ preventScroll: true }); }
    catch { throw pageError("focus_failed", "Chrome refused focus on the exact target; no keys or text were sent."); }
  }

  function setNativeValue(element, value) {
    const prototype = element instanceof HTMLInputElement ? HTMLInputElement.prototype
      : element instanceof HTMLTextAreaElement ? HTMLTextAreaElement.prototype : HTMLSelectElement.prototype;
    const setter = Object.getOwnPropertyDescriptor(prototype, "value")?.set;
    if (!setter) throw pageError("value_setter_unavailable", "The native control has no value setter.");
    setter.call(element, value);
  }

  function dispatchEditableEvent(element, type) {
    element.dispatchEvent(new Event(type, { bubbles: true, composed: true }));
  }

  function dragNode(message) {
    const initial = openModals();
    const source = requireActionableSnapshotNode(message.snapshotId, message.nodeId, "drag", initial);
    const target = requireActionableSnapshotNode(message.snapshotId, message.targetNodeId, "drop", initial);
    if (source === target) throw pageError("invalid_drag_target", "Drag requires two different observed nodes.");
    if (typeof DataTransfer !== "function" || typeof DragEvent !== "function") {
      throw pageError("drag_unavailable", "This page cannot construct HTML drag events.");
    }
    const sourceParent = composedParent(source), targetParent = composedParent(target);
    const check = () => {
      const modals = openModals();
      requireActionableSnapshotNode(message.snapshotId, message.nodeId, "drag", modals);
      requireActionableSnapshotNode(message.snapshotId, message.targetNodeId, "drop", modals);
      if (!source.draggable || composedParent(source) !== sourceParent || composedParent(target) !== targetParent) {
        throw pageError("node_stale", "A drag endpoint changed.");
      }
    };
    if (!source.draggable) throw pageError("node_stale", "A drag endpoint changed.");
    const dataTransfer = new DataTransfer();
    dataTransfer.effectAllowed = "all";
    const emit = (element, type, cancelable = true) => element.dispatchEvent(new DragEvent(type, {
      bubbles: true, cancelable, dataTransfer,
    }));
    let started = false, dropDispatched = false, dropAcknowledged = false, reason = null;
    try {
      started = true;
      if (!emit(source, "dragstart")) reason = "dragstart_cancelled";
      else {
        const allowed = dataTransfer.effectAllowed.toLowerCase();
        dataTransfer.dropEffect = ["all", "uninitialized"].includes(allowed) || allowed.includes("move") ? "move"
          : allowed.includes("copy") ? "copy" : allowed.includes("link") ? "link" : "none";
        check(); emit(target, "dragenter");
        check();
        const accepts = !emit(target, "dragover");
        const effect = dataTransfer.dropEffect;
        if (!accepts || effect === "none" || !(allowed === "all" || allowed === "uninitialized" || allowed.includes(effect))) reason = "target_did_not_accept";
        else {
          check();

          // A dragover acceptance only permits delivery. Observe the drop's
          // own handler/effect before claiming that the page acknowledged it.
          const observer = new MutationObserver(() => {});
          observer.observe(document.body, { subtree: true, childList: true, attributes: true, characterData: true });
          try {
            dropAcknowledged = !emit(target, "drop");
            dropDispatched = true;
            dropAcknowledged ||= observer.takeRecords().length > 0;
          } finally { observer.disconnect(); }
          if (!dropAcknowledged) reason = "dispatched_unconfirmed";
        }
        if (!dropDispatched && target.isConnected) emit(target, "dragleave", false);
      }
      emit(source, "dragend", false);
    } catch {
      if (started) {
        try { emit(source, "dragend", false); } catch {}
        throw pageError("action_outcome_unknown", "Drag events were dispatched but the sequence could not be confirmed. Observe before retrying.");
      }
      throw pageError("drag_unavailable", "The drag could not start.");
    }
    return { snapshotId: message.snapshotId, nodeId: message.nodeId, targetNodeId: message.targetNodeId,
      outcome: dropAcknowledged ? "succeeded" : "outcome_unknown", verification: dropAcknowledged ? "page_acknowledged" : "not_verified",
      dropDispatched, dropAcknowledged, reason, inputMechanism: "synthetic_html_drag", verificationRequired: "fresh_snapshot" };
  }


  return { dragNode, clickNode, followed, prepareInput, focusInput, checkInput, readInput, fillAtomic, selectNode, setCheckedNode,
    release, releaseAll, forgetKey, invalidate, takesKeydown };
};
