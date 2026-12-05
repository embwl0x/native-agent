import { pageActionResult } from "./page-evidence.js";
import { tabStripLockError } from "./protocol.js";
import { ProtocolError } from "./protocol-error.js";
import { activeNavigations, activePageActions, cancelledRequests, activeTabWaits, activeRequestWaits, readyPageFrames, pageReadinessObservers, pageLoads, workspace, requireActiveRequest } from "./background.js";
import { readTopDocumentEvidence, readDocumentContentType, invalidateTabSnapshots } from "./background+snapshots.js";
import { keepRendering, stepTabHistory } from "./background+debugger.js";
import { drainSiteChanges } from "./background+page-changes.js";
// Blueprint: | `background+navigation.js` | Owned-tab navigation, arrival, readable content and cancellation |

export async function navigateOwnedTab(payload, actionId) {
  const timingOrigin = pageLoads.now();
  let ownedTab;
  if (payload.tabId !== undefined) {
    ownedTab = await workspace.requireForPageAction(payload);
  }
  if (!ownedTab) {
    if (payload.url === "back" || payload.url === "forward") {
      throw new ProtocolError("tab_not_owned", "Back and forward require one of your NativeAgent tabs.");
    }
    ownedTab = await workspace.createTab(() => requireActiveRequest(actionId));
    payload = { ...payload, tabId: ownedTab.tabId, expectedUserSequence: ownedTab.userSequence };
  }
  await keepRendering(ownedTab, actionId);
  invalidateTabSnapshots(ownedTab.tabId, true);
  activePageActions.set(actionId, ownedTab.tabId);
  cancelTabWaits(ownedTab.tabId, new ProtocolError("navigation_superseded", "A newer navigation superseded the pending observation."));
  const navigation = {};
  activeNavigations.set(ownedTab.tabId, navigation);
  const startedAt = new Date().toISOString();
  const timings = { startedAtMs: timingOrigin, dispatchedMs: null, committedMs: null,
    contentPresentMs: null, documentLoadedMs: null, readReturnedMs: null };
  let topDocument;
  let navigationDispatched = false;
  let cleanupError;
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
    // Watch before dispatch, so a fast commit is not missed.
    topDocument = watchTopDocument(ownedTab.tabId, { requiresSite: /^https?:/.test(payload.url), timings });
    let updated;
    if (history) {
      const settlement = await history(ownedTab.tabId);
      cleanupError = settlement.cleanupError;
      updated = await chrome.tabs.get(ownedTab.tabId);
    } else {
      navigationDispatched = true;
      timings.dispatchedMs = pageLoads.now() - timingOrigin;
      updated = await chrome.tabs.update(ownedTab.tabId, { url: payload.url });
    }
    await requireCurrentNavigation();
    if (updated?.active === true) {
      await workspace.yieldForTab(ownedTab.tabId, "tab_activated_during_navigation");
      throw new ProtocolError("focus_invariant_failed", "Navigation unexpectedly activated the NativeAgent tab.");
    }
    const arrival = await waitForTabArrival(ownedTab.tabId, requireCurrentNavigation, actionId, topDocument);
    const tab = await chrome.tabs.get(ownedTab.tabId);
    const frame = topDocument.committedDocumentId
      ? await chrome.webNavigation.getFrame({ tabId: ownedTab.tabId, frameId: 0 }) : null;
    await requireCurrentNavigation();
    if (tab.active === true) {
      await workspace.yieldForTab(ownedTab.tabId, "tab_activated_during_navigation");
      throw new ProtocolError("focus_invariant_failed", "The tab became active before navigation could be confirmed.");
    }
    const loaded = tab.status === "complete" && tab.url === topDocument.completedUrl;
    const arrived = frame?.documentId && frame.documentId === topDocument.committedDocumentId && frame.url === tab.url
      && (arrival.by === "non_dom_committed" || pageLoads.arrival(ownedTab.tabId, frame.documentId, frame.url));
    if (tab.id !== ownedTab.tabId || tab.pendingUrl || typeof tab.url !== "string" || (!loaded && !arrived)) {
      throw new ProtocolError("navigation_changed", "The exact tab no longer has an observed ready document.");
    }
    const result = pageActionResult({
      actionId, action: "navigate", ownedTab, payload, startedAt,
      outcome: "succeeded", verification: loaded ? "verified" : "not_verified",
      detail: {
        tabId: ownedTab.tabId, requestedUrl: payload.url,
        arrival: arrival.by,
        ...(topDocument.committedDocumentId ? { documentId: topDocument.committedDocumentId } : {}),
        ...(cleanupError ? { cleanupError } : {}),
        url: tab.url, title: tab.title ?? "", status: tab.status, verified: loaded,
        ...(loaded ? {} : { loading: "The document is ready; Chrome is still loading resources." }),
      },
    });
    result.receipt.timings = timings;
    return result;
  } catch (error) {
    // After dispatch, lost ownership or observation cannot prove navigation
    // did not happen. A cancellation before dispatch remains an honest refusal.
    const locked = tabStripLockError(error);
    if (locked || error.code === "tab_strip_locked") throw locked ?? error;
    const result = pageActionResult({
      actionId, action: "navigate", ownedTab, payload, startedAt,
      outcome: navigationDispatched ? "outcome_unknown" : "refused",
      verification: navigationDispatched ? "outcome_unknown" : "not_verified",
      detail: {
        tabId: ownedTab.tabId, requestedUrl: payload.url,
        status: navigationDispatched ? "outcome_unknown" : "not_performed", verified: false,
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

// Arm both observations before dispatch. A commit identifies the arrival;
// tab completion works even for Chrome pages without webNavigation/DOM access.
function watchTopDocument(tabId, { requiresSite, timings }) {
  const previous = pageLoads.documents.get(tabId);
  const watch = { completedUrl: null,
    get committedDocumentId() {
      const state = pageLoads.documents.get(tabId);
      return state && state !== previous && state.committedAt !== null && admits(state.url) ? state.documentId : null;
    },
    get error() {
      const state = pageLoads.documents.get(tabId);
      return state && state !== previous ? state.error : null;
    } };
  const admits = url => {
    if (!requiresSite) return true;
    if (typeof url !== "string" || !/^https?:/.test(url)) return false;
    return Boolean(new URL(url).host);
  };
  const observed = () => {
    const state = pageLoads.documents.get(tabId);
    if (!state || state === previous || !admits(state.url)) return;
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
    // A same-document fragment change can update the URL without a load.
    if ((change.status === "complete" || change.url) && tab.status === "complete" && !tab.pendingUrl && admits(tab.url)) {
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
  if (expected.expectedURL) {
    // Follow the current owned document, including cross-site redirects. The
    // arrival URL excludes a fresh HTTP(S) tab's hostless blank document; it
    // does not freeze the site or document after navigation returned.
    if (typeof current.url !== "string" || !current.url) return false;
    const site = new URL(expected.expectedURL);
    let observed;
    try { observed = new URL(current.url); } catch { return false; }
    if (/^https?:$/.test(site.protocol)) return /^https?:$/.test(observed.protocol) && Boolean(observed.host);
    if (observed.href !== site.href) return false;
  }
  return true;
}

export function waitForReadablePage(tabId, timeoutMs, requireCurrent, actionId, { settleMs, scope, expectedDocumentId, expectedURL }) {
  return new Promise((resolve, reject) => {
    const quietMs = Math.max(0, settleMs);
    let ended = false, observing = false, pending = false, quietTimer = null;
    let stamp = null, stableSince = 0, documentId = null;
    let reason = "The current document's readable content has not arrived.";
    const waits = activeTabWaits.get(tabId) ?? new Set();
    activeTabWaits.set(tabId, waits);
    const readyObservers = pageReadinessObservers.get(tabId) ?? new Set();
    pageReadinessObservers.set(tabId, readyObservers);
    const cancel = error => finish(error);
    function finish(error, matched = false) {
      if (ended) return;
      ended = true;
      clearTimeout(deadline); clearTimeout(quietTimer);
      chrome.tabs.onUpdated.removeListener(updated);
      chrome.runtime.onMessage.removeListener(changed);
      readyObservers.delete(observe);
      if (!readyObservers.size && pageReadinessObservers.get(tabId) === readyObservers) pageReadinessObservers.delete(tabId);
      waits.delete(cancel);
      if (!waits.size && activeTabWaits.get(tabId) === waits) activeTabWaits.delete(tabId);
      if (activeRequestWaits.get(actionId) === cancel) activeRequestWaits.delete(actionId);
      if (error) reject(error); else resolve({ matched, reason, quietMs, documentId });
    }
    const deadline = setTimeout(() => finish(null), timeoutMs);
    async function observe() {
      if (ended) return;
      if (observing) { pending = true; return; }
      observing = true;
      try {
        do {
          pending = false;
          await requireCurrent();
          requireActiveRequest(actionId);
          if (ended) return;
          const tab = await chrome.tabs.get(tabId);
          if (ended) return;
          if (tab.id !== tabId) throw new ProtocolError("tab_identity_changed", "Chrome returned a different tab identity.");
          if (tab.pendingUrl) { stamp = null; reason = "Chrome still has a pending URL."; continue; }
          if (expectedURL && !readIdentityMatches({ expectedURL }, tab)) {
            stamp = null; reason = "The navigation has not reached its readable document yet."; continue;
          }
          let current;
          if (/^https?:/.test(tab.url ?? "")) {
            try { current = await readTopDocumentEvidence(tabId, actionId, scope, { expectedDocumentId, expectedURL }); }
            catch (error) {
              if (!["page_agent_loading", "page_changed", "page_agent_unavailable"].includes(error.code)) throw error;
              stamp = null; reason = error.message;
              if (error.code === "page_changed") pending = true;
              continue;
            }
          }
          if (ended) return;
          if (current?.document.kind === "dom" && current.document.busy) {
            stamp = null; reason = current.document.busyReason; continue;
          }
          const rendered = current?.document.kind === "dom";
          documentId = current?.documentId ?? null;
          if (!rendered && tab.status !== "complete") { stamp = null; reason = "Chrome has not completed loading the non-DOM page."; continue; }
          if (rendered && typeof current.document.contentStamp !== "string") {
            throw new ProtocolError("page_document_unavailable", "The page reader supplied no readable-content identity.");
          }
          const nextStamp = JSON.stringify([current?.documentId ?? tab.url, current?.document.contentStamp ?? "non-DOM"]);
          if (nextStamp !== stamp) { stamp = nextStamp; stableSince = performance.now(); }
          const remaining = quietMs - (performance.now() - stableSince);
          if (remaining <= 0) {
            reason = rendered ? `Readable rendered content was stable for ${quietMs} ms${tab.status === "complete" ? "." : "; Chrome still reports the tab loading."}`
              : "Chrome completed loading the non-DOM page.";
            finish(null, true); return;
          }
          reason = `Readable content has not yet stayed stable for ${quietMs} ms.`;
          clearTimeout(quietTimer);
          quietTimer = setTimeout(() => { quietTimer = null; void observe(); }, remaining);
        } while (pending && !ended);
      } catch (error) { finish(error); }
      finally { observing = false; }
    }
    function updated(id, change) {
      if (id === tabId && (change.status || change.url)) void observe();
    }
    function changed(message, sender) {
      if (sender.tab?.id !== tabId || sender.frameId !== 0
        || !["nativeagent.page.changed", "nativeagent.page.ready", "nativeagent.page.mutated"].includes(message?.type)) return;
      // Sample at the quiet boundary, rather than restarting on ad churn.
      if (quietTimer === null) void observe();
    }
    waits.add(cancel);
    chrome.tabs.onUpdated.addListener(updated);
    chrome.runtime.onMessage.addListener(changed);
    readyObservers.add(observe);
    registerRequestWait(actionId, cancel);
    void observe();
  });
}

export async function waitForTabArrival(tabId, requireCurrent, actionId, navigationWatch, readerDocumentId) {
  return new Promise((resolve, reject) => {
    let ended = false;
    let nextTab;
    let observing = false;
    let documentMime;
    const waits = activeTabWaits.get(tabId) ?? new Set();
    activeTabWaits.set(tabId, waits);
    const readyObservers = pageReadinessObservers.get(tabId) ?? new Set();
    pageReadinessObservers.set(tabId, readyObservers);
    function finish(error, arrival) {
      if (ended) return;
      ended = true;
      chrome.tabs.onUpdated.removeListener(listener);
      chrome.webNavigation.onCommitted.removeListener(committed);
      readyObservers.delete(ready);
      if (!readyObservers.size && pageReadinessObservers.get(tabId) === readyObservers) pageReadinessObservers.delete(tabId);
      waits.delete(cancel);
      if (waits.size === 0 && activeTabWaits.get(tabId) === waits) activeTabWaits.delete(tabId);
      if (activeRequestWaits.get(actionId) === cancel) activeRequestWaits.delete(actionId);
      if (error) reject(error); else resolve(arrival);
    }
    const cancel = (error) => finish(error);
    async function observe(tab) {
      if (ended) return;
      nextTab = tab;
      if (observing) return;
      observing = true;
      try {
        while (nextTab && !ended) {
          const tab = nextTab;
          nextTab = null;
          await requireCurrent();
          requireActiveRequest(actionId);
          if (ended) return;
          if (nextTab) continue;
          if (tab.id !== tabId) throw new ProtocolError("tab_identity_changed", "Chrome returned a different tab identity.");
          const error = navigationWatch ? navigationWatch.error : pageLoads.documents.get(tabId)?.error;
          if (error) throw new ProtocolError("navigation_failed", error);
          if (tab.pendingUrl) continue;
          const complete = tab.status === "complete" && (!navigationWatch || navigationWatch.completedUrl === tab.url);
          if (complete && !/^https?:/.test(tab.url ?? "")) {
            finish(null, { by: "non_dom_complete" }); continue;
          }
          if (navigationWatch && !navigationWatch.committedDocumentId && !complete) continue;
          const frame = await chrome.webNavigation.getFrame({ tabId, frameId: 0 });
          await requireCurrent();
          if (ended || nextTab) continue;
          if (!frame?.documentId || frame.url !== tab.url
            || (navigationWatch && frame.documentId !== navigationWatch.committedDocumentId && !complete)) continue;
          if (readerDocumentId) {
            if (frame.documentId !== readerDocumentId) throw new ProtocolError("page_changed", "The document changed before its reader arrived.");
            if (readyPageFrames.get(tabId)?.get(0)?.documentId !== readerDocumentId) continue;
          }
          const arrival = pageLoads.arrival(tabId, frame.documentId, frame.url);
          if (arrival?.error) throw new ProtocolError("navigation_failed", arrival.error);
          if (arrival) { finish(null, arrival); continue; }
          if (!readerDocumentId && /^https?:/.test(frame.url)) {
            if (documentMime?.documentId !== frame.documentId) {
              const contentType = await readDocumentContentType(tabId, frame.documentId);
              documentMime = { documentId: frame.documentId, contentType };
            }
            await requireCurrent();
            requireActiveRequest(actionId);
            const current = await chrome.webNavigation.getFrame({ tabId, frameId: 0 });
            if (ended || nextTab) continue;
            if (current?.documentId !== frame.documentId || current.url !== frame.url) {
              throw new ProtocolError("page_changed", "The document changed while observing its content type.");
            }
            if (documentMime.contentType === "application/pdf" || documentMime.contentType.startsWith("image/")) {
              finish(null, { by: "non_dom_committed" });
            }
          }
        }
      } catch (error) { finish(error); }
      finally { observing = false; }
    }
    function listener(updatedTabId, changeInfo, tab) {
      if (updatedTabId !== tabId) return;
      void observe(tab);
    }
    function committed(details) {
      if (details.tabId === tabId && details.frameId === 0) {
        void chrome.tabs.get(tabId).then(observe).catch(error => finish(error));
      }
    }
    function ready() {
      void chrome.tabs.get(tabId).then(observe).catch(error => finish(error));
    }
    readyObservers.add(ready);
    waits.add(cancel);
    chrome.tabs.onUpdated.addListener(listener);
    chrome.webNavigation.onCommitted.addListener(committed);
    void chrome.tabs.get(tabId).then(observe).catch((error) => finish(error));
    registerRequestWait(actionId, cancel);
  });
}

// A cancel that arrived before the wait began still ends it.
function registerRequestWait(actionId, cancel) {
  if (actionId === undefined) return;
  activeRequestWaits.set(actionId, cancel);
  if (cancelledRequests.has(actionId)) cancel(new ProtocolError("action_cancelled", "The Chrome action was cancelled."));
}

export function cancelTabWaits(tabId, error) {
  for (const cancel of [...(activeTabWaits.get(tabId) ?? [])]) cancel(error);
}
