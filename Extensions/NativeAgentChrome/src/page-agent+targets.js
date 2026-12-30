// Blueprint: | `page-agent+targets.js` | Live controls by name and place, retained action evidence and dialog admission |

globalThis.__nativeAgentTargets = (page, fields) => {
  const { composedParent, elementShadowRoot, normalizedText, bounded, pageError, withinElement, isVisible,
    isPageContentElement, computedStyle, secretKind, accessibleName, snapshotText, implicitRole, linkURL, generation } = page;
  const isSecretField = element => secretKind(element) !== null;
  const snapshots = new Map();
  const liveActions = new Set(["click", "fill", "select", "keypress"]);
  const roleOf = element => element.getAttribute("role") ?? implicitRole(element);
  const plain = words => normalizedText(words).toLowerCase();

  function noteMovement(notifyHost) {
    const moved = new Set();
    for (const snapshot of snapshots.values()) {
      if (snapshot.moved) continue;
      snapshot.moved = true;
      moved.add(snapshot.captureId);
    }
    if (moved.size) notifyHost({ type: "nativeagent.page.mutated", captureIds: [...moved] });
  }

  function retain(message, snapshotId, drafts, modalNames, walk) {
    const nodes = new Map();
    const account = page.once(walk, "account", () => accountContext([document, ...walk.shadowRoots]));
    const accountId = account === "[]" ? null : [...snapshots.values()].find(read => read.account === account)?.accountId ?? crypto.randomUUID();
    for (const { node, element, fullText, select } of drafts) {
      const name = accessibleName(element, fullText);
      const identity = nodeIdentity(element, name);
      const fact = node.actions.some(act => liveActions.has(act) || act === "clear") ? form.factOf(element, identity) : null;
      const matches = fact && controlProof(element, identity, fact, name);
      const near = matches && nearby(element, fact);
      if (near) node.near = near;
      if (matches && accountId) node.accountContext = accountId;
      nodes.set(node.nodeId, { element: new WeakRef(element), identity, role: roleOf(element), name, near, matches,
        actions: node.actions, requireChoices: select?.proof() });
      Object.assign(node, form.observed(message, element, node.elementIdentity, identity, node.actions, fact));
    }
    if (message.passive === true) {
      for (const [id, previous] of snapshots) {
        if (previous.passive === true && previous.captureId !== message.captureId) snapshots.delete(id);
      }
    } else if (![...snapshots.values()].some(previous => previous.captureId === message.captureId)) snapshots.clear();
    snapshots.set(snapshotId, {
      tabId: message.tabId, domGeneration: generation(), nodes, modalNames, pageURL: location.href,
      account, accountId, seen: page.once(walk, "seen", () => new WeakSet(walk.elements)),
      passive: message.passive === true, captureId: message.captureId,
    });
  }

  function requireChoices(message, element, chosen) {
    const check = snapshots.get(message.snapshotId)?.nodes.get(message.nodeId)?.requireChoices;
    if (!check) throw pageError("node_stale", "The select choices changed. Read a fresh snapshot before selecting.");
    check(element, chosen);
  }

  function snapshotActions(element, role, blockedByModal) {
    if (isSecretField(element) || blockedByModal) return [];
    const actions = [];

    if (isClickable(element, role) || isEditable(element)) actions.push("click", "double_click");
    if (isEditable(element)) actions.push(element.type === "file" ? "clear" : "fill");
    if (isSequentialEditable(element)) actions.push("type");
    if (isSelectable(element)) actions.push("select");
    if (isCheckable(element, role)) actions.push("set_checked");
    if (isKeypressable(element, role)) actions.push("keypress");
    actions.push("wait");
    if (isScrollable(element)) actions.push("scroll");
    if (element.draggable === true) actions.push("drag");
    if (!isEditable(element)) actions.push("drop");
    return actions;
  }

  function controlIdentity(element) {
    return JSON.stringify([element.localName, element.getAttribute("role"), element.localName === "input" ? element.type : null, linkURL(element)]);
  }

  function nodeIdentity(element, name) {
    const role = element.getAttribute("role") ?? implicitRole(element);
    return `${element.tagName.toLowerCase()}\u0000${role}\u0000${name}`;
  }

  function currentNodeIdentity(element) {
    const text = snapshotText(element);
    return nodeIdentity(element, accessibleName(element, text));
  }

  function requireActionableSnapshotNode(snapshotId, nodeId, action, modals, request = {}) {
    if (form.isHeld(snapshotId)) return form.requireHeld(nodeId, action, modals);
    const live = liveActions.has(action);
    const snapshot = live ? snapshots.get(snapshotId) : requireSnapshot(snapshotId);
    if (!snapshot) throw pageError("snapshot_stale", "The page read is no longer held. Nothing was sent.");
    const target = snapshot.nodes.get(nodeId);
    if (!target) throw pageError("node_stale", "The page no longer holds that control.");
    if (!offers(target.actions, action)) {
      throw pageError("node_not_actionable", `The snapshot node did not advertise a ${action} action.`);
    }
    const element = target.element.deref();
    if (live) return page.reading(() => resolve(snapshot, target, element, action, request, modals));
    if (!element?.isConnected || element.ownerDocument !== document) throw pageError("node_stale", "The snapshot node is no longer in the admitted document.");
    if (action !== "wait") requireAvailable(element, action, modals);
    if (currentNodeIdentity(element) !== target.identity) {
      throw pageError("node_identity_changed", "The snapshot node is no longer the control it described.");
    }
    return element;
  }

  function offers(actions, action) {
    return actions.includes(action) || (action === "fill" && actions.includes("clear"));
  }

  function requireAvailable(element, action, modals) {
    if (isSecretField(element)) throw pageError("protected_field", "Password and one-time code fields are typed by the user, in Chrome.");
    if (!isVisible(element)) throw pageError("node_not_visible", "The snapshot node is no longer visible.");
    requireModalAdmission(element, modals);
    requireEnabledNode(element, action);
  }

  function accountContext(roots) {
    const identity = "[id=account i], [id=profile i], .account, .profile, [aria-label*=account i], [aria-label*=profile i]";
    const selector = identity + ", [data-account-id], [data-current-user], [data-current-user-id], [data-account], [data-profile-id], "
      + "body[data-user-id], html[data-user-id], [autocomplete~=username]";
    const records = [];
    for (const root of roots) for (const element of root.querySelectorAll(selector)) {
      if (fields.protectedField(element)) continue;
      const own = element.matches(identity);
      records.push(JSON.stringify([element.getAttribute("data-account-id"), element.getAttribute("data-current-user"),
        element.getAttribute("data-current-user-id"), element.getAttribute("data-account"), element.getAttribute("data-profile-id"),
        element.getAttribute("data-user-id"), element.getAttribute("aria-current"), element.getAttribute("aria-selected"),
        accessibleName(element, ""), element.matches("input") ? element.value : own && normalizedText(fields.readText(element))]));
    }
    return JSON.stringify(records.sort());
  }

  function placeName(node) {
    return page.once(node, "placeName", () => normalizedText(accessibleName(node, "")));
  }

  function nearby(element, fact) {
    const words = new Set();
    for (let node = composedParent(element); node && node !== document.body; node = composedParent(node)) {
      const label = placeName(node);
      if (label) words.add(label);
      if (isRow(node)) {
        words.add(page.once(node, "rowWords", () => normalizedText(fields.readText(node))));
        break;
      }
      if (node.matches("form, fieldset, section, nav, [role=toolbar], [role=group], [role=dialog]")) break;
    }
    if (fact.section) words.add(fact.section);
    for (const neighbor of [element.previousElementSibling, element.nextElementSibling]) {
      if (neighbor && !neighbor.children.length && isVisible(neighbor) && !isClickable(neighbor, roleOf(neighbor))) {
        words.add(normalizedText(fields.readText(neighbor)));
      }
    }
    return bounded([...words].filter(Boolean).join(" · "), 240);
  }

  function checkEmbedding(captureId) {
    const parent = [...snapshots.values()].find(snapshot => snapshot.captureId === captureId);
    if (!parent) throw pageError("snapshot_stale", "The embedding page read is gone. Nothing was sent.");
    currentPage(parent);
    return { current: true };
  }

  function currentPage(snapshot) {
    if (snapshot.pageURL !== location.href) throw pageError("snapshot_stale", "The page address changed. Nothing was sent.");
    const { elements, roots } = liveDocument();
    const modals = openModals(roots);
    if (modals.length !== snapshot.modalNames.size || modals.some(dialog => snapshot.modalNames.get(dialog) !== modalName(dialog))) {
      throw pageError("node_stale", "The dialog changed. Nothing was sent.");
    }
    if (accountContext(roots) !== snapshot.account) throw pageError("node_stale", "The page's account details changed. Nothing was sent.");
    return { elements, modals };
  }

  function resolve(snapshot, target, original, action, request, dialogs) {
    const { elements, modals } = currentPage(snapshot);
    dialogs?.push(...modals);
    if (original?.isConnected) {
      if (original.ownerDocument !== document) throw pageError("node_stale", "The control moved to another document.");
      requireAvailable(original, action, modals);
    }
    const named = request.byName === true, near = request.near && plain(request.near);
    // A page can keep one button and change whose it is, and an order number is whose. Beside a control that stayed only a clock, a count of a whole and a percent may move.
    const still = words => (words ?? "").replace(/\d+(?::\d\d)+|\d[\d,.]*\s*(?:\/|of)\s*\d[\d,.]*|\d[\d,.]*\s*%/g, "#");
    const matchesRead = ({ element, fact, place }) =>
      (place === target.near || (element === original && still(place) === still(target.near))) && target.matches(element, original, fact, snapshot.seen, action);
    const choices = [], close = [];
    const candidates = !original?.isConnected ? elements : named ? new Set([original, ...elements]) : [original];
    for (const element of candidates) {
      if (roleOf(element) !== target.role || !isVisible(element) || isSecretField(element)) continue;
      if (!offers(snapshotActions(element, target.role, false), action)) continue;
      const name = accessibleName(element, snapshotText(element));
      const same = plain(name) === plain(target.name);
      if (!same && close.length >= 6) continue;
      const fact = form.factOf(element, nodeIdentity(element, name));
      const place = nearby(element, fact);
      const choice = { element, fact, name, place };
      if (same && (!near || plain(place).includes(near)) && (named || matchesRead(choice))) {
        choices.push(choice);
        if (choices.length === 6) break;
      } else if (same || close.length < 6) {
        if (same) { close.unshift(choice); if (close.length > 6) close.pop(); }
        else close.push(choice);
      }
    }
    // The row the read showed under this name is the one asked for, whatever else on the page shares the name.
    const hit = choices.length === 1 ? choices[0] : choices.find(({ element }) => element === original);
    if (!hit || (named && !matchesRead(hit))
        || (request.exact && hit.element !== original)) {
      const shown = (choices.length ? choices : close).slice(0, 6).map(({ name, place }) =>
        `${target.role} "${bounded(normalizedText(name), 80)}" in ${place || "this document"}`);
      const why = choices.length > 1 ? "Several controls match" : "No control matches the read exactly";
      throw pageError("node_stale", why + (shown.length ? ". Nearby: " + shown.join(", ") : "") + ". Nothing was sent.");
    }
    requireAvailable(hit.element, action, modals);
    return hit.element;
  }

  function isRow(node) {
    if (node.matches("li, tr, option, [role=listitem], [role=row], [role=option], [role=treeitem], [aria-rowindex], [aria-posinset], "
        + "[data-row-id], [data-item-id], [data-record-id]")) return true;
    if (composedParent(node)?.matches("ul, ol, [role=list], [role=listbox], [role=feed], [role=grid], .list, .cards")) return true;
    const repeated = [node.previousElementSibling, node.nextElementSibling].some(other => other?.localName === node.localName);
    return repeated && (node.matches("article, [role=article], [data-id], [data-key]")
      || [...node.classList].some(name => /(?:^|[-_])(card|item)(?:$|[-_])/i.test(name)));
  }

  function contextOf(node) {
    return page.once(node, "controlContext", () => JSON.stringify([node.localName, node.getAttribute("id"),
      node.getAttribute("data-id"), node.getAttribute("data-key"), node.getAttribute("data-user-id"),
      node.getAttribute("data-account-id"), node.getAttribute("data-row-id"), node.getAttribute("data-item-id"),
      node.getAttribute("data-record-id"), node.getAttribute("role"), node.getAttribute("aria-label"),
      node.getAttribute("aria-labelledby"), node.hasAttribute("aria-labelledby") && placeName(node),
      node.getAttribute("aria-rowindex"), node.getAttribute("aria-posinset"),
      isRow(node) && [page.stableElementPath(node), accessibleName(node, ""), normalizedText(fields.readText(node))]]));
  }

  function pinnedState(node) {
    return page.once(node, "pinnedState", () => requiresOriginal(node) && controlState(node));
  }

  function contextProof(element) {
    const context = [];
    for (let node = element; node; node = composedParent(node)) {
      context.push({ ref: new WeakRef(node), identity: contextOf(node), pinned: pinnedState(node) });
    }
    return (current, seen) => {
      const replaced = current !== context[0].ref.deref();
      for (const { ref, identity, pinned } of context) {
        if (!current || contextOf(current) !== identity) return false;
        const old = ref.deref();
        if (pinnedState(current) !== pinned || (pinned && (replaced || current !== old))) return false;
        if (current !== old && (!seen || old?.isConnected || seen.has(current))) return false;
        current = composedParent(current);
      }
      return !current;
    };
  }

  function enclosing(element, test) {
    for (let node = element; node; node = composedParent(node)) if (test(node)) return node;
    return null;
  }

  function controlState(element) {
    const link = enclosing(element, node => ["a", "area"].includes(node.localName));
    return JSON.stringify([controlIdentity(element), element.getAttribute("name"), element.getAttribute("type"),
      element.getAttribute("value"), checkedState(element), element.getAttribute("aria-controls"),
      element.getAttribute("aria-selected"), element.getAttribute("aria-pressed"), element.getAttribute("aria-expanded"),
      element.getAttribute("formaction"), element.getAttribute("data-action"), element.getAttribute("onclick"),
      element.getAttribute("data-testid"), element.getAttribute("data-method"), element.getAttribute("data-confirm"),
      link && [link.href, link.getAttribute("href"), link.getAttribute("download"),
        link.getAttribute("target") ?? document.querySelector("base[target]")?.getAttribute("target")]]);
  }

  const isButton = node => node.matches("button, [role=button], input:is([type=button i], [type=submit i], [type=image i])");

  function requiresOriginal(element) {
    return form.isSender(element) || element.matches("[type=submit i], [formaction], [data-method], [data-confirm]");
  }

  function controlProof(element, identity, fact, name) {
    fact.matchesContext = contextProof(element);
    const button = enclosing(element, isButton);
    const bound = button && button !== element ? form.boundTo(button) : fact;
    const submission = form.submissionProof(bound.owner);
    const before = controlState(element);
    const fixed = !normalizedText(name);
    const buttonText = button && snapshotText(button);
    const buttonState = button === element ? before : button && controlState(button);
    return (current, original, now, seen, action) => {
      const liveButton = enclosing(current, isButton);
      if (fixed && (current !== original || liveButton !== button)) return false;
      if (Boolean(liveButton) !== Boolean(button) || (liveButton && snapshotText(liveButton) !== buttonText)) return false;
      if (liveButton && liveButton !== current && controlState(liveButton) !== buttonState) return false;
      if (currentNodeIdentity(current) !== identity || before !== controlState(current)
        || !fact.matchesContext(current, seen) || now.owner !== fact.owner || now.sending !== fact.sending
        || now.key !== fact.key || now.section !== fact.section || now.known !== fact.known) return false;
      const live = liveButton && liveButton !== current ? form.boundTo(liveButton) : now;
      if (live.owner !== bound.owner || live.sending !== bound.sending) return false;
      return !submission || (!button && action !== "keypress") || submission(live.owner, current, original);
    };
  }

  function requireEnabledNode(element, action) {
    if (isEffectivelyDisabled(element)) {
      throw pageError("node_disabled", `The snapshot node is disabled, so the ${action} would do nothing.`);
    }
  }

  function isEffectivelyDisabled(element) {
    let inheritedDisabled = false;
    try {
      inheritedDisabled = typeof element.matches === "function" && element.matches(":disabled");
    } catch {
      inheritedDisabled = false;
    }
    return inheritedDisabled || Boolean(element.disabled)
      || element.getAttribute("aria-disabled") === "true";
  }

  function requireSnapshot(snapshotId) {
    const snapshot = snapshots.get(snapshotId);
    if (!snapshot || snapshot.domGeneration !== generation()) {
      throw pageError("snapshot_stale", "The page changed after this snapshot was captured.");
    }
    return snapshot;
  }

  function isModal(element) {
    if (element.tagName.toLowerCase() === "dialog") {
      try { return element.matches(":modal"); } catch { return false; }
    }
    return ["dialog", "alertdialog"].includes(element.getAttribute("role"))
      && element.getAttribute("aria-modal") === "true";
  }

  function liveDocument() {
    const walk = composedElementWalk(document, page.readLimit);
    if (walk.truncated) throw pageError("snapshot_stale", "The page could not be fully checked for a blocking dialog.");
    return { elements: walk.elements, roots: [document, ...walk.shadowRoots] };
  }

  function openModals(roots = liveDocument().roots) {
    const selector = "dialog, [role=dialog][aria-modal=true], [role=alertdialog][aria-modal=true]";
    return roots.flatMap(root => [...root.querySelectorAll(selector)]).filter(element => isModal(element) && isVisible(element));
  }

  function requireModalAdmission(element, visible = openModals()) {
    if (!visible.length || (visible.length === 1 && withinElement(element, visible[0]))) return;
    const names = visible.filter(modal => !withinElement(element, modal)).map(modalName).filter(Boolean);
    throw pageError("modal_target_required", names.length
      ? `Blocked by the modal dialog ${names.map(name => `"${name}"`).join(", ")}. Nothing was sent.`
      : "Blocked by a modal dialog. Nothing was sent.");
  }

  function modalName(element) {
    const heading = [...element.querySelectorAll("h1, h2, h3, h4, h5, h6, [role=heading]")].find(isVisible);
    return bounded(normalizedText(accessibleName(element, snapshotText(heading ?? element))), 160);
  }

  function isClickable(element, role) {
    const tag = element.tagName.toLowerCase();
    return ["a", "button", "summary", "option"].includes(tag)
      || (tag === "input" && ["submit", "reset", "button", "image"].includes(element.type?.toLowerCase()))
      || ["button", "link", "menuitem", "tab", "checkbox", "radio", "combobox", "option", "switch",
        "treeitem", "menuitemcheckbox", "menuitemradio"].includes(role)
      || typeof element.onclick === "function";
  }

  function isEditable(element) {
    if (isEffectivelyDisabled(element) || element.readOnly) return false;
    const tag = element.tagName.toLowerCase();
    if (tag === "textarea" || element.isContentEditable) return true;
    if (tag !== "input" || isSecretField(element)) return false;
    const type = (element.type || "text").toLowerCase();
    return ["text", "search", "email", "url", "tel", "number", "date", "datetime-local", "month", "time", "week", "color", "range", "file"].includes(type);
  }

  function isSequentialEditable(element) {
    if (!isEditable(element)) return false;
    return element.isContentEditable || element.tagName.toLowerCase() === "textarea"
      || ["text", "search", "email", "url", "tel", "number"].includes(element.type);
  }

  function isSelectable(element) {
    return element.tagName.toLowerCase() === "select" && !isEffectivelyDisabled(element);
  }

  function isNativeCheckable(element) {
    const tag = element.tagName.toLowerCase();
    const type = element.type?.toLowerCase();
    return tag === "input" && (type === "checkbox" || type === "radio");
  }

  function isCheckable(element, role) {
    return isNativeCheckable(element) || ["checkbox", "radio", "switch"].includes(role)
      || (["menuitemcheckbox", "menuitemradio"].includes(role) && checkedState(element) !== null);
  }

  function isKeypressable(element, role) {
    if (isSecretField(element)) return false;
    const tag = element.tagName.toLowerCase();
    if (tag === "input" && isEditable(element) && !isSequentialEditable(element)) return false;
    return isEditable(element) || isSelectable(element) || isClickable(element, role)
      || element.tabIndex >= 0 || ["combobox", "listbox", "option"].includes(role);
  }

  function checkedState(element) {
    if (typeof element.checked === "boolean" && isNativeCheckable(element)) return element.checked;
    return nullableAriaBoolean(element.getAttribute("aria-checked"));
  }

  function composedElementWalk(root, maximum) {
    if (!root) return { elements: [], truncated: false, shadowRoots: [] };
    const result = [];
    const shadowRoots = [];
    const stack = Array.from(root.children ?? []).reverse();
    while (stack.length > 0 && result.length < maximum) {
      const element = stack.pop();
      if (!isPageContentElement(element)) continue;
      result.push(element);
      const shadow = elementShadowRoot(element);
      if (shadow) shadowRoots.push(shadow);
      const descendants = [
        ...Array.from(shadow?.children ?? []),
        ...Array.from(element.children ?? []),
      ];
      for (let index = descendants.length - 1; index >= 0; index -= 1) stack.push(descendants[index]);
    }
    return { elements: result, truncated: stack.length > 0, shadowRoots };
  }

  function isScrollable(element) {
    const style = computedStyle(element);
    return /(auto|scroll)/.test(`${style.overflow} ${style.overflowX} ${style.overflowY}`)
      && (element.scrollHeight > element.clientHeight || element.scrollWidth > element.clientWidth);
  }

  function ariaBoolean(element, ariaName, propertyName) {
    const aria = nullableAriaBoolean(element.getAttribute(ariaName));
    if (aria !== null) return aria;
    return typeof element[propertyName] === "boolean" ? element[propertyName] : null;
  }

  function nullableAriaBoolean(value) {
    if (value === "true") return true;
    if (value === "false") return false;
    return null;
  }

  const controls = { requireActionableSnapshotNode, requireEnabledNode, isEffectivelyDisabled, requireModalAdmission, liveDocument,
    openModals, modalName, controlIdentity, isClickable, isEditable, isSequentialEditable, isKeypressable, isSelectable,
    isCheckable, checkedState, isScrollable, composedElementWalk, ariaBoolean, nullableAriaBoolean };
  const form = globalThis.__nativeAgentForm({ ...page, ...controls, currentNodeIdentity, requireChoices }, fields);
  return { ...controls, form, retain, noteMovement, checkEmbedding, clear: () => snapshots.clear(), snapshotActions,
    snapshotTab: id => requireSnapshot(id).tabId };
};
