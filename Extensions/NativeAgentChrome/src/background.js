import { utf8Encoder } from "./page-evidence.js";
import { BrowserWorkspace, readActiveTab, tabNotOwnedError } from "./browser-workspace.js";
import { PageLoads } from "./page-load.js";
import { captureScreenPreview } from "./screen-preview.js";
import { ACTIONS, HOST_ID, PROTOCOL_VERSION, errorResponse, eventEnvelope, successResponse, validateRequest } from "./protocol.js";
import { ProtocolError } from "./protocol-error.js";
import { navigateOwnedTab } from "./background+navigation.js";
import { readStructuredSnapshot, persistPageViews, lookAtTab, invalidateTabSnapshots, invalidateSubframeSnapshots } from "./background+snapshots.js";
import { forgetAct } from "./background+act-watch.js";
import { holdForm, releaseForm, releaseHeldForms, clickSnapshotNode, fillSnapshotNode, typeIntoSnapshotNode, selectSnapshotNode, keypressSnapshotNode, setCheckedSnapshotNode, doubleClickSnapshotNode, dragSnapshotNode, performSnapshotMutation, scrollPage } from "./background+page-actions.js";
import { retainCleanup, debuggerSessions, keepOwnedTabRendering, endRendering, debuggerDetached, withDebuggerSession } from "./background+debugger.js";
import { installPageReader, readDocument, observeOwnedPage, acceptPageReady, reportPageObservationFailure } from "./background+page-reader.js";
import { queueSiteChange, drainSiteChanges, restorePageChanges } from "./background+page-changes.js";
import { waitForPage } from "./background+waits.js";
import { handOver, readWalls, tellWalls, wallTabClosed, wallTabMoved, wallTabReplaced } from "./background+walls.js";
// Blueprint: | `background.js` | Native messaging service-worker entry, listener registration and dispatch |

let nativePort = null;
let nativeReady = false;
let awaitingAcceptance = false;
let acceptedPortId;
let returningFrom;
let activeTabRead;
let lastActiveTab;
let reloadingExtension = null; // "requested" or "retry", owned by the drain below.
let nativeRequestsInFlight = 0;
let lastExtensionError = null;
const NATIVE_ERROR_STORAGE_KEY = "nativeAgentLastExtensionErrorV1";
const nativeErrorsReady = chrome.storage.local.get(NATIVE_ERROR_STORAGE_KEY).then((stored) => {
  const error = stored[NATIVE_ERROR_STORAGE_KEY];
  if (!lastExtensionError && typeof error?.message === "string" && typeof error?.at === "string") {
    lastExtensionError = error;
  }
}).catch((error) => console.error("NativeAgent Chrome error history could not be read:", error));
let nativeErrorWrites = nativeErrorsReady;
let reconnectAlarmChanges = Promise.resolve();
const NATIVE_RECONNECT_ALARM = "nativeagent.native-reconnect";
const RELOAD_STORAGE_KEY = "nativeAgentReloadRecovery";
let reloadRecovery = null;
let reloadRetryTimer = null;
// Session storage is cleared by extension reload; this record must reach the new worker.
const reloadRecoveryReady = chrome.storage.local.get(RELOAD_STORAGE_KEY).then(stored => {
  reloadRecovery = stored[RELOAD_STORAGE_KEY] ?? null;
  if (!reloadRecovery) return;
  if (typeof reloadRecovery.id !== "string" || !/^[A-Za-z0-9._:-]{1,128}$/.test(reloadRecovery.id)
    || ![1, 2].includes(reloadRecovery.attempts) || !Number.isFinite(reloadRecovery.deadline)) {
    throw new Error("The retained reload id, count or deadline is unreadable; no reload retry was admitted.");
  }
  const remaining = reloadRecovery.deadline - Date.now();
  if (remaining <= 0) return recordNativeError(`Reload ${reloadRecovery.id} exhausted its reconnect bound; last running version ${chrome.runtime.getManifest().version}, attempts ${reloadRecovery.attempts}, no accepted app connection.`);
  if (reloadRecovery.attempts === 1) {
    // One reload retry within the app's existing 30-second reconnect bound.
    reloadRetryTimer = setTimeout(() => void retryUnacceptedReload(), Math.min(remaining, 10_000));
  }
});
void reloadRecoveryReady.catch(error => recordNativeError(`Reload recovery could not be read: ${error.message}`));

