import { pageActionResult, normalizedPageError } from "./page-evidence.js";
import { ProtocolError } from "./protocol-error.js";
import { READABLE_DOCUMENT, activeRequestWaits, activeTabWaits, cancelledRequests, workspace, requireActiveRequest } from "./background.js";
import { waitForReadablePage } from "./background+navigation.js";
import { readStructuredSnapshot, requireSnapshotRoute } from "./background+snapshots.js";
import { sendPageMessage } from "./background+page-reader.js";
// Blueprint: | `background+waits.js` | A page wait and the page that ended it, one read that says so when the two disagree |

export async function waitForPage(payload, actionId) {
  const ownedTab = await workspace.requireForPageAction(payload);
  const startedAt = new Date().toISOString();
  const wait = payload.condition === "navigation_settled" ? waitForNavigation
    : payload.condition === "text" ? waitForText : waitForElement;
  const { outcome, detail } = await wait(ownedTab, payload, actionId, payload.timeoutMs ?? 5_000);
  let answer = { outcome, detail };
  let page;
  if (payload.snapshot && outcome !== "refused") {
    const shown = payload.condition === "text" && outcome === "succeeded";
    try {
      page = await readStructuredSnapshot({ ...payload.snapshot, tabId: payload.tabId, expectedUserSequence: payload.expectedUserSequence,
        ...(shown ? { find: payload.text } : {}), ...(detail.documentId ? { expectedDocumentId: detail.documentId } : {}) }, actionId);
    } catch (error) {
      if (!(error instanceof ProtocolError)) throw error;
      requireActiveRequest(actionId);
      await workspace.requireForPageAction(payload);
      page = { error: { code: error.code, message: error.message, ...(error.details ? { details: error.details } : {}) } };
    }
    const unshown = outcome === "succeeded" ? notShown(payload, page) : null;
    if (unshown) answer = { outcome: "not_settled", detail: { ...detail, matched: false, ended: page.error ? "page_not_read" : "gone_from_page",
      reason: unshown } };
  }
  const matched = answer.outcome === "succeeded";
  return { ...pageActionResult({ actionId, action: "wait", ownedTab, payload, startedAt, outcome: answer.outcome,
    verification: matched ? "verified" : "not_verified",
    detail: { condition: payload.condition, ...answer.detail } }), ...(page ? { page } : {}) };
}

function notShown({ condition, state }, page) {
  if (page.error) return `The wait saw what it waited for, and the page could not be read then: ${page.error.message}`;
  const { find, arrival, waited } = page.reading;
  if (condition === "text") return find?.matched ? null : "The text appeared and was gone again when the page was read.";
  if (condition === "navigation_settled") return arrival?.missing ?? null;
  if (waited) return null;
  return waited === false ? `The element answered the wait for ${state}, and that no longer held when the page was read; the page shows it as it is now.`
    : `The element answered the wait for ${state}; the page read then did not reach the document it is in.`;
}

async function waitForNavigation(ownedTab, payload, actionId, timeoutMs) {
  const settlement = await waitForReadablePage(ownedTab.tabId, timeoutMs, () => workspace.requireForPageAction(payload), actionId,
    { settleMs: payload.settleMs ?? 0, scope: payload.scope ?? "page",
      expectedDocumentId: payload.expectedDocumentId, expectedURL: payload.expectedURL });
  const tab = await chrome.tabs.get(ownedTab.tabId);
  await workspace.requireForPageAction(payload);
  const matched = !tab.pendingUrl && settlement.matched;
  return { outcome: matched ? "succeeded" : "not_settled", detail: {
    matched, documentId: settlement.documentId ?? await currentDocument(ownedTab.tabId),
    reason: tab.pendingUrl ? "Chrome still has a pending URL." : settlement.reason,
    loaded: tab.id === ownedTab.tabId && tab.status === "complete" && !tab.pendingUrl,
    url: tab.url ?? "", title: tab.title ?? "",
  } };
}

