import { ProtocolError } from "./protocol-error.js";
import { pageReader, activeSnapshotReads, readyPageFrames, pageReadinessObservers, READABLE_DOCUMENT, installingReaders, pageLoads, workspace, changesReady, requireActiveRequest, sendEvent } from "./background.js";
import { drainSiteChanges } from "./background+page-changes.js";
// Blueprint: | `background+page-reader.js` | Document reader injection, readiness and request transport |

export function installPageReader(tab) {
  const installing = installingReaders.get(tab.tabId);
  if (installing) return installing;
  const installed = (async () => {
    try {
      await changesReady;
      const { files } = await pageReader;
      const current = await workspace.requireTab(tab.tabId);
      if (!READABLE_DOCUMENT.test(current.url)) { installingReaders.delete(tab.tabId); return; }
      const frames = await chrome.scripting.executeScript({ target: { tabId: tab.tabId, allFrames: true }, files, injectImmediately: true });
      if (retireReaderIfNotHers(tab.tabId)) return;
      if (!frames.some(frame => frame.frameId === 0)) throw new ProtocolError("top_frame_unavailable", "Chrome installed no top reader.");
      for (const frame of frames) await observeOwnedPage(tab, frame.frameId, frame);
    } catch (error) {
      if (installingReaders.get(tab.tabId) !== installed) return;
      const frame = await chrome.webNavigation.getFrame({ tabId: tab.tabId, frameId: 0 }).catch(() => null);
      if (frame?.documentId) pageLoads.readerBlocked(tab.tabId, frame.documentId, String(error.message ?? error));
      reportPageObservationFailure(tab.tabId, error);
    }
  })();
  installingReaders.set(tab.tabId, installed);
  return installed;
}

function retireReaderIfNotHers(tabId) {
  if (workspace.tabForId(tabId)) return false;
  void chrome.tabs.sendMessage(tabId, { type: "nativeagent.page.tab.invalidated", tabId }).catch(() => {});
  return true;
}

export async function readDocument(tabId, frameId, documentId, url) {
  if (!READABLE_DOCUMENT.test(url) && frameId === 0) return;
  try {
    const { files } = await pageReader;
    if (!workspace.tabForId(tabId)) return;
    await chrome.scripting.executeScript({ target: { tabId, documentIds: [documentId] }, files, injectImmediately: true });
    if (retireReaderIfNotHers(tabId)) return;
    if (readyPageFrames.get(tabId)?.get(frameId)?.documentId !== documentId) {
      await observeOwnedPage(workspace.tabForId(tabId), frameId, { documentId });
    }
  } catch (error) {
    if (frameId === 0 && workspace.tabForId(tabId)) {
      pageLoads.readerBlocked(tabId, documentId, String(error.message ?? error));
      reportPageObservationFailure(tabId, error);
    }
  }
}

export async function observeOwnedPage(ownedTab, frameId, { documentId } = {}) {
  try {
    await workspace.requireForPageAction({ tabId: ownedTab.tabId, expectedUserSequence: ownedTab.userSequence });
    const frame = await chrome.webNavigation.getFrame({ tabId: ownedTab.tabId, frameId });
    if (!frame || (documentId && frame.documentId !== documentId)) {
      return;
    }
    documentId = frame.documentId;
    const route = frameId === 0 ? pageLoads.documents.get(ownedTab.tabId) ?? pageLoads.newDocument(ownedTab.tabId) : null;
    const observation = Symbol();
    if (route) route.observation = observation;
    const result = await sendPageMessage(ownedTab.tabId, {
      type: "nativeagent.page.observe", tabId: ownedTab.tabId,
      userSequence: ownedTab.userSequence,
    }, documentId ? { documentId } : { frameId });
    await workspace.requireForPageAction({ tabId: ownedTab.tabId, expectedUserSequence: ownedTab.userSequence });
    if (result?.observing !== true) {
      throw new ProtocolError("page_observer_unavailable", "The Chrome page reader did not confirm live observation of this tab.");
    }
    if (await acceptPageReady(ownedTab.tabId, frameId, documentId, result.url)) {
      if (route?.observation === observation) pageLoads.reader(ownedTab.tabId, route, documentId, result);
      void drainSiteChanges(ownedTab.tabId);
    }
    return result;
  } catch (error) {
    if (frameId === 0 && documentId && workspace.tabForId(ownedTab.tabId)?.userSequence === ownedTab.userSequence) {
      pageLoads.readerBlocked(ownedTab.tabId, documentId, String(error.message ?? error));
    }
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
  const previous = frames.get(frameId);
  if (previous?.documentId === documentId) { previous.url = url; return; }
  if (frameId !== 0) { frames.set(frameId, { documentId, url }); return; }
  previous?.port?.disconnect();
  const port = chrome.tabs.connect(tabId, { documentId, name: "nativeagent.reader" });
  const frame = { documentId, url, port };
  frames.set(0, frame);
  port.onDisconnect.addListener(() => {
    const reason = chrome.runtime.lastError?.message ?? "The document reader disconnected.";
    if (readyPageFrames.get(tabId)?.get(0) !== frame) return;
    frames.delete(0);
    pageLoads.readerBlocked(tabId, documentId, reason);
    const capture = activeSnapshotReads.get(tabId);
    if (capture) {
      capture.readerError = new ProtocolError("page_reader_blocked", reason);
      capture.frameRead?.stop(capture.readerError);
    }
  });
  for (const observe of pageReadinessObservers.get(tabId) ?? []) void observe();
}

export async function acceptPageReady(tabId, frameId, documentId, url) {
  const current = await chrome.webNavigation.getFrame({ tabId, frameId });
  if (!workspace.tabForId(tabId) || !current || (documentId && current.documentId !== documentId) || (url && current.url !== url)) return false;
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
        : `The page reader could not be reached: ${error.message ?? String(error)}`,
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
