import { pageActionResult } from "./page-evidence.js";
import { tabStripLockError } from "./protocol.js";
import { ProtocolError } from "./protocol-error.js";
import { activeNavigations, activePageActions, cancelledRequests, registerWait, cancelTabWaits, readyPageFrames, pageReadinessObservers, pageLoads, workspace, requireActiveRequest, recordNativeError } from "./background.js";
import { readTopDocumentReadiness, readDocumentContentType, invalidateTabSnapshots } from "./background+snapshots.js";
import { keepRendering, stepTabHistory } from "./background+debugger.js";
import { drainSiteChanges } from "./background+page-changes.js";
// Blueprint: | `background+navigation.js` | Owned-tab navigation, arrival, readable content and cancellation |

const MAX_DOCUMENT_REPLACEMENTS = 8;

export async function navigateOwnedTab(payload, actionId) {
  const timingOrigin = pageLoads.now();
  let ownedTab;
  let made = false;
  let navigationDispatched = false;
  if (payload.tabId !== undefined) {
    ownedTab = await workspace.requireForPageAction(payload);
  }
  if (!ownedTab) {
    if (payload.url === "back" || payload.url === "forward") {
      throw new ProtocolError("tab_not_owned", "Back and forward require one of your NativeAgent tabs.");
    }
    ownedTab = await workspace.createTab(() => requireActiveRequest(actionId));
    made = true;
    payload = { ...payload, tabId: ownedTab.tabId, expectedUserSequence: ownedTab.userSequence };
  }
  await keepRendering(ownedTab, actionId);
  if (cancelledRequests.has(actionId)) await closeUnanswered();
  requireActiveRequest(actionId);
  invalidateTabSnapshots(ownedTab.tabId, true);
  activePageActions.set(actionId, ownedTab.tabId);
  cancelTabWaits(ownedTab.tabId, new ProtocolError("navigation_superseded", "A newer navigation superseded the pending observation."));
  const navigation = {};
  activeNavigations.set(ownedTab.tabId, navigation);
  const startedAt = new Date().toISOString();
  const timings = { startedAtMs: timingOrigin, dispatchedMs: null, committedMs: null,
    contentPresentMs: null, documentLoadedMs: null, readReturnedMs: null };
  let topDocument;
  let cleanupError;
  async function closeUnanswered() {
    if (!made || (navigationDispatched && !payload.forRead)) return;
    await workspace.closeTab({ tabId: ownedTab.tabId, expectedUserSequence: ownedTab.userSequence }, () => {})
      .catch(error => recordNativeError(error.message ?? String(error)));
  }
  async function requireCurrentNavigation() {
    await workspace.requireForPageAction(payload);
    requireActiveRequest(actionId);
    if (activeNavigations.get(ownedTab.tabId) !== navigation) {
      throw new ProtocolError("navigation_superseded", "A newer navigation or user takeover superseded this request.");
    }
  }
  try {
    // Chrome owns tab history, including documents such as PDFs that cannot
    // host a page agent. Step to the exact neighbouring entry through the
    // debugger: tabs.goBack skips entries added without user activation (the agent's
    // link clicks), so it would land one page too far. Attach failure refuses
    // the exact operation; no different history implementation runs.
    const history = payload.url === "back" || payload.url === "forward"
      ? (id) => stepTabHistory(id, payload.url, requireCurrentNavigation, () => {
        navigationDispatched = true; timings.dispatchedMs = pageLoads.now() - timingOrigin;
      }) : null;
    await requireCurrentNavigation();
    topDocument = watchTopDocument(ownedTab.tabId, { requiresSite: payload.search !== undefined || /^https?:/.test(payload.url), timings });
    let updated;
    if (history) {
      const settlement = await history(ownedTab.tabId);
      cleanupError = settlement.cleanupError;
      updated = await chrome.tabs.get(ownedTab.tabId);
    } else {
      navigationDispatched = true;
      timings.dispatchedMs = pageLoads.now() - timingOrigin;
      if (payload.search !== undefined) {
        await chrome.search.query({ tabId: ownedTab.tabId, text: payload.search });
        updated = await chrome.tabs.get(ownedTab.tabId);
      } else updated = await chrome.tabs.update(ownedTab.tabId, { url: payload.url });
    }
    await requireCurrentNavigation();
    if (updated?.active === true) {
      await workspace.yieldForTab(ownedTab.tabId, "tab_activated_during_navigation");
      throw new ProtocolError("focus_invariant_failed", "Navigation unexpectedly activated the NativeAgent tab.");
    }
    let missing, arrival, arrivedDocumentId, tab, frame;
    do {
      missing = null;
      arrival = await waitForTabArrival(ownedTab.tabId, requireCurrentNavigation, actionId, topDocument).catch(error => {
        if (error.code !== "page_reader_blocked" || !topDocument.committedDocumentId) throw error;
        missing = error.message;
        return { by: error.code };
      });
      arrivedDocumentId = topDocument.committedDocumentId;
      tab = await chrome.tabs.get(ownedTab.tabId);
      frame = arrivedDocumentId ? await chrome.webNavigation.getFrame({ tabId: ownedTab.tabId, frameId: 0 }) : null;
      await requireCurrentNavigation();
    } while (!topDocument.replaced && topDocument.committedDocumentId !== arrivedDocumentId);
    if (tab.active === true) {
      await workspace.yieldForTab(ownedTab.tabId, "tab_activated_during_navigation");
      throw new ProtocolError("focus_invariant_failed", "The tab became active before navigation could be confirmed.");
    }
    if (topDocument.replaced || (topDocument.committedDocumentId && frame?.documentId !== topDocument.committedDocumentId)) {
      throw new ProtocolError("page_changed", "The document was replaced before navigation could be confirmed.");
    }
    const loaded = tab.status === "complete" && tab.url === topDocument.completedUrl;
    const arrived = frame?.documentId && frame.documentId === topDocument.committedDocumentId && frame.url === tab.url
      && (missing || arrival.by === "non_dom_committed" || arrival.by === "document_loaded" || pageLoads.arrival(ownedTab.tabId, frame.documentId, frame.url)?.by);
    if (tab.id !== ownedTab.tabId || pageLoads.leaving(tab) || typeof tab.url !== "string" || (!loaded && !arrived)) {
      throw new ProtocolError("navigation_changed", "The exact tab no longer has an observed ready document.");
    }
    const result = pageActionResult({
      actionId, action: "navigate", ownedTab, payload, startedAt,
      outcome: "succeeded", verification: loaded ? "verified" : "not_verified",
      detail: {
        tabId: ownedTab.tabId, requestedUrl: payload.url,
        arrival: arrival.by, ...(missing ? { missing } : {}),
        ...(topDocument.committedDocumentId ? { documentId: topDocument.committedDocumentId } : {}),
        ...(cleanupError ? { cleanupError } : {}),
        url: tab.url, title: tab.title ?? "", status: tab.status, verified: loaded,
        ...(loaded || missing ? {} : { loading: "The document is ready; Chrome is still loading resources." }),
      },
    });
    result.receipt.timings = timings;
    return result;
  } catch (error) {
    if (cancelledRequests.has(actionId)) await closeUnanswered();
    const locked = tabStripLockError(error);
    if (locked || error.code === "tab_strip_locked") throw locked ?? error;
    const outcome = navigationDispatched ? "outcome_unknown" : "refused";
    const result = pageActionResult({
      actionId, action: "navigate", ownedTab, payload, startedAt,
      outcome, verification: outcome === "outcome_unknown" ? "outcome_unknown" : "not_verified",
      detail: {
        tabId: ownedTab.tabId, requestedUrl: payload.url,
        status: navigationDispatched ? outcome : "not_performed", verified: false,
        error: { code: error.code ?? "navigation_reply_lost", message: error.message ?? "Chrome navigation could not be confirmed." },
        ...((cleanupError ?? error.details?.cleanupError) ? { cleanupError: cleanupError ?? error.details.cleanupError } : {}),
      },
    });
    result.receipt.timings = timings;
    return result;
  } finally {
    topDocument?.stop();
    if (activeNavigations.get(ownedTab.tabId) === navigation) activeNavigations.delete(ownedTab.tabId);
    void drainSiteChanges(ownedTab.tabId);
  }
}