async function retryUnacceptedReload() {
  reloadRetryTimer = null;
  if (nativeReady || !reloadRecovery || reloadRecovery.attempts !== 1 || Date.now() >= reloadRecovery.deadline) return;
  reloadRecovery = { ...reloadRecovery, attempts: 2 };
  try {
    await chrome.storage.local.set({ [RELOAD_STORAGE_KEY]: reloadRecovery });
    recordNativeError(`Reload ${reloadRecovery.id} had no accepted reconnect from version ${chrome.runtime.getManifest().version}; retrying the reload once.`);
    await nativeErrorWrites;
    if (nativeReady || !reloadRecovery) return;
    // Do not interrupt other accepted work. The normal drain performs reload.
    reloadingExtension = "retry";
    if (nativeRequestsInFlight === 0) chrome.runtime.reload();
  } catch (error) { recordNativeError(`Reload retry could not be retained: ${error.message}`); }
}
// The code digest: SHA-256 over this extension's manifest and every file it
// runs (the manifest's service worker and content scripts, plus their static
// imports), each as "<path>\n<bytes>\n" in path order, first 8 bytes as hex.
// The app computes the same digest over Chrome's registered folder, so a
// reload receipt can say whether the running code is the folder's code even
// when the version did not change.
const CODE_IMPORT_PATTERN = /from\s*["'](\.{1,2}\/[^"']+\.js)["']|import\s*["'](\.{1,2}\/[^"']+\.js)["']/g;
const readerList = "src/page-reader.json";
async function codeBytes(path) {
  const response = await fetch(chrome.runtime.getURL(path));
  if (!response.ok) throw new Error(path + ": HTTP " + response.status);
  return new Uint8Array(await response.arrayBuffer());
}

export const pageReader = codeBytes(readerList).then(bytes => {
  const files = JSON.parse(new TextDecoder().decode(bytes));
  if (!Array.isArray(files) || !files.length || !files.every(path => typeof path === "string" && /^src\/page-agent(?:\+[a-z-]+)?\.js$/.test(path))) {
    throw new Error("Invalid Chrome reader file list.");
  }
  return { bytes, files };
});
const codeDigest = (async () => {
  const manifest = chrome.runtime.getManifest();
  const reader = await pageReader;
  const queue = ["manifest.json", manifest.background?.service_worker, ...reader.files].filter(Boolean);
  const files = new Map([[readerList, reader.bytes]]);
  while (queue.length > 0) {
    const path = queue.shift();
    if (files.has(path)) continue;
    const bytes = await codeBytes(path);
    files.set(path, bytes);
    if (!path.endsWith(".js")) continue;
    const base = "http://x/" + path.slice(0, path.lastIndexOf("/") + 1);
    for (const match of new TextDecoder().decode(bytes).matchAll(CODE_IMPORT_PATTERN)) {
      queue.push(new URL(match[1] ?? match[2], base).pathname.slice(1));
    }
  }
  const encoder = new TextEncoder();
  const parts = [...files.keys()].sort().flatMap((path) => [encoder.encode(path + "\n"), files.get(path), encoder.encode("\n")]);
  const whole = new Uint8Array(parts.reduce((length, part) => length + part.length, 0));
  let offset = 0;
  for (const part of parts) { whole.set(part, offset); offset += part.length; }
  const hash = new Uint8Array(await crypto.subtle.digest("SHA-256", whole));
  return [...hash.slice(0, 8)].map((byte) => byte.toString(16).padStart(2, "0")).join("");
})().catch((error) => {
  console.error("NativeAgent Chrome code digest unavailable:", error);
  return null;
});
export const MAX_SNAPSHOT_FRAMES = 64;
const MAX_NATIVE_MESSAGE_BYTES = 1_048_576;
// A look's bounds: the image slot shows at most 2048 px on the long side and
// admits at most 8 MiB of JPEG (LocalToolImage.maximumBytes). Delivery also
// requires the complete UTF-8/base64 response to fit the relay's 1 MiB frame.
export const LOOK_MAX_PIXELS = 2048;
export const LOOK_MAX_JPEG_BYTES = 8 * 1024 * 1024;
export const PAGE_CHANGE_STORAGE_KEY = "nativeAgentPageChangeGenerationsV1";
export const PAGE_VIEW_STORAGE_KEY = "nativeAgentPageSnapshotViewsV1";
export const snapshotRoutes = new Map();

