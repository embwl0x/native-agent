import { pageLoads, workspace } from "./background.js";
// Blueprint: | `background+act-watch.js` | What followed a click or a key, watched from before it: the document, a dialog, the control, a tab it opened |

const watched = new Map();

chrome.webNavigation.onCreatedNavigationTarget.addListener(({ sourceTabId, tabId, url }) => noteOpened(sourceTabId, tabId, url));
chrome.tabs.onCreated.addListener(tab => {
  if (Number.isInteger(tab.openerTabId)) noteOpened(tab.openerTabId, tab.id, tab.pendingUrl || tab.url || "");
});

function noteOpened(sourceTabId, tabId, url) {
  const act = watched.get(sourceTabId);
  if (act && tabId !== sourceTabId) act.opened.set(tabId, url || act.opened.get(tabId) || "");
}

export function watchAct({ tabId, userSequence }, route, actionId) {
  const document = pageLoads.documents.get(tabId);
  const act = { tabId, userSequence, actionId, documentId: route.documentId, frameId: route.frameId,
    snapshotId: route.localSnapshotId, nodeId: route.localNodeId, pending: document?.pending,
    before: { documentId: document?.documentId, url: document?.url }, opened: new Map() };
  watched.set(tabId, act);
  return act;
}

export function forgetAct(tabId, actionId) {
  if (actionId === undefined || watched.get(tabId)?.actionId === actionId) watched.delete(tabId);
}

function arrivedSince({ tabId, before }) {
  const current = pageLoads.documents.get(tabId);
  return before.documentId && before.url && current?.documentId && current.url && !current.error && current.transitionQualifiers
    && (current.documentId !== before.documentId || current.url !== before.url) ? current : null;
}

export async function documentReplaced(tabId, route) {
  if (!route.documentId) return false;
  const frame = await chrome.webNavigation.getFrame({ tabId, frameId: route.frameId }).catch(() => undefined);
  return frame !== undefined && frame?.documentId !== route.documentId;
}

export async function whatFollowed(act, seen) {
  const tab = await chrome.tabs.get(act.tabId).catch(() => null);
  const current = pageLoads.documents.get(act.tabId);
  const leaving = tab && pageLoads.leaving(tab) && (!act.pending || act.pending !== current?.pending);
  const arrived = leaving ? null : arrivedSince(act);
  const judged = judge(seen, arrived, leaving);
  const opened = await Promise.all([...act.opened].map(async ([tabId, url]) => {
    const tab = await chrome.tabs.get(tabId).catch(() => null);
    return { tabId, url: tab?.pendingUrl || tab?.url || url, title: tab?.title ?? "", ...(tab ? {} : { closed: true }) };
  }));
  if (!currentAct(act)) return { outcome: "outcome_unknown", consequence: "none_seen", verification: "outcome_unknown" };
  return { ...judged, ...(opened.length && ["none_seen", "target_gone"].includes(judged.consequence) ? { consequence: "tab_opened", verification: "verified" } : {}),
    ...(opened.length ? { opened } : {}),
    ...(arrived ? { documentId: arrived.documentId, url: arrived.url, transitionQualifiers: arrived.transitionQualifiers } : {}) };
}

function currentAct(act) {
  return watched.get(act.tabId) === act && workspace.tabForId(act.tabId)?.userSequence === act.userSequence;
}

export async function followedAct(tabId) {
  const act = watched.get(tabId);
  if (!act || !currentAct(act)) return null;
  let seen = { consequence: "none_seen", verification: "page_acknowledged", ...(act.destination ? { destination: act.destination } : {}) };
  if (act.documentId && !arrivedSince(act)) {
    const { actionId, userSequence, snapshotId, nodeId, documentId, frameId } = act;
    const response = await chrome.tabs.sendMessage(tabId, { type: "nativeagent.page.act.followed",
      actionId, tabId, userSequence, snapshotId, nodeId }, { documentId, frameId }).catch(() => null);
    if (response?.ok && response.result?.watched) seen = { ...seen, ...response.result };
  }
  const kept = Object.fromEntries(["dialog", "targetChange", "movedTo"].filter(key => seen[key] !== undefined).map(key => [key, seen[key]]));
  const judged = await whatFollowed(act, seen);
  return currentAct(act) ? { actionId: act.actionId, ...kept, ...judged } : null;
}

function judge(result, navigation, leaving) {
  const address = navigation?.url ?? result.movedTo;
  if (address) {
    if (navigation?.transitionType === "form_submit") return { consequence: "form_sent", verification: "verified" };
    if (navigation?.transitionQualifiers.some(q => q === "client_redirect" || q === "server_redirect")) {
      return { consequence: "redirected", verification: "page_acknowledged" };
    }
    if (navigation ? !result.destination : result.reachedDestination === undefined) return { consequence: "navigated", verification: "page_acknowledged" };
    const reached = navigation ? result.destination === address : result.reachedDestination === true;
    return reached ? { consequence: "destination_reached", verification: "verified" }
      : { consequence: "other_destination", verification: "page_acknowledged" };
  }
  if (leaving) return { consequence: "navigation_started", verification: "page_acknowledged" };
  return { consequence: result.consequence ?? "none_seen", verification: result.verification ?? "page_acknowledged" };
}