function watchTopDocument(tabId, { requiresSite, timings }) {
  const previous = pageLoads.documents.get(tabId);
  const stopped = previous?.stopped;
  let replacements = 0;
  const watch = { completedUrl: null, committedDocumentId: null, error: null, replaced: false };
  const admits = url => {
    if (!requiresSite) return Boolean(url);
    if (typeof url !== "string" || !/^https?:/.test(url)) return false;
    return Boolean(new URL(url).host);
  };
  const observed = () => {
    const state = pageLoads.documents.get(tabId);
    if (!state) return;
    if (state.stopped && state.stopped !== stopped) watch.error = state.stopped.error;
    if (state === previous || state.pending) return;
    if (state.error) watch.error = state.error;
    if (!state.documentId || !state.transitionQualifiers) return;
    if (watch.committedDocumentId && watch.committedDocumentId !== state.documentId) {
      const redirect = state.transitionQualifiers.some(q => q === "client_redirect" || q === "server_redirect");
      if (!redirect || !admits(state.url) || ++replacements > MAX_DOCUMENT_REPLACEMENTS) { watch.replaced = true; return; }
      watch.completedUrl = null;
      timings.committedMs = timings.contentPresentMs = timings.documentLoadedMs = null;
    }
    if (!admits(state.url)) return;
    watch.committedDocumentId = state.documentId;
    for (const [field, at] of [["committedMs", state.committedAt],
      ["contentPresentMs", state.contentAt], ["documentLoadedMs", state.loadedAt]]) {
      if (at !== null && at >= timings.startedAtMs && timings[field] === null) timings[field] = at - timings.startedAtMs;
    }
  };
  const observers = pageReadinessObservers.get(tabId) ?? new Set();
  pageReadinessObservers.set(tabId, observers);
  observers.add(observed);
  const updated = (id, change, tab) => {
    if (id !== tabId) return;
    if (change.status === "loading") watch.completedUrl = null;
    if ((change.status === "complete" || change.url) && tab.status === "complete" && !pageLoads.leaving(tab) && admits(tab.url)) {
      watch.completedUrl = tab.url;
    }
  };
  chrome.tabs.onUpdated.addListener(updated);
  watch.stop = () => {
    chrome.tabs.onUpdated.removeListener(updated);
    observers.delete(observed);
    if (!observers.size && pageReadinessObservers.get(tabId) === observers) pageReadinessObservers.delete(tabId);
  };
  return watch;
}