export const activeSnapshotReads = new Map();
// Only a top-document replacement advances the aggregate document generation.
// A subframe commit invalidates that frame's routes and retains its siblings.
// Tokens are worker-local; no in-flight capture survives a worker restart.
export const pageDocumentGenerations = new Map();
export const activeNavigations = new Map();
export const activePageActions = new Map();
export const cancelledRequests = new Set();
const activeNativeRequests = new Set();
const activeTabWaits = new Map();
const activeRequestWaits = new Map();
export const pageChangeStreams = new Map();
export const pageChangeGenerations = new Map();
export const pageSnapshotViews = new Map();
export const readyPageFrames = new Map();
export const pageReadinessObservers = new Map();
export const READABLE_DOCUMENT = /^https?:/;
export const installingReaders = new Map();
export const pageLoads = new PageLoads(chrome, tabId => {
  for (const observe of pageReadinessObservers.get(tabId) ?? []) void observe();
  const error = pageLoads.documents.get(tabId)?.error;
  if (error) reportPageObservationFailure(tabId, new ProtocolError("navigation_failed", error));
  else void drainSiteChanges(tabId);
});

export const workspace = new BrowserWorkspace(chrome, tabOwnershipEnded, tabs => {
  sendEvent("tabs.changed", { tabs });
  for (const tab of tabs) void installPageReader(tab);
});
const tabsReady = workspace.refresh();
void readWalls();
export const changesReady = tabsReady.then(async () => {
  const stored = await chrome.storage.session.get([PAGE_CHANGE_STORAGE_KEY, PAGE_VIEW_STORAGE_KEY]);
  for (const [id, generation] of Object.entries(stored[PAGE_CHANGE_STORAGE_KEY] ?? {})) {
    if (workspace.tabs.has(Number(id)) && Number.isSafeInteger(generation) && generation >= 0) {
      pageChangeGenerations.set(Number(id), generation);
    }
  }
  for (const [id, view] of Object.entries(stored[PAGE_VIEW_STORAGE_KEY] ?? {})) {
    if (workspace.tabs.has(Number(id))) pageSnapshotViews.set(Number(id), view);
  }
});

chrome.runtime.onStartup.addListener(connectNativeHost);
chrome.runtime.onInstalled.addListener(connectNativeHost);

chrome.runtime.onMessage.addListener((message, sender) => {
  if (message?.type === "nativeagent.page.ready" && Number.isInteger(sender.tab?.id) && Number.isInteger(sender.frameId)) {
    void changesReady.then(async () => {
      const previous = readyPageFrames.get(sender.tab.id)?.get(sender.frameId);
      if (!await acceptPageReady(sender.tab.id, sender.frameId, sender.documentId, message.url)) return;
      const ownedTab = workspace.tabForId(sender.tab.id);
      if (ownedTab) {
        const view = pageSnapshotViews.get(ownedTab.tabId);
        if (view?.readCursor && previous?.documentId !== sender.documentId
          && (sender.frameId === 0 || sender.frameId === view.readCursor.frameId)) {
          const { readCursor: _oldViewport, ...documentView } = view;
          pageSnapshotViews.set(ownedTab.tabId, documentView);
          persistPageViews(ownedTab);
        }
        await observeOwnedPage(ownedTab, sender.frameId, { documentId: sender.documentId });
        queueSiteChange({ tabId: ownedTab.tabId, userSequence: ownedTab.userSequence }, sender);
      }
    }).catch((error) => reportPageObservationFailure(sender.tab.id, error));
    return;
  }
  if (message?.type === "nativeagent.page.changed" && Number.isInteger(sender.tab?.id) && Number.isInteger(sender.frameId)) {
    void changesReady.then(() => queueSiteChange(message, sender)).catch(() => {});
    return;
  }
  if (message?.type === "nativeagent.page.mutated" && Number.isInteger(sender.frameId)) {
    const capture = activeSnapshotReads.get(sender.tab?.id);
    if (capture && message.captureIds?.includes(capture.id)) capture.moved = true;
    return;
  }
  if (message?.type !== "nativeagent.user-touch" || !Number.isInteger(sender.tab?.id)) return;
  void workspace.yieldForTab(sender.tab.id, `user_${message.kind ?? "input"}`).catch(recordOwnershipFailure);
});

