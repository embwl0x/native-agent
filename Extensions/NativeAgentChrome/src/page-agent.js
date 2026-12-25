// Blueprint: | `page-agent.js` | Injected document lifecycle, reading, geometry and routed actions |

(() => {
  const existing = globalThis.__nativeAgentPageAgent;
  if (existing?.isActive?.()) return;
  existing?.();
  const fields = globalThis.__nativeAgentFields();
  const survey = globalThis.__nativeAgentSurvey({ composedParent, elementShadowRoot, isPageContentElement, isClickable, implicitRole, normalizedText, snapshotText }, fields);
  const { reading, during, settled, once, computedStyle, boundingRect, transparent, isTextClipped, isVisible, isUnpictured, intersectsViewport,
    insideNavigation, hasUncontrolledWords, inPageChrome, isReadinessControlText, isHeadingText, overlayOf, withinElement,
    protectedField, secretKind, readText, stableElementPath } = survey;
  const { compareReadingPosition, readingViewport, readingElementWalk, walkNow, contentRegions, readingScope } = globalThis.__nativeAgentOrder({ composedParent, elementShadowRoot,
    isPageContentElement, elementKind, isModal, normalizedText, finite, pageError }, survey);
  const isSecretField = element => secretKind(element) !== null;
  const snapshots = new Map();
  const SNAPSHOT_ELEMENT_LIMIT = 20_000;
  const READ_ELEMENT_LIMIT = 50_000;
  // A longer stretch of reading would be felt as a stall by whoever scrolls the page.
  const READ_SLICE_MS = 40;
  const form = globalThis.__nativeAgentForm({ requireEnabledNode, requireModalAdmission, isVisible, isEditable, isSelectable, isCheckable, checkedState,
    composedParent, accessibleName, snapshotText, currentNodeIdentity, stableElementPath, generation: () => domGeneration, normalizedText, bounded, contentKey, pageError }, fields);
  const input = globalThis.__nativeAgentInput({ requireActionableSnapshotNode, requireSnapshot, requireEnabledNode, requireModalAdmission,
    isVisible, isEditable, isSequentialEditable, isCheckable, checkedState, selectDescription, controlIdentity,
    composedParent, elementShadowRoot, openModals, modalName, linkURL, bounded, nextTask, pageError }, fields, form);
  const { access } = globalThis.__nativeAgentAccess({ isVisible, composedParent, elementShadowRoot, withinElement, normalizedText, bounded, accessibleName, secretKind });
  const activeRuns = new Set();
  const cancelledActions = new Set();
  const waits = globalThis.__nativeAgentWaits({ requireActionableSnapshotNode, requireSnapshot, controlIdentity, elementKind, accessibleName,
    snapshotText, safeValue, checkedState, linkURL, isVisible, isEffectivelyDisabled, stableElementPath, composedElementWalk, reading,
    normalizedText, contentKey, bounded, nextTask, pageError, activeRuns, cancelledActions,
    elementLimit: SNAPSHOT_ELEMENT_LIMIT }, { protectedField, readText });
  let scrollObservation = null;
  const elementIdentities = new WeakMap();
  const elementFragments = new WeakMap();
  const fragmentCounts = new Map();
  const allocatedFragments = new Set();
  let documentLinkTargets = new WeakMap();
  const embeddingPorts = new Map();
  let disposed = false;
  let domGeneration = 0;
  // Coalesce mutation bursts in the page. This is a publication cadence, not
  // an action deadline: continuous changes still deliver one notice per turn.
  const CHANGE_DEBOUNCE_MS = 250;
  let observedTab = null;
  let changeTimer = null;
  let contentPresentAt = null;
  let routeContentRoots = null;
  let occurrence = crypto.getRandomValues(new Uint32Array(4)).join("-");
  const inputBindings = [];

  for (const [kind, touch] of [["pointerdown", "pointer"], ["keydown", "keyboard"], ["wheel", "scroll"], ["touchstart", "touch"]]) {
    const listener = (event) => {
      if (event.isTrusted !== true) return;
      // The sender arms this keydown on the exact focused host before dispatch.
      // Closed roots hide that host from the window's retargeted event path.
      if (kind === "keydown" && input.takesKeydown(event)) return;
      input.releaseAll();
      form.release();
      closeEmbeddingReads();
      stopChangeStream();
      snapshots.clear();
      scrollObservation = null;
      for (const run of activeRuns) stopRun(run, "user_takeover");
      notifyHost({ type: "nativeagent.user-touch", kind: touch });
    };
    inputBindings.push([kind, listener]);
    window.addEventListener(kind, listener, { capture: true, passive: true });
  }

  const MUTATION_SCOPE = { subtree: true, childList: true, attributes: true, characterData: true };
  // Observe shadow roots entered by the walker as well as the document.
  // A MutationObserver retains every root it observes strongly.
  const observedShadowRoots = new Set();
  const domObserver = new MutationObserver(records => pageMutated(records));
  function pageMutated(records) {
    if (routeContentRoots) for (const record of records) {
      const nodes = record.type === "characterData" ? [record.target] : record.addedNodes;
      for (const node of nodes) routeContentRoots.add(node);
    }
    queuePageChange();
    domGeneration += 1;
    const invalidatedSnapshotIds = [...snapshots.keys()];
    const retainedNavigationNodes = {};
    reading(() => {
      for (const [id, snapshot] of snapshots) {
        for (const [nodeId, proof] of snapshot.navigationProofs) {
          if (!records.length || records.some((record) =>
            !record.target || withinElement(record.target, proof.scope)
            || (record.type === "attributes" && withinElement(proof.element, record.target))
            || Array.from(record.removedNodes ?? []).some((node) => withinElement(proof.element, node)))
            || !navigationProofMatches(proof, snapshot)) snapshot.navigationProofs.delete(nodeId);
        }
        if (snapshot.navigationProofs.size) retainedNavigationNodes[id] = [...snapshot.navigationProofs.keys()];
        else snapshots.delete(id);
      }
    });
    if (invalidatedSnapshotIds.length > 0) {
      notifyHost({
        type: "nativeagent.page.mutated",
        snapshotIds: invalidatedSnapshotIds,
        retainedNavigationNodes,
      });
    }
    for (const run of activeRuns) run.changed?.();
    if (observedTab && window === window.top && contentPresentAt === null
      && (routeContentRoots || document.readyState !== "complete") && arrivalEvidence().contentBy) announceReader();
  }
  domObserver.observe(document, MUTATION_SCOPE);

  function stopChangeStream() {
    observedTab = null;
    clearTimeout(changeTimer);
    changeTimer = null;
  }

  function startChangeStream(message) {
    const newlyAttached = observedTab?.tabId !== message.tabId;
    observedTab = { tabId: message.tabId, userSequence: message.userSequence };
    if (newlyAttached) queuePageChange();
  }

  function queuePageChange() {
    if (!observedTab || changeTimer !== null) return;
    changeTimer = setTimeout(() => {
      changeTimer = null;
      if (!observedTab) return;
      notifyHost({
        type: "nativeagent.page.changed",
        tabId: observedTab.tabId, userSequence: observedTab.userSequence,
      });
    }, CHANGE_DEBOUNCE_MS);
  }

  function observeShadowRoots(roots) {
    for (const root of roots) {
      if (!root || observedShadowRoots.has(root)) continue;
      observedShadowRoots.add(root);
      try {
        domObserver.observe(root, MUTATION_SCOPE);
      } catch {
        // An unobservable root must not cost the caller the whole snapshot.
        observedShadowRoots.delete(root);
      }
    }
  }

  function pruneObservedShadowRoots() {
    let stale = false;
    for (const root of observedShadowRoots) {
      if (root.host?.isConnected !== true) {
        observedShadowRoots.delete(root);
        stale = true;
      }
    }
    if (!stale) return;
    domObserver.disconnect();
    domObserver.observe(document, MUTATION_SCOPE);
    for (const root of observedShadowRoots) {
      try {
        domObserver.observe(root, MUTATION_SCOPE);
      } catch {
        observedShadowRoots.delete(root);
      }
    }
  }

  const messageListener = (message, _sender, sendResponse) => {
    if (!message?.type?.startsWith("nativeagent.page.")) return false;
    try {
      if (!["nativeagent.page.input.readback", "nativeagent.page.input.release", "nativeagent.page.input.keyup"].includes(message.type) && cancelledActions.has(message.actionId)) throw pageError("action_cancelled", "The page action was cancelled before dispatch.");
      let result;
      switch (message.type) {
        case "nativeagent.page.observe":
          startChangeStream(message);
          result = { observing: observedTab !== null, ...arrivalEvidence() };
          break;
        case "nativeagent.page.tab.invalidated":
          input.invalidate();
          retire();
          result = { invalidated: true };
          break;
        case "nativeagent.page.action.cancel":
          cancelledActions.add(message.requestId);
          input.forgetKey(message.requestId);
          if (cancelledActions.size > 128) cancelledActions.delete(cancelledActions.values().next().value);
          for (const run of activeRuns) if (run.actionId === message.requestId) stopRun(run, "action_cancelled");
          result = { cancelled: true };
          break;
        case "nativeagent.page.snapshot":
          result = readFrame(message);
          break;
        case "nativeagent.page.readiness":
          result = reading(() => documentEvidence(message.scope));
          break;
        case "nativeagent.page.form.hold":
          result = form.hold(message);
          break;
        case "nativeagent.page.form.release":
          form.letGo(message.holdId);
          result = { released: true };
          break;
        case "nativeagent.page.act.followed":
          result = input.followed(message);
          break;
        case "nativeagent.page.click":
          result = input.clickNode(message, "click");
          break;
        case "nativeagent.page.input.prepare":
          result = input.prepareInput(message);
          break;
        case "nativeagent.page.input.focus":
          result = input.focusInput(message);
          break;
        case "nativeagent.page.input.check":
          result = input.checkInput(message);
          break;
        case "nativeagent.page.input.atomic":
          result = form.withForm(message, input.fillAtomic(message));
          break;
        case "nativeagent.page.input.readback":
          result = form.withForm(message, input.readInput(message));
          break;
        case "nativeagent.page.input.release":
          input.release(message.actionId);
          result = { released: true };
          break;
        case "nativeagent.page.input.keyup":
          input.forgetKey(message.actionId);
          result = { settling: true };
          break;
        case "nativeagent.page.select":
          result = form.withForm(message, input.selectNode(message));
          break;
        case "nativeagent.page.set_checked":
          result = form.withForm(message, input.setCheckedNode(message));
          break;
        case "nativeagent.page.double_click":
          result = input.clickNode(message, "double_click");
          break;
        case "nativeagent.page.drag":
          result = dragNode(message);
          break;
        case "nativeagent.page.wait":
          result = message.text === undefined ? waits.waitForNodeState(message) : waits.waitForText(message);
          break;
        case "nativeagent.page.scroll":
          result = scrollPage(message);
          break;
        case "nativeagent.page.media":
          result = controlMedia(message);
          break;
        default:
          throw pageError("unknown_page_action", "Unknown page action.");
      }
      if (result instanceof Promise) {
        void result.then(
          (value) => sendResponse({ ok: true, result: value }),
          (error) => sendPageError(sendResponse, error),
        );
        return true;
      }
      sendResponse({ ok: true, result });
    } catch (error) {
      sendPageError(sendResponse, error);
    }
    return false;
  };
  chrome.runtime.onMessage.addListener(messageListener);
  chrome.runtime.onConnect.addListener(acceptEmbeddingPort);
  window.addEventListener("message", frameReadingListener);
  const runtime = chrome.runtime;
  const retire = () => {
    disposed = true;
    if (runtime.id) runtime.onConnect.removeListener(acceptEmbeddingPort);
    closeEmbeddingReads();
    window.removeEventListener("message", frameReadingListener);
    document.removeEventListener("DOMContentLoaded", announceReader);
    window.removeEventListener("pageshow", announceReader);
    window.navigation.removeEventListener("currententrychange", announcePageRoute);
    stopChangeStream();
    domObserver.disconnect();
    observedShadowRoots.clear();
    snapshots.clear();
    form.release();
    scrollObservation = null;
    for (const [kind, listener] of inputBindings) window.removeEventListener(kind, listener, { capture: true });
    for (const run of activeRuns) stopRun(run, "tab_not_owned");
  };
  const teardown = () => {
    retire();
    input.releaseAll();
    // An invalidated extension context has already lost its runtime listener.
    if (runtime.id) runtime.onMessage.removeListener(messageListener);
  };
  teardown.isActive = () => !disposed && Boolean(runtime.id);
  globalThis.__nativeAgentPageAgent = teardown;

  // A reloaded or updated extension orphans this copy: its runtime is gone and
  // every send throws "Extension context invalidated". Stop quietly instead.
  function notifyHost(message) {
    if (!chrome.runtime?.id) { teardown(); return; }
    try { void chrome.runtime.sendMessage(message).catch(() => {}); }
    catch { teardown(); }
  }

  function contentArrival(readiness) {
    if (!readiness.busy && readiness.fresh) return { by: "content_present" };
    if (readiness.loading) return { by: null, missing: readiness.busyReason };
    if (routeContentRoots && (!readiness.busy || document.readyState === "complete")) return { by: "same_document_route" };
    return { by: null };
  }

  function arrivalEvidence() {
    const { by, missing } = reading(() => contentArrival(pageReadiness("main_content")));
    if (!by) contentPresentAt = null;
    else contentPresentAt ??= performance.timeOrigin + performance.now();
    return { url: location.href, occurrence, contentBy: by, contentPresentAt, loadingReason: missing };
  }

  function announceReader() {
    if (!disposed) notifyHost({ type: "nativeagent.page.ready", url: location.href });
  }
  function announcePageRoute(event) {
    if (!event.isTrusted || event.navigationType === null) return;
    const pending = domObserver.takeRecords();
    if (pending.length) pageMutated(pending);
    occurrence = crypto.getRandomValues(new Uint32Array(4)).join("-");
    routeContentRoots = new WeakSet();
    contentPresentAt = null;
    announceReader();
  }
  window.navigation.addEventListener("currententrychange", announcePageRoute);
  document.addEventListener("DOMContentLoaded", announceReader, { once: true });
  window.addEventListener("pageshow", announceReader);
  queueMicrotask(announceReader);

  function documentKind() {
    if (document.contentType === "application/pdf") return "pdf";
    if (document.querySelector('embed[type="application/pdf"], object[type="application/pdf"]') && !normalizedText(document.body?.innerText ?? "")) return "pdf";
    return document.contentType.startsWith("image/") ? "image" : "dom";
  }

  function documentEvidence(scope = "page") {
    const kind = documentKind();
    if (kind === "pdf") return { kind, status: "unread" };
    const { fresh, loading, ...content } = pageReadiness(scope);
    return { kind, ...content };
  }

  function pageReadiness(scope) {
    if (!document.body) return { busy: true, loading: true, busyReason: "The document body has not arrived." };
    // DOMContentLoaded/load do not mean a script shell has rendered. Discover
    // its shadow roots before the first snapshot, and observe hydration there.
    pruneObservedShadowRoots();
    let regions = contentRegions([document, ...observedShadowRoots]);
    let walk = walkNow(regions.length ? regions : [document.body], window);
    observeShadowRoots(walk.shadowRoots);
    if (!regions.length) {
      regions = contentRegions(walk.shadowRoots);
      if (regions.length) walk = walkNow(regions, window);
    }
    return readinessOf(scope, walk);
  }

  function readinessOf(scope, walk, inRegion = () => true) {
    const content = walk.elements.filter(element => inRegion(element) && !overlayOf(element) && !insideNavigation(element) && !inPageChrome(element)
      && isVisible(element));
    // Qualifying prose proves content presence, not completion of later script-rendered content.
    // A loaded document also admits one block or a visible control.
    if (content.some(element => element.matches("progress, [role=progressbar]"))) {
      return { busy: true, loading: true, busyReason: `The ${scope} shows its own loading indicator; the page is still filling in.` };
    }
    const readable = content.filter(element => isPageContentElement(element) && !protectedField(element));
    // Filter each rendered text run before joining: enclosing containers
    // must not bring their excluded controls' labels back into the stamp.
    const proseOf = admitsNode => {
      const prose = [];
      for (const element of readable) {
        const text = normalizedText(inlineText(element, null, node => !isReadinessControlText(node) && !isHeadingText(node) && admitsNode(node))
          .map(part => part.text).join(""));
        if (text && prose.push(text) === 256) break;
      }
      return prose;
    };
    const prose = proseOf(() => true);
    const loaded = document.readyState === "complete";
    const longBlocks = texts => texts.filter(text => text.length >= 30).length;
    const controls = content.filter(element => element.matches("input:not([type=hidden]), textarea, select, button"));
    const enough = (count, shown) => count >= 3 || (loaded && (count >= 1 || shown));
    const blocks = longBlocks(prose);
    if (!enough(blocks, controls.length > 0) && !(loaded && walk.truncated)) {
      return { busy: true, busyReason: `The ${scope} has ${blocks} readable block${blocks === 1 ? "" : "s"} so far; the page is still filling in.` };
    }
    return { busy: false, contentStamp: contentKey(prose.join("\n").slice(0, 32_000)),
      fresh: routeContentRoots === null || enough(longBlocks(proseOf(isRouteContent)), controls.some(isRouteContent)) };
  }

  function isRouteContent(node) {
    return settled(node, "route", (current, above) => above === true || routeContentRoots.has(current),
      current => current.assignedSlot ?? current.parentNode ?? current.host);
  }

  function contentKey(text) {
    let hash = 2166136261;
    for (let index = 0; index < text.length; index++) hash = Math.imul(hash ^ text.charCodeAt(index), 16777619);
    return `${text.length}:${hash >>> 0}`;
  }

  function acceptEmbeddingPort(port) {
    if (port.name !== "nativeagent.embedding" && port.name !== "nativeagent.reader") return;
    if (disposed) { port.disconnect(); return; }
    const read = {};
    embeddingPorts.set(port, read);
    port.onDisconnect.addListener(() => {
      void chrome.runtime.lastError;
      embeddingPorts.delete(port);
      read.finish?.({ cancelled: true });
    });
    port.onMessage.addListener(binding => {
      if (!embeddingPorts.has(port)) return;
      Object.assign(read, binding);
      port.postMessage({ ready: read.frameReadId });
    });
  }

  function closeEmbeddingReads() {
    for (const [port, read] of embeddingPorts) {
      embeddingPorts.delete(port);
      read.finish?.({ cancelled: true });
      port.disconnect();
    }
  }

  // Resolve the actual embedding element by Window identity, including a
  // cross-origin frame. No URL/name guess is an embedding proof. Only layout
  // classification crosses this page message; it carries no action authority.
  async function frameReadingListener(event) {
    const request = event.data;
    if (disposed || request?.type !== "nativeagent.frame.reading" || typeof request.nonce !== "string"
      || request.nonce.length > 64 || event.source === window) return;
    const binding = [...embeddingPorts].find(([, read]) => read.childNonce === request.nonce);
    if (!binding || binding[1].finish) return;
    const [port, read] = binding;
    try { await replyWithEmbedding(event, request, read); }
    catch {
      embeddingPorts.delete(port);
      read.finish?.({ cancelled: true });
      port.disconnect();
    }
  }

  async function replyWithEmbedding(event, request, read) {
    const roots = [document, ...observedShadowRoots];
    const frame = roots.flatMap(root => [...root.querySelectorAll("iframe, frame")])
      .find(element => element.contentWindow === event.source);
    if (!frame) {
      event.source.postMessage({ type: "nativeagent.frame.reading.reply", nonce: request.nonce,
        known: false, overlay: false, cause: "The parent could not find this frame's embedding element." }, "*");
      return;
    }
    const ancestor = await embeddingOverlay(read);
    if (disposed || ancestor.cancelled) return;
    if (!frame.isConnected) throw pageError("frame_unreadable", "The embedding element was removed during capture.");
    const overlay = Boolean(overlayOf(frame)) || ancestor.overlay === true;
    event.source.postMessage({ type: "nativeagent.frame.reading.reply", nonce: request.nonce,
      known: overlay || ancestor.known, overlay, cause: ancestor.cause }, "*");
  }

  function embeddingOverlay(read) {
    if (window === window.top) return Promise.resolve({ known: true, overlay: false });
    if (!read?.parentNonce) return Promise.resolve({ cancelled: true });
    return new Promise(resolve => {
      const nonce = read.parentNonce;
      function finish(evidence) {
        if (read.finish !== finish) return;
        delete read.finish;
        window.removeEventListener("message", received);
        resolve(evidence);
      }
      function received(event) {
        const reply = event.data;
        if (event.source !== parent || reply?.type !== "nativeagent.frame.reading.reply" || reply.nonce !== nonce
          || typeof reply.known !== "boolean" || typeof reply.overlay !== "boolean") return;
        finish({ known: reply.known, overlay: reply.overlay, cause: reply.cause });
      }
      read.finish = finish;
      window.addEventListener("message", received);
      parent.postMessage({ type: "nativeagent.frame.reading", nonce }, "*");
    });
  }

  function requireReading(message) {
    if (disposed) throw pageError("tab_not_owned", "The page reader was replaced before capture.");
    if (cancelledActions.has(message.actionId)) throw pageError("action_cancelled", "The read was cancelled before capture.");
  }

  // One answer for the whole read of this document: what it is, and the layers asked for, content before overlay, from one budget.
  async function readFrame(message) {
    const port = message.frameReadId && [...embeddingPorts.values()].find(value => value.frameReadId === message.frameReadId);
    const embedding = await embeddingOverlay(port);
    requireReading(message);
    if (embedding.cancelled) throw pageError("frame_unreadable", "The embedding read ended before capture.");
    const kind = documentKind();
    if (kind !== "dom" && window === window.top && message.passive !== true) return { document: { kind }, layers: {} };
    const restarted = message.expectedTopURL !== undefined && message.expectedTopURL !== location.href;
    if (restarted) message = { ...message, identityOnly: false, readCursor: null, find: message.explicitFind };
    const read = { message, embedding, restarted, kind, facts: new Map(), seen: domGeneration, view: windowView(),
      moved: false, scrolled: false, overlayFor: embedding.overlay === true ? () => document.documentElement : overlayOf };
    const scrolled = () => { read.scrolled = true; };
    window.addEventListener("scroll", scrolled, { capture: true, passive: true });
    try {
      const places = during(read.facts, () => message.layers.map(readLayer => readingPlace(message, readLayer)));
      const walks = new Map();
      for (const place of places) {
        if (!walks.has(place.target)) walks.set(place.target, await descend(read, place));
        place.walk = walks.get(place.target);
        if (place.walk.truncated && place.start && !during(read.facts, () => continuedAnchor(place, place.walk.elements))) {
          place.walk = await descend(read, place, place.start);
        }
      }
      return during(read.facts, () => captureLayers(read, places));
    } finally { window.removeEventListener("scroll", scrolled, { capture: true }); }
  }

  // A page too large for one stretch is walked in several, and the tab lives between them. What the page did meanwhile drops
  // every settled fact, so each row is written from the page as it stands; only the order is the walk's, and the read says it moved.
  async function descend(read, { root, target }, start = null) {
    const walk = during(read.facts, () => readingElementWalk([root], target, { maximum: READ_ELEMENT_LIMIT, start, overlayFor: read.overlayFor }));
    pruneObservedShadowRoots();
    for (;;) {
      const done = during(read.facts, () => walk.advance(performance.now() + READ_SLICE_MS));
      observeShadowRoots(walk.shadowRoots);
      if (done) return walk.finish();
      await nextTask();
      requireReading(read.message);
      const view = windowView();
      if (read.seen === domGeneration && !read.scrolled && read.view === view) continue;
      Object.assign(read, { seen: domGeneration, scrolled: false, view, moved: true });
      read.facts.clear();
    }
  }

  // A hidden tab's scroll event can wait for its next frame, so the offsets are asked as well.
  function windowView() { return [window.scrollX, window.scrollY, window.innerWidth, window.innerHeight].join(); }

  function captureLayers(read, places) {
    const { message } = read, layers = {}, scopes = new Map();
    // Authored anchors and section labels are evidence of this capture only.
    documentLinkTargets = new WeakMap();
    let { maxNodes, maxTextChars, find } = message, askedAccess;
    for (const place of places) {
      if (!scopes.has(place.walk)) scopes.set(place.walk, readingScope(message.scope ?? "page", place.walk,
        { viewportRoot: place.viewportRoot, overlayFor: read.overlayFor }));
      const scope = scopes.get(place.walk), identityOnly = place.readLayer === "content" && message.identityOnly === true;
      if (askedAccess === undefined) askedAccess = read.kind === "dom" && message.passive !== true ? access([document, ...observedShadowRoots], scope.modals) : null;
      let layer;
      try { layer = createSnapshot({ ...message, maxNodes, maxTextChars, find, identityOnly }, read, place, scope, askedAccess); }
      catch (error) {
        // What the content left may not hold the overlay's first word. The background asks for it at its own turn.
        if (layers.content && error.code === "read_budget_too_small") break;
        throw error;
      }
      if (window === window.top && place.readLayer === "content" && read.kind === "dom") {
        const readiness = document.body && place.root === document.body && !place.start && !read.moved
          ? readinessOf("main_content", place.walk, scope.inRegion) : pageReadiness("main_content");
        layer.reading.arrival = contentArrival(readiness);
      }
      layers[place.readLayer] = layer;
      if (identityOnly) continue;
      if (layer.reading.find?.matched) find = undefined;
      maxNodes -= layer.nodes.length;
      maxTextChars -= layer.summary.text.length;
      if (layer.readMore || place.cursor?.elementOnly || maxNodes <= 0 || maxTextChars <= 0) break;
    }
    return { document: { kind: read.kind }, layers, waited: waits.holdsNow(message.actionId), ...(read.restarted ? { restarted: true } : {}) };
  }

  // Where a layer's read begins: the scroller it follows and the place it continues from, if both still stand as they were left.
  function readingPlace(message, readLayer) {
    const given = readLayer === message.cursorLayer ? message.readCursor ?? null : null;
    let pageMoved = Boolean(given && (given.frameURL ?? given.url) !== location.href);
    const viewportObservationId = !pageMoved && given?.viewportObservationId;
    const observation = viewportObservationId && scrollObservation?.id === viewportObservationId
      && scrollObservation.tabId === message.tabId
      && (scrollObservation.target === window || scrollObservation.target.isConnected) ? scrollObservation : null;
    if (viewportObservationId && !observation) pageMoved = true;
    const target = observation?.target ?? window;
    const viewportRoot = observation?.target === window ? document.body : observation?.target;
    const view = readingViewport(target);
    let cursor = !pageMoved ? given : null;
    if (cursor?.position && (cursor.position.scrollX !== view.scrollX || cursor.position.scrollY !== view.scrollY)) {
      pageMoved = true;
      cursor = null;
    }
    const start = cursor?.position ?? (readLayer === "overlay" ? {
      overlay: true, scrollX: view.scrollX, scrollY: view.scrollY,
      distance: 0, y: -Number.MAX_SAFE_INTEGER, x: -Number.MAX_SAFE_INTEGER,
      flow: [0, 0, -Number.MAX_SAFE_INTEGER, -Number.MAX_SAFE_INTEGER], ordinal: 0,
    } : null);
    return { readLayer, observation, target, viewportRoot, root: viewportRoot ?? document.body, cursor, pageMoved, start };
  }

  function continuedAnchor({ cursor }, elements) {
    return cursor?.anchor && elements.find(element => elementIdentities.get(element) === cursor.anchor.identity
      && readingAnchorKey(element) === cursor.anchor.key);
  }

  function createSnapshot(message, read, place, scope, askedAccess) {
    // Background supplies the protocol owner's resolved limits.
    const { maxNodes, maxTextChars } = message, { embedding, overlayFor } = read;
    const { readLayer, observation, walk } = place, { modals, mainContentAvailable } = scope;
    let { cursor } = place;
    const snapshotId = crypto.randomUUID();
    const elementByNodeId = new Map();
    const actionNodeIds = new Map();
    const identityByNodeId = new Map();
    const navigationProofs = new Map();
    const selectProofs = new Map();
    const nodeIdByElement = new Map();
    const nodes = [];
    const truncationReasons = [];
    if (!embedding.known) truncationReasons.push("frame_overlay_unavailable");
    let pageMoved = place.pageMoved || read.moved;
    const inLayer = element => Boolean(overlayFor(element)) === (readLayer === "overlay");
    let { admits } = scope;
    let candidates = message.identityOnly ? [] : walk.elements.filter(element => inLayer(element) && admits(element));
    const modalNames = new Map(modals.map(modal => [modal, modalName(modal)]));
    const viewportChanged = observation ? viewportChange(observation.before, captureViewport(observation.target)) : null;
    // A continuation is a place in the rendered page, never a DOM address.
    // Recycled/removed rows simply leave whatever is now beyond that place.
    if (cursor?.anchor) {
      const anchor = continuedAnchor(place, candidates);
      if (anchor) {
        const position = walk.positions.get(anchor);
        if (compareReadingPosition(position, cursor.position) !== 0) pageMoved = true;
        cursor = { ...cursor, position };
      } else pageMoved = true;
    }
    if (cursor?.position) candidates = candidates.filter(element => compareReadingPosition(walk.positions.get(element), cursor.position) >= 0);
    const continuedElement = cursor?.position && candidates.find(element => compareReadingPosition(walk.positions.get(element), cursor.position) === 0);
    if (cursor?.position && !continuedElement) pageMoved = true;
    if (cursor?.elementOnly === true) {
      if (continuedElement?.tagName.toLowerCase() === "select") candidates = [continuedElement];
      else { pageMoved = true; cursor = null; }
    }
    const find = message.identityOnly ? undefined : message.find ?? cursor?.find;
    let found = false;
    if (find) {
      const needle = normalizedText(find).toLocaleLowerCase();
      const matches = element => isVisible(element) && !protectedField(element)
        && normalizedText(snapshotText(element) || accessibleName(element, "")).toLocaleLowerCase().includes(needle);
      let index = candidates.findIndex(matches);
      if (index < 0 && message.scope === "main_content") {
        const whole = walk.elements.filter(element => inLayer(element)
          && (!cursor?.position || compareReadingPosition(walk.positions.get(element), cursor.position) >= 0));
        const at = whole.findIndex(matches);
        if (at >= 0) { candidates = whole; index = at; admits = () => true; }
      }
      found = index >= 0;
      candidates = found ? candidates.slice(index) : [];
    }
    const readAt = (element, offsets = {}) => ({ position: walk.positions.get(element), readLayer,
      anchor: readingAnchor(element),
      ...(find && !found ? { find } : {}),
      ...(observation ? { viewportObservationId: observation.id } : {}), name: sectionName, ...offsets });
    const glyphCount = fragmentedTextGlyphCounts(candidates);
    const collapsedText = new Set();
    let nextRead = null;
    let aggregateNodeText = 0;
    const nodeByteBudget = Math.max(12_000, maxTextChars);
    const utf8 = new TextEncoder();
    let aggregateNodeBytes = 0;
    const opened = candidates.length ? headingBefore(walk, candidates[0], element => inLayer(element) && admits(element)) : null;
    let sectionName = bounded(opened ? sectionHeading(opened) : document.title, 160);
    let sectionStart = null, paragraphStart = null, paragraph = null;
    const sectionPath = () => { const heading = sectionStart?.element ?? opened; return heading && stableElementPath(heading); };
    const representedLinks = new Set();
    const checkpoint = (element) => ({ element, count: nodes.length, chars: aggregateNodeText,
      bytes: aggregateNodeBytes, sectionName,
      hasContent: nodes.some(node => !["heading", "landmark", "article"].includes(node.kind) && (node.text || node.name)) });
    const foldAtBoundary = () => {
      // Keep whole sections when they fit. A section larger than a window
      // advances by whole paragraphs; only a first oversized paragraph splits.
      const boundary = sectionStart?.hasContent ? sectionStart : paragraphStart?.count > 0 ? paragraphStart : null;
      if (!boundary) return false;
      for (const node of nodes.splice(boundary.count)) {
        const element = elementByNodeId.get(node.nodeId);
        nodeIdByElement.delete(element); elementByNodeId.delete(node.nodeId);
        identityByNodeId.delete(node.nodeId); navigationProofs.delete(node.nodeId); selectProofs.delete(node.nodeId);
        for (const ids of actionNodeIds.values()) ids.delete(node.nodeId);
      }
      aggregateNodeText = boundary.chars; aggregateNodeBytes = boundary.bytes;
      nextRead = readAt(boundary.element, { textOffset: 0, name: boundary.sectionName });
      return true;
    };
    if (walk.truncated) truncationReasons.push("walk_limit");

    function retainNode(element, presentation, fullText, selectInfo = null) {
      const nodeId = `n${nodes.length + 1}`;
      if (!elementIdentities.has(element)) elementIdentities.set(element, crypto.randomUUID());
      nodeIdByElement.set(element, nodeId); elementByNodeId.set(nodeId, element);
      // Presentation compaction never changes the full action identity.
      identityByNodeId.set(nodeId, nodeIdentity(element, bounded(accessibleName(element, fullText), 500)));
      if (selectInfo) {
        const whole = selectDescription(element, 0, Infinity);
        selectProofs.set(nodeId, { description: JSON.stringify(whole), observed: selectInfo.optionsWithheld ? whole.options : selectInfo.options });
      }
      const navigationProof = captureNavigationProof(element);
      if (navigationProof) navigationProofs.set(nodeId, navigationProof);
      const rect = boundingRect(element);
      const role = element.getAttribute("role") ?? implicitRole(element);
      const blockedByModal = modals.length > 0 && (modals.length !== 1 || !withinElement(element, modals[0]));
      const blockingDialogs = blockedByModal ? modals.filter(modal => !withinElement(element, modal))
        .map(modal => modalNames.get(modal)).filter(Boolean) : [];
      const actions = snapshotActions(element, role, blockedByModal);
      let parent = composedParent(element);
      while (parent && !nodeIdByElement.has(parent)) parent = composedParent(parent);
      nodes.push({
        nodeId, elementIdentity: elementIdentities.get(element), elementPath: stableElementPath(element),
        readAnchor: readingAnchor(element), readLayer,
        addressFragment: readableElementFragment(element, presentation.sectionName),
        parentNodeId: parent ? nodeIdByElement.get(parent) : null,
        kind: elementKind(element), role, ...readingStructure(element), value: safeValue(element),
        overlay: Boolean(overlayFor(element)),
        ...(!embedding.known ? { overlayUnknown: true } : {}),
        level: headingLevel(element), visible: true,
        states: {
          disabled: isEffectivelyDisabled(element), checked: ariaBoolean(element, "aria-checked", "checked"),
          selected: protectedField(element) ? null : ariaBoolean(element, "aria-selected", "selected"),
          expanded: nullableAriaBoolean(element.getAttribute("aria-expanded")), editable: isEditable(element), blockedByModal,
          ...(blockingDialogs.length ? { blockingDialogs } : {}),
        },
        actions, url: safeURL(element), scrollable: actions.includes("scroll"),
        bounds: { x: finite(rect.x), y: finite(rect.y), width: Math.max(0, finite(rect.width)), height: Math.max(0, finite(rect.height)) },
        ...form.observed(message, element, elementIdentities.get(element), identityByNodeId.get(nodeId), actions),
        ...presentation,
      });
      for (const action of actions) {
        if (!actionNodeIds.has(action)) actionNodeIds.set(action, new Set());
        actionNodeIds.get(action).add(nodeId);
      }
    }

    for (const element of candidates) {
      if (collapsedText.has(element)) {
        for (const child of element.children) collapsedText.add(child);
        continue;
      }
      if (!isPageContentElement(element) || !isVisible(element)) continue;
      const protectedBy = protectedField(element);
      const kind = elementKind(element);
      if (protectedBy && kind === "option") continue;
      if (kind === "image" && !meaningfulImageName(element)) continue;
      if (kind === "link" && representedLinks.has(stableElementPath(element))) continue;
      const fragmented = element.children.length > 0 && glyphCount(element) >= 2 && !element.closest("pre, code");
      const linksByPath = new Map();
      const runs = fragmented ? [] : inlineText(element, linksByPath);
      const fullText = protectedBy ? "" : fragmented ? normalizedText(visibleFragmentedText(element)) : snapshotText(element, runs);
      let textOffset = element === continuedElement ? (cursor?.textOffset ?? 0) : 0;
      if (textOffset > fullText.length) { pageMoved = true; textOffset = 0; }
      let text = fullText.slice(textOffset);
      let name = bounded(accessibleName(element, text), 500);
      if (kind === "image") {
        const box = boundingRect(element);
        const visual = ["canvas", "svg"].includes(element.localName) ? "chart/graphic" : "image";
        name = `${name} (${visual}, ${Math.round(box.width)} × ${Math.round(box.height)} CSS px)`;
      }
      // Layout wrappers repeat the entire feed at every nesting level. Keep
      // semantic containers and controls, and preserve direct/leaf text instead.
      if (!fragmented && !text && isRedundantLayoutWrapper(element, kind)) continue;
      if (fragmented) for (const child of element.children) collapsedText.add(child);
      if (fragmented && !text) continue;
      if (!name && !text && kind === "other") continue;
      const heading = sectionHeading(element);
      if (heading) { sectionName = bounded(heading, 160); sectionStart = checkpoint(element); }
      const block = readingBlock(element);
      if (block !== paragraph) { paragraph = block; paragraphStart = checkpoint(element); }
      if (nodes.length >= maxNodes) {
        truncationReasons.push("node_limit");
        if (!foldAtBoundary()) nextRead = readAt(element, { textOffset: 0 });
        break;
      }
      let optionOffset = element === continuedElement ? (cursor?.optionOffset ?? 0) : 0;
      if (element.options && optionOffset > element.options.length) { pageMoved = true; optionOffset = 0; }
      const selectInfo = element.tagName.toLowerCase() === "select" ? selectShown(element, optionOffset) : null;
      if (selectInfo) name = bounded(accessibleName(element, fullText), 500);
      let optionChars = 0, optionBytes = 0;
      const optionCosts = selectInfo?.options.map((option, index) => {
        const json = JSON.stringify(option), comma = Number(index > 0);
        const chars = json.length + comma, bytes = utf8.encode(json).length + comma;
        optionChars += chars; optionBytes += bytes;
        return { chars, bytes };
      });
      let envelopeSize = selectInfo ? selectEnvelopeSize(selectInfo) : 0;
      let elementMore = null;
      if (selectInfo && (optionOffset || selectInfo.optionsTruncated
        || name.length + text.length + optionChars + envelopeSize > maxTextChars - aggregateNodeText
        || utf8.encode(name + text).length + optionBytes + envelopeSize > nodeByteBudget - aggregateNodeBytes)) {
        selectInfo.optionOffset = optionOffset;
        envelopeSize = selectEnvelopeSize(selectInfo);
        const room = maxTextChars - aggregateNodeText - name.length;
        const byteRoom = nodeByteBudget - aggregateNodeBytes - utf8.encode(name).length;
        const offered = selectInfo.options.length;
        while (selectInfo.options.length && (optionChars + envelopeSize > room || optionBytes + envelopeSize > byteRoom)) {
          selectInfo.options.pop();
          const { chars, bytes } = optionCosts[selectInfo.options.length];
          optionChars -= chars; optionBytes -= bytes;
          if (!selectInfo.optionsTruncated) {
            selectInfo.optionsTruncated = true;
            envelopeSize = selectEnvelopeSize(selectInfo);
          }
        }
        if (optionChars + envelopeSize > room || optionBytes + envelopeSize > byteRoom || (offered && !selectInfo.options.length)) {
          if (foldAtBoundary()) { truncationReasons.push("text_limit"); break; }
          nextRead = readAt(element, { textOffset, optionOffset, ...(cursor?.elementOnly ? { elementOnly: true } : {}) });
          if (!nodes.length) throw pageError("read_budget_too_small", "The read budget cannot hold this control's name and next choice. Increase max_text_chars.");
          truncationReasons.push("text_limit");
          break;
        }
        const textRoom = room - optionChars - envelopeSize, textByteRoom = byteRoom - optionBytes - envelopeSize;
        let end = 0, bytes = 0;
        for (const character of text) {
          const size = utf8.encode(character).length;
          if (end + character.length > textRoom || bytes + size > textByteRoom) break;
          end += character.length; bytes += size;
        }
        const nextOption = optionOffset + selectInfo.options.length;
        if (end < text.length || nextOption < selectInfo.optionCount) {
          if (!end && nextOption === optionOffset) {
            nextRead = readAt(element, { textOffset, optionOffset, ...(cursor?.elementOnly ? { elementOnly: true } : {}) });
            if (!nodes.length) throw pageError("read_budget_too_small", "The read budget cannot hold the next character. Increase max_text_chars.");
            truncationReasons.push("text_limit");
            break;
          }
          elementMore = { url: location.href, ...readAt(element, { elementOnly: true,
            textOffset: textOffset + end, optionOffset: nextOption }) };
          text = text.slice(0, end);
        }
        if (!optionOffset && !elementMore) {
          delete selectInfo.optionOffset;
          envelopeSize = selectEnvelopeSize(selectInfo);
        }
      }
      const choiceChars = optionChars + envelopeSize, choiceBytes = optionBytes + envelopeSize;
      // A prose prefix and every link proof it names are budgeted together.
      // Prefix costs only grow, so a bounded binary search finds a window
      // that advances without ever leaving dangling action references.
      const groupFor = value => {
        const inline = inlineTextWindow(runs, textOffset, value.length);
        const proofs = [];
        for (const path of new Set(inline.map(part => part.elementPath).filter(Boolean))) {
          const link = linksByPath.get(path);
          if (!link) throw pageError("inline_proof_unavailable", "An inline link lost its action evidence during capture.");
          if (link === element || nodeIdByElement.has(link)) continue;
          const text = snapshotText(link), name = bounded(accessibleName(link, text), 500);
          proofs.push({ link, text, name, path });
        }
        const chars = name.length + value.length + choiceChars + proofs.reduce((sum, proof) => sum + 2 * proof.name.length, 0);
        const bytes = utf8.encode(name + value).length + choiceBytes + proofs.reduce((sum, proof) => sum + 2 * utf8.encode(proof.name).length, 0);
        return { inline, proofs, chars, bytes, fits: nodes.length + 1 + proofs.length <= maxNodes
          && aggregateNodeText + chars <= maxTextChars && aggregateNodeBytes + bytes <= nodeByteBudget };
      };
      let group = groupFor(text);
      if (!group.fits) {
        truncationReasons.push(nodes.length + 1 + group.proofs.length > maxNodes ? "node_limit" : "text_limit");
        if (foldAtBoundary()) break;
        const characters = Array.from(text);
        let low = 0, high = characters.length;
        while (low < high) {
          const middle = Math.ceil((low + high) / 2);
          if (groupFor(characters.slice(0, middle).join("")).fits) low = middle;
          else high = middle - 1;
        }
        const prefix = characters.slice(0, low).join("");
        group = groupFor(prefix);
        if (!group.fits || (!prefix && text)) {
          if (!nodes.length) throw pageError("read_budget_too_small", "The read budget cannot hold the next prose character and its link proof. Increase max_nodes or max_text_chars.");
          nextRead = readAt(element, { textOffset, optionOffset });
          break;
        }
        text = prefix;
        nextRead = readAt(element, { textOffset: textOffset + text.length, optionOffset });
      }
      aggregateNodeText += group.chars;
      aggregateNodeBytes += group.bytes;

      retainNode(element, {
        readPosition: walk.positions.get(element),
        name,
        text,
        textOffset,
        sectionName,
        sectionPath: sectionPath(),
        paragraphPath: stableElementPath(paragraph),
        inlineText: group.inline,
        inline: ["inline", "inline-block", "contents"].includes(computedStyle(element).display),
        ...(selectInfo ? { select: selectInfo } : {}),
        ...(elementMore ? { more: elementMore } : {}),
        ...(!protectedBy && element.validity ? {
          formState: {
            required: element.required === true,
            readOnly: element.readOnly === true,
            valid: element.validity.valid === true,
            failures: ["valueMissing", "typeMismatch", "patternMismatch", "tooLong", "tooShort", "rangeUnderflow", "rangeOverflow", "stepMismatch", "badInput", "customError"]
              .filter((key) => element.validity[key] === true),
          },
        } : {}),
      }, fragmented ? snapshotText(element) : fullText, selectInfo);
      for (const proof of group.proofs) retainNode(proof.link, {
        readPosition: walk.positions.get(element), textOffset, sectionName,
        sectionPath: sectionPath(),
        paragraphPath: stableElementPath(paragraph),
        parentNodeId: null, name: proof.name, text: proof.name, inlineProof: true,
      }, proof.text);
      for (const part of group.inline) if (part.elementPath) representedLinks.add(part.elementPath);
      if (nextRead) break;
    }
    if (!message.identityOnly && !cursor?.elementOnly && !nextRead && walk.nextElement
      && inLayer(walk.nextElement)
      && (!cursor?.position || compareReadingPosition(walk.positions.get(walk.nextElement), cursor.position) > 0)) {
      const nextSection = bounded(sectionHeading(walk.nextElement) || sectionName, 160);
      if (!foldAtBoundary()) nextRead = readAt(walk.nextElement, { textOffset: 0, name: nextSection });
    }
    // A body prefix keeps returning old feed items after scrolling and can
    // consume the budget before replies. Summarize the same viewport evidence
    // as the nodes. Keep container prose too: an article can have direct text
    // followed by buttons, without a separate text leaf for that prose.
    const rawSummary = nodes.length ? nodes.filter(node => !node.inlineProof)
      .map((node) => node.text || node.name).filter(Boolean).join("\n")
      : (!find && !document.body?.children?.length ? normalizedText(readText(document.body)) : "");
    const summaryText = bounded(rawSummary, maxTextChars);
    if (summaryText.length < rawSummary.length) truncationReasons.push("text_limit");
    const snapshot = {
      snapshotId,
      tabId: message.tabId,
      userSequence: message.userSequence,
      capturedAt: new Date().toISOString(),
      url: location.href,
      title: bounded(document.title ?? "", 1_024),
      ...(read.kind === "dom" ? {} : { document: { kind: read.kind, ...(read.kind === "pdf" ? { status: "unread" } : {}) } }),
      access: askedAccess,
      language: bounded(document.documentElement?.lang ?? navigator.language ?? "", 64),
      rendering: {
        visibility: ["visible", "hidden"].includes(document.visibilityState) ? document.visibilityState : "unknown",
        readyState: ["loading", "interactive", "complete"].includes(document.readyState) ? document.readyState : "unknown",
        scope: "rendered_dom_only",
      },
      reading: { scope: message.scope ?? "page", mainContentAvailable,
        overlayKnown: embedding.known,
        ...(find ? { find: { text: find, matched: found, walkLimited: walk.truncated } } : {}),
        sections: [...new Set(nodes.filter(node => !node.inlineProof).map(node => node.sectionName).filter(Boolean))],
        fromViewport: true, pageMoved, viewportObservationId: observation?.id ?? null,
        ...(observation ? { viewportChanged } : {}) },
      viewport: {
        width: finite(window.innerWidth),
        height: finite(window.innerHeight),
        scrollX: finite(window.scrollX),
        scrollY: finite(window.scrollY),
        documentWidth: finite(document.documentElement?.scrollWidth),
        documentHeight: finite(document.documentElement?.scrollHeight),
      },
      summary: {
        text: summaryText,
        nodeCount: nodes.length,
        truncated: truncationReasons.length > 0,
        truncationReasons: [...new Set(truncationReasons)],
        gaps: embedding.known ? [] : [{ code: "frame_overlay_unavailable",
          message: embedding.cause }],
      },
      nodes,
      spent: { chars: aggregateNodeText, bytes: aggregateNodeBytes },
      readMore: nextRead ? { url: location.href, ...nextRead, name: bounded(normalizedText(nextRead.name || "Remaining page"), 160) } : null,
      frame: {
        name: bounded(frameName(), 500),
        url: location.href,
        origin: self.origin,
      },
    };
    if (message.passive === true) {
      for (const [id, previous] of snapshots) {
        if (previous.passive === true && previous.captureId !== message.captureId) snapshots.delete(id);
      }
    } else if (![...snapshots.values()].some(previous => previous.captureId === message.captureId)) snapshots.clear();
    snapshots.set(snapshotId, {
      tabId: message.tabId, domGeneration, elementByNodeId, actionNodeIds, identityByNodeId,
      navigationProofs, selectProofs, modals: read.moved ? undefined : modals, capturedAt: Date.now(), pageURL: location.href,
      passive: message.passive === true, captureId: message.captureId,
    });
    return snapshot;
  }

  function snapshotActions(element, role, blockedByModal) {
    if (isSecretField(element) || blockedByModal) return [];
    const actions = [];
    // A text field is clickable too: clicking or double-clicking it is normal.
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

  function openModals() {
    return composedElementWalk(document, SNAPSHOT_ELEMENT_LIMIT).elements.filter(element => isModal(element) && isVisible(element));
  }

  function controlIdentity(element) {
    return JSON.stringify([element.localName, element.getAttribute("role"), element.localName === "input" ? element.type : null, linkURL(element)]);
  }

  function dragNode(message) {
    const source = requireActionableSnapshotNode(message.snapshotId, message.nodeId, "drag");
    const target = requireActionableSnapshotNode(message.snapshotId, message.targetNodeId, "drop");
    if (source === target) throw pageError("invalid_drag_target", "Drag requires two different observed nodes.");
    if (typeof DataTransfer !== "function" || typeof DragEvent !== "function") {
      throw pageError("drag_unavailable", "This page cannot construct HTML drag events.");
    }
    const sourceParent = composedParent(source), targetParent = composedParent(target);
    const check = () => {
      requireActionableSnapshotNode(message.snapshotId, message.nodeId, "drag");
      requireActionableSnapshotNode(message.snapshotId, message.targetNodeId, "drop");
      if (!source.draggable || !isVisible(source) || !isVisible(target)
        || composedParent(source) !== sourceParent || composedParent(target) !== targetParent) {
        throw pageError("node_stale", "A drag endpoint changed.");
      }
      requireEnabledNode(source, "drag"); requireEnabledNode(target, "drop");
      if (composedElementWalk(document.body).elements.some((element) => isModal(element) && isVisible(element)
        && (!withinElement(source, element) || !withinElement(target, element)))) {
        throw pageError("modal_target_required", "Both drag endpoints must remain inside the modal.");
      }
    };
    check();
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

  async function controlMedia(message) {
    if (cancelledActions.has(message.actionId)) throw pageError("action_cancelled", "Media control was cancelled before acting.");
    if (message.operation === "seek" && (!Number.isFinite(message.seconds) || message.seconds < 0)) throw pageError("invalid_payload", "Seek requires nonnegative seconds.");
    const elements = composedElementWalk(document.body, Number.MAX_SAFE_INTEGER).elements;
    const modals = elements.filter((element) => isModal(element) && isVisible(element));
    const media = elements.find((element) => element.matches("audio,video") && !isEffectivelyDisabled(element)
      && (modals.length === 0 || (modals.length === 1 && withinElement(element, modals[0]))));
    if (!media) throw pageError("media_unavailable", "No audio/video element is available in this page. Read the page to locate its player.");
    const beforeTime = media.currentTime;
    let advancing = false;
    const state = (completed, reason = null) => ({ operation: message.operation, completed,
      outcome: completed ? "succeeded" : "outcome_unknown", verification: completed ? "verified" : "not_verified",
      paused: media.paused, currentTime: media.currentTime, beforeTime,
      currentTimeAdvancing: advancing, playbackStarted: message.operation === "play" && advancing, reason });
    // The player's own events prove the effect, not an arbitrary sleep.
    const events = ["timeupdate", "pause", "ended", "error", "seeked"];
    return new Promise((resolve) => {
      let done = false, timer = null;
      const finish = (completed, reason) => {
        if (done) return;
        done = true;
        clearTimeout(timer);
        for (const event of events) media.removeEventListener(event, observe);
        activeRuns.delete(run);
        resolve(state(completed, reason));
      };
      const observe = (event) => {
        if (message.operation === "pause") {
          if (event.type === "pause") void nextTask().then(settlePause);
          else if (event.type === "error") finish(false, "The player reported an error before confirming the pause.");
        } else if (message.operation === "seek") {
          if (event.type === "seeked") {
            const landed = Math.abs(media.currentTime - message.seconds) < 0.1;
            finish(landed, landed ? null : `The player settled at ${media.currentTime} seconds, not the requested position.`);
          } else if (event.type === "error") finish(false, "The player reported an error before confirming the seek.");
        } else if (event.type === "timeupdate" && !media.paused && media.currentTime > beforeTime) { advancing = true; finish(true); }
        else if (["pause", "ended", "error"].includes(event.type)) finish(false, "Playback did not advance before the player stopped.");
      };
      const settlePause = () => {
        const held = media.isConnected && media.paused;
        finish(held, held ? null : "Pause was not verified: the page resumed the player or removed it.");
      };
      const run = { tabId: message.tabId, actionId: message.actionId,
        set stopReason(reason) { finish(false, reason); } };
      activeRuns.add(run);
      for (const event of events) media.addEventListener(event, observe);
      // Buffering or a background tab can hold the clock still: answer before the control deadline.
      timer = setTimeout(() => finish(false, message.operation === "seek" ? "The player did not confirm the seek within 5 seconds."
        : message.operation === "pause" ? "The player did not confirm the pause within 5 seconds."
        : `Playback did not advance within 5 seconds (paused: ${media.paused}).`), 5000);
      if (message.operation === "pause") {
        if (media.paused) void nextTask().then(settlePause);
        else media.pause();
      } else if (message.operation === "seek") media.currentTime = message.seconds;
      else void media.play().catch((error) => finish(false, `Playback was refused: ${error.message}`));
    });
  }

  async function scrollPage(message) {
    let target = window;
    if (!message.targetNodeId && composedElementWalk(document.body).elements.some((element) => isModal(element) && isVisible(element))) {
      throw pageError("modal_target_required", "A modal is open; use a fresh scrollable node inside it rather than scrolling the page behind it.");
    }
    if (message.targetNodeId) {
      target = requireActionableSnapshotNode(message.snapshotId, message.targetNodeId, "scroll");
    }
    const position = () => ({
      x: finite(target === window ? window.scrollX : target.scrollLeft),
      y: finite(target === window ? window.scrollY : target.scrollTop),
    });
    const before = position();
    const observation = { id: crypto.randomUUID(), tabId: message.tabId, target, before: reading(() => captureViewport(target)) };
    scrollObservation = observation;
    // `auto` inherits CSS smooth scrolling, so its immediate readback can
    // precede the movement. Explicit instant scrolling also works in inactive
    // tabs without waiting on a throttled animation frame.
    target.scrollBy({ left: message.deltaX, top: message.deltaY, behavior: "instant" });
    const after = position();
    const extent = target === window ? (document.scrollingElement ?? document.documentElement) : target;
    const viewportHeight = target === window ? window.innerHeight : target.clientHeight;
    const maximumY = Math.max(0, finite(extent?.scrollHeight) - finite(viewportHeight));
    const movedX = after.x - before.x;
    const movedY = after.y - before.y;
    let scrollNotification = "browser_managed";
    if ((movedX !== 0 || movedY !== 0) && document.visibilityState === "hidden") {
      // Chrome can defer native scroll events with hidden-page rendering even
      // though layout offsets already changed. Notify ordinary page listeners
      // without activating the tab or manufacturing trusted user input. A later
      // native event is still Chrome's to deliver; never intercept it.
      const eventTarget = target === window ? document : target;
      eventTarget.dispatchEvent(new Event("scroll", { bubbles: target === window }));
      scrollNotification = "supplemental_untrusted_hidden";
    }
    // Yield to the browser's scroll handlers before readback. This task yield
    // is not a feed-completion deadline: later loads arrive through page news.
    const generation = domGeneration;
    if (movedX !== 0 || movedY !== 0) {
      await nextTask();
    }
    return {
      snapshotId: message.snapshotId ?? null,
      targetNodeId: message.targetNodeId ?? null,
      scrolled: movedX !== 0 || movedY !== 0,
      outcome: "succeeded", verification: "page_acknowledged",
      coordinateScope: target === window ? "window" : "element",
      scrollX: after.x,
      scrollY: after.y,
      movedX,
      movedY,
      scrollNotification,
      remainingUp: Math.max(0, after.y),
      remainingDown: Math.max(0, maximumY - after.y),
      atTop: after.y <= 1,
      atBottom: after.y >= maximumY - 1,
      observationScope: "immediate_position_not_feed_completion",
      contentChangedAfterScroll: domGeneration !== generation,
      readCursor: { url: location.href, viewportObservationId: observation.id },
    };
  }

  // Keep the before evidence locally, bound to this exact scroll and tab.
  // The comparison happens in the read itself, so a load between the action
  // reply and readback cannot be mistaken for an unchanged viewport.
  function captureViewport(target, walk = walkNow([target === window ? document.body : target], target)) {
    if (walk.truncated && walk.positions.get(walk.nextElement).distance === 0) return null;
    const rows = walk.elements.filter(element => isPageContentElement(element) && isVisible(element) && intersectsViewport(element)).map(element => {
      const rect = boundingRect(element);
      const text = snapshotText(element);
      return { element, content: JSON.stringify([text, accessibleName(element, text), safeValue(element),
        element.getAttribute("role"), element.getAttribute("aria-expanded"), element.getAttribute("aria-checked"),
        element.getAttribute("aria-selected"), element.checked, element.selected, isEffectivelyDisabled(element),
        element.options ? Array.from(element.options, option => option.selected) : null,
        safeURL(element), rect.x, rect.y, rect.width, rect.height]) };
    });
    return { rows, x: target === window ? window.scrollX : target.scrollLeft,
      y: target === window ? window.scrollY : target.scrollTop };
  }

  function viewportChange(before, after) {
    if (!before || !after) return null;
    return before.x !== after.x || before.y !== after.y || before.rows.length !== after.rows.length
      || before.rows.some((item, index) => item.element !== after.rows[index].element || item.content !== after.rows[index].content);
  }

  function nodeIdentity(element, name) {
    const role = element.getAttribute("role") ?? implicitRole(element);
    return `${element.tagName.toLowerCase()}\u0000${role}\u0000${name}`;
  }

  function currentNodeIdentity(element) {
    const text = snapshotText(element);
    return nodeIdentity(element, bounded(accessibleName(element, text), 500));
  }

  function snapshotText(element, runs = null) { return once(element, "text", () => textShown(element, runs)); }

  function textShown(element, runs) {
    if (protectedField(element)) return "";
    // Visible inline runs keep offscreen feed text out of container prose.
    const kind = elementKind(element);
    if (!isPageContentElement(element) || kind === "image") return "";
    if (isPreformatted(element)) return readText(element);
    if (element.tagName === "TIME") return normalizedText(readText(element));
    const control = ["button", "link", "tab", "menuitem", "heading", "option", "select", "input"].includes(kind);
    const raw = !control && element.children?.length && element.childNodes
      ? (runs ?? inlineText(element)).map((part) => part.text).join("")
      : (["button", "link", "tab", "menuitem", "heading"].includes(kind)
        ? visibleControlText(element) : readText(element));
    return element.querySelector("code") && !element.closest("pre") ? raw : normalizedText(raw);
  }

  function inlineText(element, linkTargets, includeText = () => true) {
    if (protectedField(element)) return [];
    const parts = [];
    const preformatted = isPreformatted(element);
    function visit(parent, link = null, code = false) {
      for (const child of parent.childNodes ?? []) {
        if (child.nodeType === 3) {
          if (!includeText(child)) continue;
          if (link) linkTargets?.set(stableElementPath(link), link);
          parts.push({ text: child.textContent ?? "", ...(link ? { elementPath: stableElementPath(link), href: safeURL(link) } : {}), ...(code ? { code: true } : {}) });
        }
        else if (child.nodeType === 1) {
          if (!isPageContentElement(child) || protectedField(child)) continue;
          if (elementKind(child) === "image") continue;
          if (insideNavigation(child) && !insideNavigation(element)) continue;
          if (child.tagName === "BR") { parts.push({ text: preformatted ? "\n" : " " }); continue; }
          const style = computedStyle(child);
          if (style.display === "none" || style.visibility === "hidden" || transparent(child, style)) continue;
          if (isTextClipped(child, style)) continue;
          if (preformatted || ["inline", "inline-block", "inline-flex", "contents"].includes(style.display)) visit(child, child.tagName === "A" ? child : link, code || child.tagName === "CODE");
        }
      }
    }
    visit(element, element.tagName === "A" ? element : null, element.tagName === "CODE");
    // Match snapshotText's whitespace normalization without losing run positions.
    let space = true;
    for (const part of parts) {
      if (preformatted) continue;
      if (!part.code) part.text = part.text.replace(/\s+/g, " ");
      if (space && !part.code) part.text = part.text.replace(/^ /, "");
      if (part.text) space = !part.code && part.text.endsWith(" ");
    }
    if (!preformatted && parts.length && !parts[parts.length - 1].code) parts[parts.length - 1].text = parts[parts.length - 1].text.replace(/ $/, "");
    const joined = [];
    for (const part of parts) {
      const previous = joined[joined.length - 1];
      if (previous && previous.elementPath === part.elementPath && previous.code === part.code) previous.text += part.text;
      else joined.push(part);
    }
    return joined;
  }

  function visibleControlText(element) {
    // Preserve the browser's rendered text (including CSS text transforms)
    // unless structure proves that it contains clipped or navigation copies.
    if (protectedField(element)) return "";
    const navigational = insideNavigation(element);
    if (![...element.querySelectorAll("*")].some(child => isTextClipped(child)
      || transparent(child, computedStyle(child)) || (insideNavigation(child) && !navigational))) {
      return readText(element);
    }
    return [...element.childNodes].map(child => {
      if (child.nodeType === 3) return child.textContent ?? "";
      if (child.nodeType !== 1 || !isPageContentElement(child) || elementKind(child) === "image") return "";
      const style = computedStyle(child);
      if (style.display === "none" || style.visibility === "hidden" || transparent(child, style)
        || isTextClipped(child, style) || (insideNavigation(child) && !insideNavigation(element))) return "";
      if (child.tagName === "BR") return "\n";
      const value = visibleControlText(child);
      return ["inline", "inline-block", "inline-flex", "contents"].includes(style.display) ? value : "\n" + value + "\n";
    }).join("");
  }

  function inlineTextWindow(runs, offset, length) {
    let position = 0;
    return runs.flatMap(part => {
      const start = position; position += part.text.length;
      const text = part.text.slice(Math.max(0, offset - start), Math.max(0, Math.min(part.text.length, offset + length - start)));
      return text ? [{ ...part, text }] : [];
    });
  }

  // Only plain inline descendants, read after their parent, qualify: never absorb controls, paragraph boundaries,
  // shadow content or offscreen prose. Visibility is applied when assembling text, so transparent glyphs do not
  // prevent their visible siblings collapsing. Settled bottom-up, and only for the rows a read reaches.
  function fragmentedTextGlyphCounts(elements) {
    const places = new Map(elements.map((element, index) => [element, index])), counts = new Map();
    const runsOnIn = (parent, child) => places.get(child) > places.get(parent) && ["inline", "inline-block"].includes(computedStyle(child).display);
    const plain = element => elementKind(element) === "other" && !element.getAttribute("role")
      && !["PRE", "CODE"].includes(element.tagName) && !element.getAttribute("aria-label") && !element.getAttribute("aria-labelledby")
      && !elementShadowRoot(element) && element.localName !== "slot" && element instanceof HTMLElement
      && !element.isContentEditable && !isKeypressable(element, "") && !isScrollable(element) && element.draggable !== true;
    return function count(element) {
      const waiting = [element];
      while (waiting.length) {
        const current = waiting[waiting.length - 1];
        if (counts.has(current)) { waiting.pop(); continue; }
        const children = [...current.children];
        if (!plain(current) || !children.every(child => runsOnIn(current, child))) { counts.set(current, null); continue; }
        const unsettled = children.filter(child => !counts.has(child));
        if (unsettled.length) { for (const child of unsettled) waiting.push(child); continue; }
        const glyphs = [...current.childNodes].filter(node => node.nodeType === 3 && [...normalizedText(node.textContent ?? "")].length === 1).length;
        counts.set(current, children.some(child => counts.get(child) === null) ? null
          : children.reduce((sum, child) => sum + counts.get(child), glyphs));
      }
      return counts.get(element);
    };
  }

  function visibleFragmentedText(element) {
    if (protectedField(element)) return "";
    const raw = Array.from(element.childNodes).map((node) => {
      if (node.nodeType === 3) return node.textContent ?? "";
      if (node.nodeType === 1 && node.tagName === "BR") return "\n";
      return node.nodeType === 1 ? visibleFragmentedText(node) : "";
    }).join("");
    // Keep whitespace-only spans, including those with no measurable box.
    // Normalize only after joining so spaces between visible glyphs survive.
    // A glyph must be seen AND on screen: a run crossing the viewport edge
    // keeps only what is in view, as each glyph row did before collapsing.
    return !normalizedText(raw) || isVisible(element) ? raw : "";
  }

  function requireActionableSnapshotNode(snapshotId, nodeId, action, recheckModals = false) {
    if (form.isHeld(snapshotId)) return form.requireHeld(nodeId, action);
    // A changing feed does not make an unchanged navigation landmark unusable.
    // This narrow exception permits click only, never edits or feed actions.
    const retained = snapshots.get(snapshotId);
    const proof = action === "click" ? retained?.navigationProofs.get(nodeId) : null;
    const allowNavigation = proof && navigationProofMatches(proof, retained);
    const snapshot = allowNavigation ? retained : requireSnapshot(snapshotId);
    const element = snapshot.elementByNodeId.get(nodeId);
    if (!element?.isConnected || element.ownerDocument !== document) throw pageError("node_stale", "The snapshot node is no longer in the admitted document.");
    if (action !== "wait") {
      if (isSecretField(element)) throw pageError("protected_field", "Password and one-time code fields are typed by the user, in Chrome.");
      if (!isVisible(element)) throw pageError("node_not_visible", "The snapshot node is no longer visible.");
      requireModalAdmission(element, recheckModals || snapshot.domGeneration !== domGeneration ? undefined : snapshot.modals);
      requireEnabledNode(element, action);
    }
    if (!snapshot.actionNodeIds.get(action)?.has(nodeId) && !(action === "fill" && snapshot.actionNodeIds.get("clear")?.has(nodeId))) {
      throw pageError("node_not_actionable", `The snapshot node did not advertise a ${action} action.`);
    }
    if (snapshot.domGeneration !== domGeneration) {
      const walk = composedElementWalk(document.body);
      if (walk.truncated || walk.elements.some((candidate) => isModal(candidate) && isVisible(candidate))) {
        throw pageError("snapshot_stale", "Refresh the page before acting across a modal or incomplete page boundary.");
      }
    }
    // Recheck captured identity even when shadow-root changes bypass the document observer.
    const expected = snapshot.identityByNodeId?.get(nodeId);
    if (expected !== undefined && currentNodeIdentity(element) !== expected) {
      throw pageError("node_identity_changed", "The snapshot node is no longer the control it described.");
    }
    return element;
  }

  function captureNavigationProof(element) {
    const isTab = element.getAttribute("role") === "tab";
    if ((!isTab && element.tagName.toLowerCase() !== "a") || element.getAttribute("download") !== null
      || (element.getAttribute("target") && element.getAttribute("target") !== "_self")) return null;
    if (!isTab || element.href) {
      let url;
      try { url = new URL(element.href); } catch { return null; }
      if (!/^https?:$/.test(url.protocol) || url.origin !== new URL(location.href).origin) return null;
    }
    const ancestors = [];
    let scope = null;
    for (let parent = composedParent(element); parent; parent = composedParent(parent)) {
      ancestors.push(parent);
      if (!scope && (parent.tagName?.toLowerCase() === "nav" || parent.getAttribute?.("role") === "navigation"
        || (isTab && parent.getAttribute?.("role") === "tablist"))) scope = parent;
    }
    if (!scope) return null;
    return { element, scope, ancestors, href: element.href, identity: currentNodeIdentity(element),
      controls: element.getAttribute("aria-controls"), selected: element.getAttribute("aria-selected") };
  }

  function navigationProofMatches(proof, snapshot) {
    if (Date.now() - snapshot.capturedAt > 60_000 || snapshot.pageURL !== location.href
      || !proof.element.isConnected) return false;
    const current = captureNavigationProof(proof.element);
    return current && current.href === proof.href && current.identity === proof.identity
      && current.controls === proof.controls && current.selected === proof.selected
      && current.scope === proof.scope && current.ancestors.length === proof.ancestors.length
      && current.ancestors.every((element, index) => element === proof.ancestors[index]);
  }

  function requireEnabledNode(element, action) {
    if (isEffectivelyDisabled(element)) {
      throw pageError("node_disabled", `The snapshot node is disabled, so the ${action} would do nothing.`);
    }
  }

  function isEffectivelyDisabled(element) {
    // Include inherited browser-disabled state as well as own and ARIA attributes.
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
    if (!snapshot || snapshot.domGeneration !== domGeneration) {
      throw pageError("snapshot_stale", "The page changed after this snapshot was captured.");
    }
    return snapshot;
  }

  function elementKind(element) {
    const tag = element.tagName.toLowerCase();
    const role = element.getAttribute("role") ?? "";
    if (/^h[1-6]$/.test(tag) || role === "heading") return "heading";
    if (tag === "a" || role === "link") return "link";
    if (tag === "button" || role === "button") return "button";
    if (["input", "textarea"].includes(tag)) return "input";
    if (tag === "select") return "select";
    if (tag === "option") return "option";
    if (["img", "canvas", "svg"].includes(tag) || role === "img" || role === "graphics-document") return "image";
    if (["ul", "ol"].includes(tag)) return "list";
    if (tag === "li") return "listitem";
    if (tag === "article" || role === "article") return "article";
    if (tag === "table" || ["table", "grid", "treegrid"].includes(role)) return "table";
    if (tag === "tr" || role === "row") return "row";
    if (["td", "th"].includes(tag) || ["cell", "gridcell", "columnheader", "rowheader"].includes(role)) return "cell";
    if (tag === "dialog" || role === "dialog" || role === "alertdialog") return "dialog";
    if (role === "menu") return "menu";
    if (role === "menuitem") return "menuitem";
    if (role === "tab") return "tab";
    if (role === "tabpanel") return "tabpanel";
    if (["main", "nav", "aside", "header", "footer", "section"].includes(tag)) return "landmark";
    return "other";
  }

  function implicitRole(element) {
    const kind = elementKind(element);
    return kind === "other" ? "" : kind;
  }

  function accessibleName(element, fallback) {
    if (elementKind(element) === "image") return meaningfulImageName(element);
    // datetime/title are metadata, not another rendering of the visible date.
    if (element.tagName === "TIME") return fallback;
    const name = elementAccessibleName(element, fallback);
    if (elementKind(element) !== "link" || normalizedText(fallback)
      || ((element.hasAttribute("aria-label") || element.hasAttribute("aria-labelledby")) && normalizedText(name))) return name;
    // An image link's action belongs to the image's own name/caption. Its
    // destination remains detail, never a replacement for that visible name.
    const images = [...element.querySelectorAll("img, [role=img]")].filter(isVisible);
    if (!images.length) return name;
    const imageNames = images.map(meaningfulImageName).filter(Boolean).join(" ");
    if (imageNames) return imageNames;
    const figure = element.closest("figure");
    const caption = figure?.querySelector("figcaption");
    return caption && isVisible(caption) ? normalizedText(readText(caption)) : name;
  }

  function elementAccessibleName(element, fallback) {
    const labelIds = element.getAttribute("aria-labelledby")?.trim().split(/\s+/).slice(0, 12) ?? [];
    const root = typeof element.getRootNode === "function" ? element.getRootNode() : document;
    const labelled = labelIds.map(id => normalizedText(readText(root.getElementById?.(id)))).filter(Boolean).join(" ");
    if (labelled) return labelled;
    return element.getAttribute("aria-label")
      ?? element.getAttribute("alt")
      ?? element.getAttribute("title")
      ?? (element.labels?.[0] ? readText(element.labels[0]) : undefined)
      ?? fallback;
  }

  // HTML raw-text/inert elements are source, never rendered page prose. In
  // particular, noscript's textContent may be literal tracking-image markup.
  function isPageContentElement(element) {
    return !element.matches("script, style, template, noscript");
  }

  function meaningfulImageName(element) {
    if (isUnpictured(element)) return "";
    const role = element.getAttribute("role");
    if (role === "presentation" || role === "none") return "";
    const rect = boundingRect(element);
    if (rect.width <= 1 && rect.height <= 1) return "";
    if (element.tagName === "IMG" && ((element.naturalWidth === 1 && element.naturalHeight === 1)
      || (element.getAttribute("width") === "1" && element.getAttribute("height") === "1"))) return "";
    // An explicitly empty alt is decorative unless ARIA supplies its name.
    const ariaNamed = element.hasAttribute("aria-label") || element.hasAttribute("aria-labelledby");
    if (!ariaNamed && element.hasAttribute("alt") && !element.getAttribute("alt")) return "";
    // A failed image's browser replacement is not article content. An
    // authored caption is captured independently, including on its link.
    if (element.tagName === "IMG" && element.complete && element.naturalWidth === 0) return "";
    const authored = normalizedText(elementAccessibleName(element, ""));
    if (authored) return authored;
    const figure = element.closest("figure");
    const caption = figure?.querySelector("figcaption");
    const captionName = caption && isVisible(caption) ? bounded(normalizedText(snapshotText(caption)), 500) : "";
    if (captionName) return captionName;
    const nearby = [element.previousElementSibling, element.nextElementSibling]
      .find(sibling => sibling && isVisible(sibling) && !protectedField(sibling) && sibling.matches("figcaption, h1, h2, h3, h4, p, [role=heading]"));
    const nearbyName = nearby ? bounded(normalizedText(snapshotText(nearby)), 500) : "";
    if (nearbyName) return nearbyName;
    return ["canvas", "svg"].includes(element.localName) ? "Unlabelled chart/graphic" : "Unlabelled image";
  }

  function headingBefore(walk, first, admitted) {
    const before = [...walk.passed, ...walk.elements.slice(0, walk.elements.indexOf(first))];
    return before.findLast(element => admitted(element) && isPageContentElement(element) && isVisible(element) && sectionHeading(element)) ?? null;
  }

  function sectionHeading(element) {
    const kind = elementKind(element);
    if (kind === "heading") return normalizedText(accessibleName(element, snapshotText(element)));
    return "";
  }

  function readingStructure(element) {
    const structure = {};
    if (isPreformatted(element)) structure.preformatted = true;
    if (element.tagName === "TIME") structure.time = true;
    if (elementKind(element) === "link") {
      const name = normalizedText(accessibleName(element, snapshotText(element)));
      const heading = element.querySelector("h1,h2,h3,h4,h5,h6,[role=heading]");
      structure.childTextName = name === normalizedText(visibleControlText(element))
        || (!!heading && name === normalizedText(accessibleName(heading, snapshotText(heading))));
      let previous = element.previousSibling, gap = "";
      while (previous && (previous.nodeType === 8 || (previous.nodeType === 3 && !normalizedText(previous.textContent ?? "")))) {
        if (previous.nodeType === 3) gap = previous.textContent + gap;
        previous = previous.previousSibling;
      }
      if (previous?.nodeType === 1 && elementKind(previous) === "link" && safeURL(element)
        && safeURL(previous) === safeURL(element)) {
        structure.adjacentLinkPath = stableElementPath(previous);
        structure.adjacentLinkGap = normalizedText(gap) || (gap ? " " : "");
      }
    }
    const parent = composedParent(element);
    if (parent) for (const [part, owner] of Object.entries(settled(parent, "structure", structureBelow))) structure[part] = stableElementPath(owner);
    if (elementKind(element) === "cell") {
      structure.tableCellPath = stableElementPath(element);
      // Use HTML's bounded positive span domain for both native and ARIA
      // cells. Page-authored fractions, infinities and unsafe integers cannot
      // become host-side counts; absent/invalid spans occupy one cell.
      const span = (value, maximum) => Number.isSafeInteger(value) && value > 0
        ? Math.min(value, maximum) : 1;
      structure.columnSpan = span(element.colSpan ?? Number(element.getAttribute("aria-colspan")), 1000);
      structure.rowSpan = span(element.rowSpan ?? Number(element.getAttribute("aria-rowspan")), 65534);
    }
    if (elementKind(element) === "row") structure.tableRowPath = stableElementPath(element);
    const heading = settled(element, "controlHeading", (current, above) => current === document.body ? null : headingBeside(current) ?? above ?? null);
    if (heading) structure.sectionControlHeadingPath = stableElementPath(heading);
    return structure;
  }

  function structureBelow(element, above = {}) {
    const kind = elementKind(element), starts = {};
    if (isPreformatted(element) || element.tagName === "TIME" || ["button", "tab", "menuitem"].includes(kind)) starts.textOwnerPath = element;
    if (kind === "link" && normalizedText(accessibleName(element, snapshotText(element))) === normalizedText(visibleControlText(element))) starts.contentLinkPath = element;
    if (kind === "cell") starts.tableCellPath = element;
    if (kind === "row") starts.tableRowPath = element;
    return Object.keys(starts).length ? { ...above, ...starts } : above;
  }

  // A sibling action drawn on the heading's line belongs to that heading,
  // rather than a content row. No control-label vocabulary is involved.
  function headingBeside(element) {
    const previous = element.previousElementSibling;
    const headings = previous ? (elementKind(previous) === "heading" ? [previous]
      : [...previous.children].filter(child => elementKind(child) === "heading")) : [];
    if (headings.length !== 1) return null;
    const heading = headings[0], a = boundingRect(heading), b = boundingRect(element);
    if (Math.min(a.bottom, b.bottom) <= Math.max(a.top, b.top)) return null;
    if (!isClickable(element, element.getAttribute("role") ?? implicitRole(element))
      && !element.querySelector("a,button,[role=link],[role=button]")) return null;
    return hasUncontrolledWords(element) ? null : heading;
  }

  function isPreformatted(element) {
    return element.tagName === "PRE" || (element.tagName === "CODE"
      && !["inline", "inline-block", "inline-flex", "contents"].includes(computedStyle(element).display));
  }

  function readingBlock(element) {
    for (let current = element; current; current = composedParent(current)) {
      if (!["inline", "inline-block", "inline-flex", "inline-grid", "contents"].includes(computedStyle(current).display)) return current;
    }
    return element;
  }

  function isRedundantLayoutWrapper(element, kind) {
    if (kind !== "other" || element.getAttribute("role")
      || element.getAttribute("aria-label") || element.getAttribute("aria-labelledby")
      || isEditable(element) || isKeypressable(element, "") || isScrollable(element)
      || element.draggable === true
      || !(element.children?.length > 0)) return false;
    // Direct text mixed with controls is still content, not layout. Avoid a
    // textContent subtraction heuristic that can accidentally erase prose.
    return !Array.from(element.childNodes ?? []).some((node) =>
      node.nodeType === 3 && normalizedText(node.textContent ?? ""));
  }

  function safeValue(element) {
    if (!("value" in element)) return null;
    if (protectedField(element)) return null;
    return bounded(String(element.value ?? ""), 500);
  }

  function linkURL(element) {
    const raw = element.href;
    if (typeof raw !== "string") return null;
    try {
      const parsed = new URL(raw, location.href);
      return parsed.protocol === "http:" || parsed.protocol === "https:" ? parsed.href : null;
    } catch { return null; }
  }

  function safeURL(element) {
    const url = linkURL(element);
    return url && bounded(url, 2_048);
  }

  function isModal(element) {
    if (element.tagName.toLowerCase() === "dialog") {
      try { return element.matches(":modal"); } catch { return false; }
    }
    return ["dialog", "alertdialog"].includes(element.getAttribute("role"))
      && element.getAttribute("aria-modal") === "true";
  }

  function requireModalAdmission(element, modals) {
    if (!modals) {
      const walk = composedElementWalk(document, READ_ELEMENT_LIMIT);
      if (walk.truncated) throw pageError("snapshot_stale", "The page could not be fully checked for a blocking dialog.");
      modals = walk.elements.filter(isModal);
    }
    const visible = modals.filter(isVisible);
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

  function selectEnvelopeSize(selectInfo) {
    return JSON.stringify({ ...selectInfo, options: [] }).length;
  }

  function selectShown(element, offset) {
    return fields.withholds(element) ? { multiple: element.multiple === true, optionCount: 0, optionsTruncated: false, options: [], optionsWithheld: true }
      : selectDescription(element, offset);
  }

  function selectDescription(element, offset = 0, limit = 100) {
    const options = Array.from(element.options ?? []);
    return {
      multiple: element.multiple === true,
      optionCount: options.length,
      optionsTruncated: offset > 0 || offset + limit < options.length,
      options: options.slice(offset, offset + limit).map((option) => {
        const value = String(option.value);
        const group = option.parentElement?.tagName?.toLowerCase() === "optgroup" ? option.parentElement : null;
        return {
          value: value.length <= 1024 ? value : null,
          valueUnavailable: value.length > 1024,
          label: bounded(normalizedText(option.label ?? option.textContent ?? value), 500),
          selected: option.selected === true,
          disabled: option.disabled === true || group?.disabled === true,
          group: group ? bounded(String(group.label ?? ""), 500) : null,
        };
      }),
    };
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

  function readingAnchorKey(element) {
    return contentKey(snapshotText(element) + "\n" + (safeURL(element) ?? ""));
  }

  function readingAnchor(element) {
    if (!elementIdentities.has(element)) elementIdentities.set(element, crypto.randomUUID());
    return { identity: elementIdentities.get(element), key: readingAnchorKey(element) };
  }

  function composedElementWalk(root, maximum = 5_000) {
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

  function composedParent(element) {
    if (element.parentElement) return element.parentElement;
    const root = typeof element.getRootNode === "function" ? element.getRootNode() : null;
    return root?.host ?? null;
  }

  // Web components' closed roots contain rendered content just like open roots.
  function elementShadowRoot(element) {
    return element instanceof HTMLElement ? chrome.dom.openOrClosedShadowRoot(element) : null;
  }

  // Read places come from the nearest heading, never a cell/control's text.
  // Allocation stays stable while the element's semantic place is the
  // same, independent of row numbers and transport folds. Structural paths
  // stay private; a reused element with a new heading gets its new place.
  function readableElementFragment(element, sectionName = "") {
    const slug = value => normalizedText(value).normalize("NFKC")
      .replace(/[^\p{L}\p{N}]+/gu, "-").replace(/^-+|-+$/g, "").slice(0, 96).replace(/-+$/g, "");
    const heading = sectionHeading(element);
    const name = heading || accessibleName(element, snapshotText(element));
    // An id is transport identity unless the page gives it meaning: its
    // semantic name agrees with it, or a page link actually targets it. This
    // uses authored relationships rather than guessing generated-id prefixes.
    const id = element.id || element.getAttribute("name") || "";
    const semanticID = heading && id && (slug(id).toLocaleLowerCase() === slug(name).toLocaleLowerCase()
      || isDocumentLinkTarget(element, id));
    // A unique authored anchor is already its exact document address. It
    // must not gain an ordinal because a wrapper/heading slug used its label
    // first. Generated places below avoid the document's real anchor names.
    const root = element.getRootNode();
    if (semanticID && root.getElementById?.(id) === element) {
      allocatedFragments.add(id);
      elementFragments.set(element, { base: id, fragment: id });
      return id;
    }
    const anchor = semanticID ? id : heading || sectionName || document.title;
    const base = ((semanticID ? anchor : slug(anchor)) || "page")
      .slice(0, 96).replace(/-+$/g, "");
    const retained = elementFragments.get(element);
    if (retained?.base === base) return retained.fragment;
    let ordinal = (fragmentCounts.get(base) ?? 0) + 1;
    let fragment = ordinal === 1 ? base : `${base}-${ordinal}`;
    while (allocatedFragments.has(fragment) || (root.getElementById?.(fragment) && root.getElementById(fragment) !== element)) {
      ordinal++; fragment = `${base}-${ordinal}`;
    }
    fragmentCounts.set(base, ordinal);
    allocatedFragments.add(fragment);
    elementFragments.set(element, { base, fragment });
    return fragment;
  }

  function isDocumentLinkTarget(element, id) {
    const root = element.getRootNode();
    if (!documentLinkTargets.has(root)) {
      const targets = new Set(), current = new URL(location.href);
      for (const link of root.querySelectorAll?.("a[href]") ?? []) {
        try {
          const target = new URL(link.getAttribute("href"), location.href);
          if (target.origin === current.origin && target.pathname === current.pathname && target.search === current.search
            && target.hash) targets.add(decodeURIComponent(target.hash.slice(1)));
        } catch { /* Invalid links cannot establish an authored reading place. */ }
      }
      documentLinkTargets.set(root, targets);
    }
    return documentLinkTargets.get(root).has(id);
  }

  function frameName() {
    try {
      return document.title || window.name || document.documentElement?.getAttribute("aria-label") || "";
    } catch {
      return document.title || "";
    }
  }

  function sendPageError(sendResponse, error) {
    sendResponse({
      ok: false,
      error: {
        code: error.code ?? "page_action_failed",
        message: error.message ?? "The page action failed.",
      },
    });
  }

  function stopRun(run, reason) {
    run.stopReason = reason;
    run.wake?.();
  }

  function nextTask() {
    return new Promise((resolve) => {
      const channel = new MessageChannel();
      channel.port1.onmessage = () => { channel.port1.close(); resolve(); };
      channel.port2.postMessage(null);
    });
  }

  function isScrollable(element) {
    const style = computedStyle(element);
    return /(auto|scroll)/.test(`${style.overflow} ${style.overflowX} ${style.overflowY}`)
      && (element.scrollHeight > element.clientHeight || element.scrollWidth > element.clientWidth);
  }

  function headingLevel(element) {
    const tag = element.tagName.toLowerCase();
    if (/^h[1-6]$/.test(tag)) return Number(tag[1]);
    const value = Number(element.getAttribute("aria-level"));
    return Number.isInteger(value) && value >= 1 && value <= 9 ? value : null;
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

  function normalizedText(value) { return String(value).replace(/\s+/g, " ").trim(); }
  function bounded(value, maximum) { return String(value).slice(0, maximum); }
  function finite(value) { return Number.isFinite(Number(value)) ? Number(value) : 0; }
  function pageError(code, message) { return Object.assign(new Error(message), { code }); }
})();