async function waitForElement(ownedTab, payload, actionId, timeoutMs) {
  const route = requireSnapshotRoute(ownedTab, payload);
  const named = { state: payload.state, matched: false };
  const documentId = await currentDocument(ownedTab.tabId);
  requireActiveRequest(actionId);
  let response;
  try {
    response = await chrome.tabs.sendMessage(ownedTab.tabId, {
      type: "nativeagent.page.wait", tabId: ownedTab.tabId, actionId,
      snapshotId: route.localSnapshotId, nodeId: route.localNodeId,
      state: payload.state, settleMs: payload.settleMs ?? 500, timeoutMs,
    }, route.documentId ? { documentId: route.documentId } : { frameId: route.frameId });
  } catch {
    await workspace.requireForPageAction(payload);
    const frame = await chrome.webNavigation.getFrame({ tabId: ownedTab.tabId, frameId: route.frameId });
    if (route.documentId && frame?.documentId !== route.documentId) {
      return { outcome: "target_changed", detail: { ...named, ended: "document_replaced",
        reason: "The page this element belonged to was replaced during the wait." } };
    }
    return { outcome: "refused", detail: { ...named, error: { code: "page_agent_unavailable", message: "The structured page agent became unavailable." } } };
  }
  await workspace.requireForPageAction(payload);
  if (!response?.ok) return { outcome: "refused", detail: { ...named, error: normalizedPageError(response) } };
  const answer = response.result;
  return { outcome: answer?.matched === true ? "succeeded" : answer?.ended === "deadline" ? "timed_out" : "target_changed",
    detail: { ...answer, documentId, snapshotId: payload.snapshotId, nodeId: payload.nodeId, frameId: route.frameId } };
}

// Every readable frame is asked at once; the first that shows the text answers for the page.
async function waitForText(ownedTab, payload, actionId, timeoutMs) {
  const tabId = ownedTab.tabId;
  const frames = (await chrome.webNavigation.getAllFrames({ tabId }) ?? [])
    .filter(frame => frame.documentId && READABLE_DOCUMENT.test(frame.url ?? ""));
  if (!frames.length) {
    return { outcome: "refused", detail: { text: payload.text, matched: false,
      error: { code: "page_agent_unavailable", message: "This Chrome page has no reader that can watch for text." } } };
  }
  await workspace.requireForPageAction(payload);
  const waitId = `${actionId}.text`;
  const documentId = frames.find(frame => frame.frameId === 0)?.documentId;
  const waits = activeTabWaits.get(tabId) ?? new Set();
  activeTabWaits.set(tabId, waits);
  let cancel;
  const cancelled = new Promise((_, reject) => { cancel = reject; });
  waits.add(cancel);
  activeRequestWaits.set(actionId, cancel);
  if (cancelledRequests.has(actionId)) cancel(new ProtocolError("action_cancelled", "The Chrome action was cancelled."));
  let topLost = null;
  const shown = new Promise(resolve => {
    void Promise.all(frames.map(frame => sendPageMessage(tabId,
      { type: "nativeagent.page.wait", actionId: waitId, text: payload.text, timeoutMs }, { documentId: frame.documentId })
      .then(answer => { if (answer.matched) resolve({ ...answer, frameId: frame.frameId }); },
        error => { if (frame.frameId === 0) { topLost = error; resolve(null); } }))).then(() => resolve(null));
  });
  try {
    const answer = await Promise.race([shown, cancelled]);
    await workspace.requireForPageAction(payload);
    if (answer) return { outcome: "succeeded", detail: { ...answer, documentId } };
    if (topLost && await currentDocument(tabId) !== documentId) {
      return { outcome: "target_changed", detail: { text: payload.text, matched: false, ended: "document_replaced",
        reason: "The page went to another document during the wait, before this text appeared." } };
    }
    if (topLost) return { outcome: "refused", detail: { text: payload.text, matched: false,
      error: { code: topLost.code ?? "page_agent_unavailable", message: topLost.message } } };
    return { outcome: "timed_out", detail: { text: payload.text, matched: false, ended: "deadline", documentId,
      reason: "The page did not show this text in the time given." } };
  } finally {
    waits.delete(cancel);
    if (!waits.size && activeTabWaits.get(tabId) === waits) activeTabWaits.delete(tabId);
    if (activeRequestWaits.get(actionId) === cancel) activeRequestWaits.delete(actionId);
    void chrome.tabs.sendMessage(tabId, { type: "nativeagent.page.action.cancel", requestId: waitId }).catch(() => {});
  }
}

async function currentDocument(tabId) {
  return (await chrome.webNavigation.getFrame({ tabId, frameId: 0 }))?.documentId;
}