chrome.tabs.onActivated.addListener(({ tabId }) => {
  void publishActiveTab();
  void workspace.yieldForTab(tabId, "tab_activated").catch(recordOwnershipFailure);
});
chrome.windows.onFocusChanged.addListener(windowId => void publishActiveTab(windowId));
chrome.tabs.onUpdated.addListener((tabId, change, tab) => {
  if (tab.active && (change.title !== undefined || change.url !== undefined || change.audible !== undefined)) {
    void publishActiveTab();
  }
  workspace.tabUpdated(tabId, change, tab);
  if (change.discarded && workspace.tabForId(tabId)) {
    cancelTabWaits(tabId, new ProtocolError("page_changed", "Chrome discarded the document."));
    invalidateTabSnapshots(tabId, true);
    forgetReaders(tabId);
  }
  if (change.groupId !== undefined) void workspace.refresh().catch(recordOwnershipFailure);
});
chrome.tabGroups.onUpdated.addListener(group => {
  workspace.groupUpdated(group);
  void workspace.refresh().catch(recordOwnershipFailure);
});
chrome.tabGroups.onRemoved.addListener(group => workspace.groupRemoved(group));
chrome.tabs.onRemoved.addListener((tabId) => {
  forgetReaders(tabId);
  const owned = workspace.tabForId(tabId) !== undefined;
  workspace.tabRemoved(tabId);
  if (owned) sendEvent("tab.closed", { tabId });
  wallTabClosed(tabId);
});
chrome.tabs.onReplaced.addListener((addedTabId, removedTabId) => {
  if (activeTabRead || lastActiveTab?.tabId === removedTabId) void publishActiveTab();
  forgetReaders(removedTabId);
  workspace.tabRemoved(removedTabId);
  wallTabReplaced(addedTabId, removedTabId);
  void workspace.refresh().then(async () => {
    const tab = workspace.tabForId(addedTabId);
    if (tab) await installPageReader(tab);
  }).catch(recordOwnershipFailure);
});

chrome.webNavigation.onCommitted.addListener(({ tabId, frameId, documentId, url, transitionQualifiers }) => {
  if (frameId === 0) {
    // Chrome supplies actual omnibox navigation evidence. It is user
    // custody even if the already-active tab emitted no activation event.
    const userNavigation = transitionQualifiers?.includes("from_address_bar") === true;
    if (userNavigation) void workspace.yieldForTab(tabId, "user_navigation").catch(recordOwnershipFailure);
    forgetReaders(tabId);
    const stream = pageChangeStreams.get(tabId);
    if (stream) { stream.waitingFrameId = undefined; stream.restUntil = 0; }
    invalidateTabSnapshots(tabId, true);
    wallTabMoved(tabId, url);
  } else {
    readyPageFrames.get(tabId)?.delete(frameId);
    invalidateSubframeSnapshots(tabId, frameId);
  }
  const ownedTab = workspace.tabForId(tabId);
  if (!ownedTab) return;
  void readDocument(tabId, frameId, documentId, url);
  const view = pageSnapshotViews.get(ownedTab.tabId);
  if (view?.readCursor && (frameId === 0 || frameId === view.readCursor.frameId)) {
    const { readCursor: _oldCursor, ...documentView } = view;
    pageSnapshotViews.set(ownedTab.tabId, documentView);
    persistPageViews(ownedTab);
  }
  queueSiteChange({ tabId: ownedTab.tabId, userSequence: ownedTab.userSequence }, { tab: { id: tabId }, frameId });
});