export function readIdentityMatches(expected, current) {
  return (!expected.expectedDocumentId || expected.expectedDocumentId === current.documentId)
    && (!expected.expectedURL || expected.expectedURL === current.url);
}

function watchTab(tabId, actionId, requireCurrent, inspect, listen) {
  return new Promise((resolve, reject) => {
    let ended = false, observing = false, pending = false;
    const release = registerWait(actionId, error => finish(error), tabId);
    const observers = pageReadinessObservers.get(tabId) ?? new Set();
    const stopListening = listen?.(observe, result => finish(null, result));
    function finish(error, result) {
      if (ended) return;
      ended = true;
      stopListening?.();
      chrome.tabs.onUpdated.removeListener(updated);
      observers.delete(observe);
      if (!observers.size && pageReadinessObservers.get(tabId) === observers) pageReadinessObservers.delete(tabId);
      release();
      if (error) reject(error); else resolve(result);
    }
    async function observe() {
      if (ended) return;
      if (observing) { pending = true; return; }
      observing = true;
      try {
        do {
          pending = false;
          const owned = await requireCurrent();
          requireActiveRequest(actionId);
          if (ended) return;
          const tab = await chrome.tabs.get(tabId);
          if (ended) return;
          if (tab.id !== tabId) throw new ProtocolError("tab_identity_changed", "Chrome returned a different tab identity.");
          if (tab.discarded) throw new ProtocolError("page_changed", "Chrome discarded the document.");
          const result = await inspect(tab, () => ended, observe, owned);
          if (result) finish(null, result);
        } while (pending && !ended);
      } catch (error) { finish(error); }
      finally { observing = false; }
    }
    function updated(id, change) {
      if (id === tabId && (change.status || change.url || "discarded" in change || "pendingUrl" in change)) void observe();
    }
    pageReadinessObservers.set(tabId, observers);
    observers.add(observe);
    chrome.tabs.onUpdated.addListener(updated);
    void observe();
  });
}

export function waitForDestination(payload, actionId, journey) {
  let observed;
  return watchTab(payload.tabId, actionId, () => workspace.requireForPageAction(payload), (tab, _ended, _observe, owned) => {
    const state = pageLoads.documents.get(tab.id);
    if (!observed || observed.route !== state) {
      if (journey.changes++ > MAX_DOCUMENT_REPLACEMENTS) throw new ProtocolError("page_changed", "The page kept replacing itself before I could read it.");
      observed = { route: state };
    }
    if (pageLoads.leaving(tab)) return;
    return { ...owned, url: tab.url ?? "", title: tab.title ?? "" };
  });
}

