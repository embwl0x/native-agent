import { ProtocolError } from "./protocol-error.js";
import { PAGE_READER, readyPageFrames, pageReadinessObservers, READABLE_DOCUMENT, installingReaders, pageLoads, workspace, changesReady, requireActiveRequest, sendEvent } from "./background.js";
import { drainSiteChanges } from "./background+page-changes.js";
// Blueprint: | `background+page-reader.js` | Document reader injection, readiness and request transport |

// When a tab becomes the agent's, it keeps its document: every frame gets the
// reader once. Tabs install independently: one slow page delays only itself.
export function installPageReader(tab) {
  const installing = installingReaders.get(tab.tabId);
  if (installing) return installing;
  const installed = (async () => {
    try {
      await changesReady;
      const current = await workspace.requireTab(tab.tabId);
      // A blank tab has nothing to read: its next document's commit brings the reader.
      if (!READABLE_DOCUMENT.test(current.url)) { installingReaders.delete(tab.tabId); return; }
      await chrome.scripting.executeScript({ target: { tabId: tab.tabId, allFrames: true }, files: [PAGE_READER], injectImmediately: true });
      if (retireReaderIfNotHers(tab.tabId)) return;
      await observeOwnedPage(tab);
    } catch (error) {
      if (installingReaders.get(tab.tabId) === installed) installingReaders.delete(tab.tabId);
      reportPageObservationFailure(tab.tabId, error);
    }
  })();
  installingReaders.set(tab.tabId, installed);
  return installed;
}

// Ownership can end while an injection is in flight.
function retireReaderIfNotHers(tabId) {
  if (workspace.tabForId(tabId)) return false;
  void chrome.tabs.sendMessage(tabId, { type: "nativeagent.page.tab.invalidated", tabId }).catch(() => {});
  return true;
}

// Each document committed in the agent's tab gets the reader as it starts. Chrome's own
// pages allow none, and a frame can be gone before the reader reaches it.
export async function readDocument(tabId, frameId, documentId, url) {
  if (!READABLE_DOCUMENT.test(url) && frameId === 0) return;
  try {
    await chrome.scripting.executeScript({ target: { tabId, documentIds: [documentId] }, files: [PAGE_READER], injectImmediately: true });
    retireReaderIfNotHers(tabId);
  } catch (error) {
    if (frameId === 0 && workspace.tabForId(tabId)) reportPageObservationFailure(tabId, error);
  }
}

export async function observeOwnedPage(ownedTab, frameId, { documentId } = {}) {
  try {
    await workspace.requireForPageAction({ tabId: ownedTab.tabId, expectedUserSequence: ownedTab.userSequence });
    if (frameId === undefined) {
      const frames = await chrome.webNavigation.getAllFrames({ tabId: ownedTab.tabId });
      for (const frame of frames ?? []) {
        await observeOwnedPage(ownedTab, frame.frameId, { documentId: frame.documentId });
      }
      return;
    }
    const frame = await chrome.webNavigation.getFrame({ tabId: ownedTab.tabId, frameId: frameId ?? 0 });
    if (!frame || (documentId && frame.documentId !== documentId)) {
      return;
    }
    documentId = frame.documentId;
    const route = frameId === 0 ? pageLoads.documents.get(ownedTab.tabId) ?? pageLoads.newDocument(ownedTab.tabId) : null;
    const observation = Symbol();
    if (route) route.observation = observation;
    const result = await sendPageMessage(ownedTab.tabId, {
      type: "nativeagent.page.observe", tabId: ownedTab.tabId,
      userSequence: ownedTab.userSequence, anchor: route?.anchor,
    }, documentId ? { documentId } : frameId === undefined ? undefined : { frameId });
    await workspace.requireForPageAction({ tabId: ownedTab.tabId, expectedUserSequence: ownedTab.userSequence });
    if (result?.observing !== true) {
      throw new ProtocolError("page_observer_unavailable", "The Chrome page reader did not confirm live observation of this tab.");
    }
    if (await acceptPageReady(ownedTab.tabId, frameId ?? 0, documentId, result.url)) {
      if (route?.observation === observation && pageLoads.reader(ownedTab.tabId, route, documentId, result)) {
        return await observeOwnedPage(ownedTab, frameId, { documentId });
      }
      // Resume a queued edge if attachment won its registration race. Attachment
      // alone does not request another capture of an idle document.
      void drainSiteChanges(ownedTab.tabId);
    }
    return result;
  } catch (error) {
    // Restricted/new documents have no content agent. Its page.ready message
    // arms observation when available; no tab is opened or navigated here.
    sendEvent("page.change_unavailable", {
      tabId: ownedTab.tabId, userSequence: ownedTab.userSequence,
      error: error.code === "unknown_page_action" ? {
          code: "page_observer_reload_required",
          message: "This page has an older Chrome reader. Reload the extension and this page to enable live site changes.",
      } : { code: error.code ?? "page_observation_failed", message: String(error.message ?? error).slice(0, 1024) },
    });
  }
}

function markPageReady(tabId, frameId, documentId, url) {
  let frames = readyPageFrames.get(tabId);
  if (!frames) { frames = new Map(); readyPageFrames.set(tabId, frames); }
  frames.set(frameId, { documentId, url });
  // Wake after the owner accepts the identity, not only when the raw ready
  // message arrives before its asynchronous frame check has finished.
  if (frameId === 0) for (const observe of pageReadinessObservers.get(tabId) ?? []) void observe();
}

export async function acceptPageReady(tabId, frameId, documentId, url) {
  const current = await chrome.webNavigation.getFrame({ tabId, frameId });
  if (!current || (documentId && current.documentId !== documentId) || (url && current.url !== url)) return false;
  markPageReady(tabId, frameId, current.documentId, current.url);
  return true;
}

export function reportPageObservationFailure(tabId, error) {
  const ownedTab = workspace.tabForId(tabId);
  if (ownedTab) sendEvent("page.change_unavailable", { tabId,
    userSequence: ownedTab.userSequence, error: { code: error.code ?? "navigation_observation_failed",
      message: String(error.message ?? error).slice(0, 1024) } });
}

export async function sendPageMessage(tabId, message, options = undefined, beforeDispatch) {
  let response;
  try {
    const tab = await workspace.requireTab(tabId);
    requireActiveRequest(message.actionId);
    beforeDispatch?.();
    response = await chrome.tabs.sendMessage(tabId, { ...message, tabId, userSequence: message.userSequence ?? tab.userSequence }, options);
  } catch (error) {
    if (error instanceof ProtocolError) throw error;
    const tab = await chrome.tabs.get(tabId);
    throw new ProtocolError(
      "page_agent_unavailable",
      !/^https?:/.test(tab.url ?? "")
        ? "The structured page agent cannot read this tab's address. Navigate to an HTTP(S) page and retry."
        : tab.status === "loading"
          ? "The HTTP(S) page agent is still loading or injecting. A read will work once the page is ready."
          : `The page agent in this tab could not be reached: ${error.message ?? String(error)}`,
    );
  }
  if (!response?.ok) {
    throw new ProtocolError(
      response?.error?.code ?? "page_action_failed",
      response?.error?.message ?? "The structured page action failed.",
    );
  }
  return response.result;
}