const pageRouteChanged = ({ tabId, frameId, documentId, url }) => {
  if (frameId === 0) wallTabMoved(tabId, url);
  void changesReady.then(async () => {
    const ownedTab = workspace.tabForId(tabId);
    if (ownedTab) {
      const view = pageSnapshotViews.get(tabId);
      const capture = activeSnapshotReads.get(tabId);
      const stale = cursor => cursor && (frameId === 0 ? cursor.documentId === documentId && cursor.url !== url
        : cursor.frameId === frameId && cursor.frameDocumentId === documentId && typeof cursor.frameURL === "string" && cursor.frameURL !== url);
      if (stale(view?.readCursor) || stale(capture?.readCursor)) {
        const current = await chrome.webNavigation.getFrame({ tabId, frameId });
        if (current?.documentId !== documentId || current.url !== url) return;
        if (stale(capture?.readCursor)) capture.readCursor = null;
        const saved = pageSnapshotViews.get(tabId);
        if ((saved === view || saved === capture?.publishedView) && stale(saved?.readCursor)) {
          const { readCursor, ...rest } = saved;
          pageSnapshotViews.set(tabId, rest);
          persistPageViews(ownedTab);
        }
      }
      if (readyPageFrames.get(tabId)?.get(frameId)?.documentId === documentId) await observeOwnedPage(ownedTab, frameId, { documentId });
      queueSiteChange({ tabId: ownedTab.tabId, userSequence: ownedTab.userSequence }, { tab: { id: tabId }, frameId });
    }
  }).catch((error) => reportPageObservationFailure(tabId, error));
};
chrome.webNavigation.onHistoryStateUpdated.addListener(pageRouteChanged);
chrome.webNavigation.onReferenceFragmentUpdated.addListener(pageRouteChanged);

chrome.alarms.onAlarm.addListener((alarm) => {
  if (alarm.name === NATIVE_RECONNECT_ALARM) {
    // A Port object is not evidence that the app accepted it. A write also
    // exposes a disconnected Port even if its disconnect callback is pending.
    if (nativePort && !nativeReady) {
      postNativeMessage(nativePort, eventEnvelope("extension.connecting", {
        extensionVersion: chrome.runtime.getManifest().version,
      }));
    }
    connectNativeHost();
    return;
  }

});


// Run on every worker evaluation (including Reload), after listeners exist.
// Alarms belong to Chrome, not to this worker's in-memory lifetime.
connectNativeHost();

function connectNativeHost() {
  reconcileNativeReconnectAlarm();
  if (nativePort) return;
  try {
    const port = chrome.runtime.connectNative(HOST_ID);
    nativePort = port;
    port.onMessage.addListener((message) => void handleNativeMessage(message, port));
    port.onDisconnect.addListener(() => {
      // lastError exists only inside this callback. Retain it before returning.
      const error = chrome.runtime.lastError?.message;
      if (nativePort !== port) return;
      if (error) recordNativeError(error);
      retireNativePort(port);
    });
  } catch (error) {
    recordNativeError(error.message ?? String(error));
    nativePort = null;
    nativeReady = false;
    reconcileNativeReconnectAlarm();
  }
}

export function recordNativeError(message) {
  const error = { message: String(message).slice(0, 1_024), at: new Date().toISOString() };
  lastExtensionError = error;
  nativeErrorWrites = nativeErrorWrites.then(() => chrome.storage.local.set({
    [NATIVE_ERROR_STORAGE_KEY]: error,
  })).catch((failure) => console.error("NativeAgent Chrome error history could not be saved:", failure));
}

function reconcileNativeReconnectAlarm() {
  // Serialize clear/create so a late clear cannot erase recovery after an
  // immediate host failure. Do not move an existing alarm's due time on wake.
  reconnectAlarmChanges = reconnectAlarmChanges.then(async () => {
    if (nativeReady) {
      await chrome.alarms.clear(NATIVE_RECONNECT_ALARM);
    } else {
      const alarm = await chrome.alarms.get(NATIVE_RECONNECT_ALARM);
      if (alarm?.periodInMinutes !== 0.5) {
        await chrome.alarms.create(NATIVE_RECONNECT_ALARM, {
          delayInMinutes: 0.5,
          periodInMinutes: 0.5,
        });
      }
    }
  }).catch((error) => console.error("NativeAgent Chrome reconnect alarm failed:", error));
}

function releaseNativeSession() {
  acceptedPortId = undefined;
  awaitingAcceptance = false;
  for (const requestId of activeNativeRequests) cancelNativeRequest(requestId);
  releaseHeldForms();
  nativeReady = false;
  activeTabRead = undefined;
  lastActiveTab = undefined;
}