export function waitForReadablePage(tabId, timeoutMs, requireCurrent, actionId, { settleMs, scope, expectedDocumentId, expectedURL }) {
  const quietMs = Math.max(0, settleMs);
  let stamp = null, stableSince = 0, documentId = null, quietTimer = null;
  let reason = "The current document's readable content has not arrived.";
  const result = matched => ({ matched, reason, quietMs, documentId });
  return watchTab(tabId, actionId, requireCurrent, async (tab, ended, observe) => {
    if (pageLoads.leaving(tab)) {
      stamp = null;
      reason = "Chrome still has a pending URL.";
      return;
    }
    if (expectedURL && !readIdentityMatches({ expectedURL }, tab)) {
      stamp = null; reason = "The navigation has not reached its readable document yet."; return;
    }
    let current;
    if (/^https?:/.test(tab.url ?? "")) {
      try { current = await readTopDocumentReadiness(tabId, actionId, scope, { expectedDocumentId, expectedURL }); }
      catch (error) {
        if (!["page_agent_loading", "page_changed", "page_agent_unavailable"].includes(error.code)) throw error;
        stamp = null; reason = error.message;
        if (error.code === "page_changed" && expectedDocumentId) throw error;
        return;
      }
    }
    if (ended()) return;
    if (current?.document.kind === "dom" && current.document.busy) {
      stamp = null; reason = current.document.busyReason; return;
    }
    const rendered = current?.document.kind === "dom";
    documentId = current?.documentId ?? null;
    if (!rendered && tab.status !== "complete") { stamp = null; reason = "Chrome has not completed loading the non-DOM page."; return; }
    if (rendered && typeof current.document.contentStamp !== "string") {
      throw new ProtocolError("page_document_unavailable", "The page reader supplied no readable-content identity.");
    }
    const nextStamp = JSON.stringify([current?.documentId ?? tab.url, current?.document.contentStamp ?? "non-DOM"]);
    if (nextStamp !== stamp) { stamp = nextStamp; stableSince = performance.now(); }
    const remaining = quietMs - (performance.now() - stableSince);
    if (remaining <= 0) {
      reason = rendered ? `Readable rendered content was stable for ${quietMs} ms${tab.status === "complete" ? "." : "; Chrome still reports the tab loading."}`
        : "Chrome completed loading the non-DOM page.";
      return result(true);
    }
    reason = `Readable content has not yet stayed stable for ${quietMs} ms.`;
    clearTimeout(quietTimer);
    quietTimer = setTimeout(() => { quietTimer = null; void observe(); }, remaining);
  }, (observe, finish) => {
    function changed(message, sender) {
      if (sender.tab?.id === tabId && sender.frameId === 0 && quietTimer === null
        && ["nativeagent.page.changed", "nativeagent.page.ready", "nativeagent.page.mutated"].includes(message?.type)) void observe();
    }
    chrome.runtime.onMessage.addListener(changed);
    const deadline = setTimeout(() => finish(result(false)), timeoutMs);
    return () => {
      clearTimeout(deadline); clearTimeout(quietTimer);
      chrome.runtime.onMessage.removeListener(changed);
    };
  });
}

export function waitForTabArrival(tabId, requireCurrent, actionId, navigationWatch, readerDocumentId) {
  let checkedMime;
  return watchTab(tabId, actionId, requireCurrent, async (tab, ended) => {
    if (navigationWatch?.replaced) throw new ProtocolError("page_changed", "The navigation document was replaced.");
    const error = navigationWatch ? navigationWatch.error : pageLoads.documents.get(tabId)?.error;
    if (error) throw new ProtocolError("navigation_failed", error);
    if (navigationWatch && pageLoads.leaving(tab)) return;
    const complete = navigationWatch && tab.status === "complete" && navigationWatch.completedUrl === tab.url;
    if (navigationWatch && !navigationWatch.committedDocumentId && !complete) return;
    if (complete && !/^https?:/.test(tab.url ?? "")) return { by: "non_dom_complete" };
    const frame = await chrome.webNavigation.getFrame({ tabId, frameId: 0 });
    if (ended()) return;
    const expected = readerDocumentId ?? navigationWatch.committedDocumentId;
    if (!frame?.documentId || (expected && frame.documentId !== expected)) {
      throw new ProtocolError("page_changed", "The document disappeared before it answered.");
    }
    if (complete) navigationWatch.committedDocumentId ??= frame.documentId;
    const ready = readyPageFrames.get(tabId)?.get(0)?.documentId === frame.documentId;
    const blocked = ready ? null : pageLoads.blocker(tabId, frame.documentId);
    if (blocked) throw new ProtocolError("page_reader_blocked", blocked);
    if (readerDocumentId) {
      if (ready) return { by: "reader_ready" };
      return;
    }
    if (frame.url !== tab.url) return;
    const arrival = pageLoads.arrival(tabId, frame.documentId, frame.url);
    if (arrival?.error) throw new ProtocolError("navigation_failed", arrival.error);
    if (arrival?.by) return arrival;
    if (complete && !pageLoads.documents.get(tabId)?.sameDocument) return { by: "document_loaded" };
    if (checkedMime !== frame.documentId && /^https?:/.test(frame.url)) {
      checkedMime = frame.documentId;
      let mime;
      try { mime = await readDocumentContentType(tabId, frame.documentId); }
      catch (error) {
        if (error.code === "page_changed" && navigationWatch.committedDocumentId !== frame.documentId) return;
        throw error;
      }
      if (navigationWatch.committedDocumentId !== frame.documentId) return;
      if (mime === "application/pdf" || mime.startsWith("image/")) return { by: "non_dom_committed" };
    }
  });
}
