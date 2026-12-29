// Blueprint: | `page-agent.js` | One reader per document, arrival, embedding, observation and routed operations |

(() => {
  const existing = globalThis.__nativeAgentPageAgent;
  if (existing?.isActive?.()) return;
  existing?.();
  const fields = globalThis.__nativeAgentFields();
  const activeRuns = new Set();
  const cancelledActions = new Set();
  const embeddingPorts = new Map();
  let disposed = false;
  let domGeneration = 0;
  const CHANGE_DEBOUNCE_MS = 250;
  let observedTab = null;
  let changeTimer = null;
  let contentPresentAt = null;
  let routeContentRoots = null;
  let occurrence = crypto.getRandomValues(new Uint32Array(4)).join("-");
  const inputBindings = [];
  // Observe shadow roots entered by the walker as well as the document.
  // A MutationObserver retains every root it observes strongly.
  const observedShadowRoots = new Set();

  const page = { composedParent, elementShadowRoot, normalizedText, bounded, finite, pageError, nextTask, contentKey,
    generation: () => domGeneration, activeRuns, cancelledActions, elementLimit: 20_000, readLimit: 50_000 };
  const survey = globalThis.__nativeAgentSurvey({
    ...page, isPageContentElement: element => page.isPageContentElement(element), isClickable: (...args) => page.isClickable(...args),
    implicitRole: element => page.implicitRole(element), snapshotText: (...args) => page.snapshotText(...args),
  }, fields);
  Object.assign(page, survey);
  Object.assign(page, globalThis.__nativeAgentText(page));
  const targets = globalThis.__nativeAgentTargets(page, fields);
  Object.assign(page, targets);
  const order = globalThis.__nativeAgentOrder(page, survey);
  const { walkNow, contentRegions } = order;
  const { reading, settled, isVisible, isPageContentElement, insideNavigation, inPageChrome, isReadinessControlText,
    isHeadingText, overlayOf, protectedField, inlineText, form } = page;
  const input = globalThis.__nativeAgentInput(page, fields, form);
  const waits = globalThis.__nativeAgentWaits(page, survey);
  const scroll = globalThis.__nativeAgentScroll(page, order);
  const controlMedia = globalThis.__nativeAgentMedia(page);
  const { access } = globalThis.__nativeAgentAccess(page);
  const readFrame = globalThis.__nativeAgentSnapshot(page, order, {
    access, waits, scroll, requireReading, documentKind, contentArrival, readinessOf, pageReadiness,
    observeShadowRoots, pruneObservedShadowRoots, roots: () => [document, ...observedShadowRoots],
    embedding: id => embeddingOverlay(id && [...embeddingPorts.values()].find(value => value.frameReadId === id)),
  });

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
      targets.clear();
      scroll.clear();
      for (const run of activeRuns) stopRun(run, "user_takeover");
      notifyHost({ type: "nativeagent.user-touch", kind: touch });
    };
    inputBindings.push([kind, listener]);
    window.addEventListener(kind, listener, { capture: true, passive: true });
  }

  const MUTATION_SCOPE = { subtree: true, childList: true, attributes: true, characterData: true };

  const domObserver = new MutationObserver(records => pageMutated(records));
  function pageMutated(records) {
    if (routeContentRoots) for (const record of records) {
      const nodes = record.type === "characterData" ? [record.target] : record.addedNodes;
      for (const node of nodes) routeContentRoots.add(node);
    }
    queuePageChange();
    domGeneration += 1;
    targets.noteMovement(notifyHost);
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
        case "nativeagent.page.embedding.check":
          result = reading(() => targets.checkEmbedding(message.captureId));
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
          result = input.dragNode(message);
          break;
        case "nativeagent.page.wait":
          result = message.text === undefined ? waits.waitForNodeState(message) : waits.waitForText(message);
          break;
        case "nativeagent.page.scroll":
          result = scroll.scrollPage(message);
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
    targets.clear();
    form.release();
    scroll.clear();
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

    if (content.some(element => element.matches("progress, [role=progressbar]"))) {
      return { busy: true, loading: true, busyReason: `The ${scope} shows its own loading indicator; the page is still filling in.` };
    }
    const readable = content.filter(element => isPageContentElement(element) && !protectedField(element));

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

  function composedParent(element) {
    if (element.parentElement) return element.parentElement;
    const root = typeof element.getRootNode === "function" ? element.getRootNode() : null;
    return root?.host ?? null;
  }

  function elementShadowRoot(element) {
    return element instanceof HTMLElement ? chrome.dom.openOrClosedShadowRoot(element) : null;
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

  function normalizedText(value) { return String(value).replace(/\s+/g, " ").trim(); }
  function bounded(value, maximum) { return String(value).slice(0, maximum); }
  function finite(value) { return Number.isFinite(Number(value)) ? Number(value) : 0; }
  function pageError(code, message) { return Object.assign(new Error(message), { code }); }
})();