function retireNativePort(port) {
  if (nativePort !== port) return;
  const reconnect = acceptedPortId && !reloadingExtension;
  if (acceptedPortId) returningFrom = acceptedPortId;
  releaseNativeSession();
  nativePort = null;
  port.disconnect();
  if (reconnect) connectNativeHost();
  else reconcileNativeReconnectAlarm();
}

function postNativeMessage(port, message) {
  if (nativePort !== port) return false;
  try {
    port.postMessage(message);
    return true;
  } catch (error) {
    recordNativeError(error.message ?? String(error));
    retireNativePort(port);
    return false;
  }
}

export function requireActiveRequest(requestId) {
  if (requestId !== undefined && cancelledRequests.has(requestId)) {
    throw new ProtocolError("action_cancelled", "The Chrome action was cancelled before its next effect.");
  }
}

export function registerWait(actionId, cancel, tabId) {
  requireActiveRequest(actionId);
  const waits = tabId === undefined ? null : activeTabWaits.get(tabId) ?? new Set();
  if (waits) {
    waits.add(cancel);
    activeTabWaits.set(tabId, waits);
  }
  activeRequestWaits.set(actionId, cancel);
  return () => {
    if (activeRequestWaits.get(actionId) === cancel) activeRequestWaits.delete(actionId);
    if (waits?.delete(cancel) && !waits.size && activeTabWaits.get(tabId) === waits) activeTabWaits.delete(tabId);
  };
}

export function cancelTabWaits(tabId, error) {
  for (const cancel of [...(activeTabWaits.get(tabId) ?? [])]) cancel(error);
}

function cancelNativeRequest(requestId) {
  if (!activeNativeRequests.has(requestId)) return;
  cancelledRequests.add(requestId);
  activeRequestWaits.get(requestId)?.(new ProtocolError("action_cancelled", "The Chrome action was cancelled."));
  const tabId = activePageActions.get(requestId);
  const capture = activeSnapshotReads.get(tabId);
  if (capture?.actionId === requestId) capture.frameRead?.stop(new ProtocolError("action_cancelled", "The snapshot read was cancelled."));
  // Cancellation is settlement: it must reach the old page even after it
  // ceased to be owned, rather than waiting for another ownership acquisition.
  if (tabId !== undefined) void chrome.tabs.sendMessage(tabId,
    { type: "nativeagent.page.action.cancel", requestId }).catch(() => {});
}

function acceptNativePort(returnId, pages) {
  acceptedPortId = returnId;
  returningFrom = undefined;
  awaitingAcceptance = false;
  if (Array.isArray(pages)) restorePageChanges(pages);
  nativeReady = true;
  void publishActiveTab();
  clearTimeout(reloadRetryTimer);
  reloadRetryTimer = null;
  if (reloadRecovery) {
    reloadRecovery = null;
    void chrome.storage.local.remove(RELOAD_STORAGE_KEY).catch(error => recordNativeError(`Reload confirmation cleanup failed: ${error.message}`));
  }
  reconcileNativeReconnectAlarm();
}

async function handleNativeMessage(rawRequest, port) {
  if (nativePort !== port) return;
  if (rawRequest?.type === "event" && rawRequest.event === "attach.accepted") {
    const { returnId, pages } = rawRequest.payload ?? {};
    if (!awaitingAcceptance || typeof returnId !== "string" || !/^[0-9a-f-]{36}$/i.test(returnId)) return;
    acceptNativePort(returnId, pages);
    return;
  }
  if (rawRequest?.type === "event" && rawRequest.event === "action.cancel") {
    const requestId = rawRequest.payload?.requestId;
    if (typeof requestId !== "string" || !/^[A-Za-z0-9._:-]{1,128}$/.test(requestId)) return;
    cancelNativeRequest(requestId);
    return;
  }
  let request = rawRequest;
  let requestValidated = false;
  let reloadStarted = false;
  nativeRequestsInFlight += 1;
  try {
    request = validateRequest(rawRequest);
    requestValidated = true;
    if (request.action === "attach" && nativeReady) releaseNativeSession();
    activeNativeRequests.add(request.id);
    if (reloadingExtension) throw new ProtocolError("extension_reloading", "The extension is reloading; wait for its accepted connection.");
    await tabsReady;
    if (request.action.startsWith("page.")) {
      const ownedTab = await workspace.requireForPageAction(request.payload);
      activePageActions.set(request.id, ownedTab.tabId);
    }
    requireActiveRequest(request.id);
    reloadStarted = request.action === "extension.reload";
    if (reloadStarted) reloadingExtension = "requested";
    const result = await dispatch(request);
    const response = successResponse(request, result);
    const picture = result?.page ?? result;
    if (picture?.format === "jpeg" && utf8Encoder.encode(JSON.stringify(response)).byteLength > MAX_NATIVE_MESSAGE_BYTES) {
      throw retainCleanup(new ProtocolError("picture_too_large", "Chrome's encoded picture and response metadata exceed the relay's 1 MiB frame limit; the picture was not delivered."), picture.cleanupError);
    }
    if (postNativeMessage(port, response)) {
      if (request.action === "attach") {
        awaitingAcceptance = request.payload.confirmAttach === true;
        if (!awaitingAcceptance) acceptNativePort();
      }
    } else if (request.action === "extension.reload") {
      reloadingExtension = false;

    }
  } catch (error) {
    if (requestValidated && request?.action === "extension.reload") {
      if (reloadStarted) {
        reloadingExtension = false;

      }
      recordNativeError(`Extension reload failed: ${error.message ?? String(error)}`);
      sendEvent("extension.reload_failed", { reloadId: request.payload?.reloadId,
        reason: error.message ?? String(error) });
    }
    postNativeMessage(port, errorResponse(request, error));
  } finally {
    if (requestValidated) {
      activePageActions.delete(request?.id);
      activeNativeRequests.delete(request?.id);
      cancelledRequests.delete(request?.id);
    }
    nativeRequestsInFlight -= 1;
    if (reloadingExtension && nativeRequestsInFlight === 0) {
      if (reloadingExtension === "retry" && nativeReady) reloadingExtension = null;
      else chrome.runtime.reload();
    }
  }
}

async function dispatch(request) {
  await changesReady;
  requireActiveRequest(request.id);
  if (!["attach", "extension.reload", "navigate", "page.snapshot.read", "page.look"].includes(request.action)) await installingReaders.get(request.payload.tabId);
  switch (request.action) {
    case "attach":
      await reloadRecoveryReady;
      await nativeErrorWrites;
      await workspace.refresh();
      await tellWalls();
      return {
        hostId: HOST_ID, protocolVersion: PROTOCOL_VERSION,
        ...(returningFrom ? { returningFrom } : {}),
        extensionVersion: chrome.runtime.getManifest().version,
        codeDigest: await codeDigest,
        extensionId: chrome.runtime.id, connected: true,
        tabs: [...workspace.tabs.values()].map(tab => ({ ...tab })),
        lastExtensionError, capabilities: [...ACTIONS, "receipts.observed", "forms.held", "presses.inside_only", "reads.document", "attach.accepted"],
        ...(reloadRecovery ? { reloadEvidence: { reloadId: reloadRecovery.id, attempts: reloadRecovery.attempts,
          runningVersion: chrome.runtime.getManifest().version } } : {}),
      };
    case "extension.reload":
      await reloadRecoveryReady;
      reloadRecovery = { id: request.payload.reloadId, attempts: 1, deadline: Date.now() + 30_000 };
      await chrome.storage.local.set({ [RELOAD_STORAGE_KEY]: reloadRecovery });
      return {
        reloadId: request.payload.reloadId, beforeVersion: chrome.runtime.getManifest().version,
        status: "acknowledged",
      };
    case "tab.close":
      return workspace.closeTab(request.payload, () => requireActiveRequest(request.id));
    case "tab.hand_over":
      return handOver(request.payload, request.id);
    case "navigate":
      return navigateOwnedTab(request.payload, request.id);
    case "page.snapshot.read": {
      await keepOwnedTabRendering(request.payload, request.id);
      const result = await readStructuredSnapshot(request.payload, request.id, { afterAct: true });
      if (request.payload.navigationStartedAtMs !== undefined) {
        result.navigationReadReturnedMs = pageLoads.now() - request.payload.navigationStartedAtMs;
      }
      return result;
    }
    case "page.look":
      return lookAtTab(request.payload, request.id);
    case "page.preview":
      return captureScreenPreview(request.payload, workspace, async () => {
        requireActiveRequest(request.id);
        await workspace.requireForPageAction(request.payload);
        requireActiveRequest(request.id);
      }, withDebuggerSession);
    case "page.form.hold":
      return holdForm(request.payload, request.id);
    case "page.form.release":
      return releaseForm(request.payload);
    case "page.element.click":
      return clickSnapshotNode(request.payload, request.id);
    case "page.element.fill":
      return fillSnapshotNode(request.payload, request.id);
    case "page.element.type":
      return typeIntoSnapshotNode(request.payload, request.id);
    case "page.element.select":
      return selectSnapshotNode(request.payload, request.id);
    case "page.element.keypress":
      return keypressSnapshotNode(request.payload, request.id);
    case "page.element.set_checked":
      return setCheckedSnapshotNode(request.payload, request.id);
    case "page.element.double_click":
      return doubleClickSnapshotNode(request.payload, request.id);
    case "page.element.drag":
      return dragSnapshotNode(request.payload, request.id);
    case "page.wait":
      await keepOwnedTabRendering(request.payload, request.id);
      return waitForPage(request.payload, request.id);
    case "page.scroll":
      await keepOwnedTabRendering(request.payload, request.id);
      return scrollPage(request.payload, request.id);
    case "page.media": {
      const ownedTab = await workspace.requireForPageAction(request.payload);
      return performSnapshotMutation({ ownedTab, route: { frameId: 0 }, payload: request.payload,
        actionId: request.id, action: "media",
        pageMessage: { type: "nativeagent.page.media", operation: request.payload.operation, seconds: request.payload.seconds } });
    }
    default:
      throw new ProtocolError("unknown_action", `Unknown action '${request.action}'.`);
  }
}

chrome.debugger.onDetach.addListener(debuggerDetached);

function forgetReaders(tabId) {
  const port = readyPageFrames.get(tabId)?.get(0)?.port;
  readyPageFrames.delete(tabId);
  port?.disconnect();
}

function tabOwnershipEnded(tab, reason) {
  const route = pageLoads.documents.get(tab.tabId);
  if (route) pageLoads.documents.set(tab.tabId, { ...route, occurrence: null });
  endRendering(debuggerSessions.get(tab.tabId), true);
  installingReaders.delete(tab.tabId);
  forgetReaders(tab.tabId);
  pageChangeStreams.delete(tab.tabId);
  pageChangeGenerations.delete(tab.tabId);
  pageSnapshotViews.delete(tab.tabId);
  invalidateTabSnapshots(tab.tabId, true);
  forgetAct(tab.tabId);
  pageDocumentGenerations.delete(tab.tabId);
  activeNavigations.delete(tab.tabId);
  cancelTabWaits(tab.tabId, tabNotOwnedError(tab.tabId, reason));
  void chrome.tabs.sendMessage(tab.tabId, { type: "nativeagent.page.tab.invalidated", tabId: tab.tabId }).catch(() => {});
  sendEvent("tab.yielded", { tabId: tab.tabId, userSequence: tab.userSequence, reason, url: tab.url });
}

function recordOwnershipFailure(error) { recordNativeError(error.message ?? String(error)); }

export function sendEvent(event, payload) {
  if (!nativePort || (event === "page.changed" && !nativeReady)) return false;
  return postNativeMessage(nativePort, eventEnvelope(event, payload));
}

async function publishActiveTab(windowId) {
  const port = nativePort;
  if (!port || !nativeReady) return;
  const read = readActiveTab(chrome, windowId);
  activeTabRead = read;
  const tab = await read;
  if (activeTabRead !== read || nativePort !== port) return;
  activeTabRead = undefined;
  const message = eventEnvelope("active_tab.changed", tab);
  if (tab && utf8Encoder.encode(JSON.stringify(message)).byteLength > MAX_NATIVE_MESSAGE_BYTES) {
    tab.title = null;
    tab.url = null;
  }
  if (JSON.stringify(tab) === JSON.stringify(lastActiveTab)) return;
  lastActiveTab = tab;
  postNativeMessage(port, message);
}
