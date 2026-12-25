import { PAGE_CHANGE_STORAGE_KEY, snapshotRoutes, activeSnapshotReads, activeNavigations, pageChangeStreams, pageChangeGenerations, pageSnapshotViews, readyPageFrames, pageLoads, workspace, sendEvent } from "./background.js";
import { beginSnapshotCapture, publishCurrentSnapshotCapture, requireCurrentSnapshotCapture, snapshotCaptureMoved, readStructuredSnapshotForCapture } from "./background+snapshots.js";
// Blueprint: | `background+page-changes.js` | Passive page-change capture and publication |

let generationWrites = Promise.resolve();

export async function queueSiteChange(message, sender) {
  let ownedTab;
  try {
    ownedTab = await workspace.requireForPageAction({
      tabId: message.tabId, expectedUserSequence: message.userSequence,
    });
  } catch { return; }
  if (ownedTab.tabId !== sender.tab.id) return;
  let stream = pageChangeStreams.get(ownedTab.tabId);
  if (!stream || stream.tabId !== ownedTab.tabId) {
    stream = { tabId: ownedTab.tabId, pending: false, draining: false, frameId: sender.frameId };
    pageChangeStreams.set(ownedTab.tabId, stream);
  }
  stream.frameId = sender.frameId;
  // The newest change notice defines what to capture; a frame that was
  // loading before may since have been removed, so its wait ends here.
  stream.waitingFrameId = undefined;
  stream.pending = true;
  void drainSiteChanges(ownedTab.tabId);
}

// A passive capture walks the whole page. Captures are spaced by their own cost,
// so a page that never stops changing gives up at most a twentieth of its time.
const PASSIVE_CAPTURE_SHARE = 20;

function siteChangesResting(tabId, stream) {
  const rest = (stream.restUntil ?? 0) - performance.now();
  if (rest <= 0) return false;
  if (!stream.restTimer) stream.restTimer = setTimeout(() => {
    stream.restTimer = null;
    void drainSiteChanges(tabId);
  }, rest);
  return true;
}

export async function drainSiteChanges(tabId) {
  const stream = pageChangeStreams.get(tabId);
  if (stream?.pending && !stream.draining && siteChangesResting(tabId, stream)) return;
  if (!stream?.pending || stream.draining || activeSnapshotReads.has(tabId) || activeNavigations.has(tabId)
    || !pageHasArrived(tabId) || !readyPageFrames.get(tabId)?.has(stream.frameId)
    || (stream.waitingFrameId !== undefined && !readyPageFrames.get(tabId)?.has(stream.waitingFrameId))) return;
  stream.waitingFrameId = undefined;
  stream.draining = true;
  try {
    while (stream.pending && pageChangeStreams.get(tabId) === stream && !activeSnapshotReads.has(tabId) && !activeNavigations.has(tabId)
      && pageHasArrived(tabId) && readyPageFrames.get(tabId)?.has(stream.frameId)) {
      if (siteChangesResting(tabId, stream)) break;
      stream.pending = false;
      let ownedTab;
      try { ownedTab = await workspace.requireTab(stream.tabId); } catch { break; }
      const captureStarted = performance.now();
      const view = pageSnapshotViews.get(ownedTab.tabId) ?? { scope: "page" };
      const payload = { tabId: ownedTab.tabId, expectedUserSequence: ownedTab.userSequence, ...view };
      const capture = beginSnapshotCapture(tabId, { passive: true });
      // Replace only prior news routes. A page event must preserve the explicit
      // reader's still-valid navigation proofs and never changes ownership.
      for (const [id, route] of snapshotRoutes) {
        if (route.tabId === tabId && route.passive === true) snapshotRoutes.delete(id);
      }
      try {
        const snapshot = await readStructuredSnapshotForCapture(payload, ownedTab, capture);
        await requireCurrentSnapshotCapture(ownedTab, capture);
        const changeGeneration = (pageChangeGenerations.get(ownedTab.tabId) ?? 0) + 1;
        pageChangeGenerations.set(ownedTab.tabId, changeGeneration);
        generationWrites = generationWrites.catch(() => {}).then(() => chrome.storage.session.set({
          [PAGE_CHANGE_STORAGE_KEY]: Object.fromEntries([...pageChangeGenerations]
            .filter(([id]) => workspace.tabs.has(id))),
        }));
        await generationWrites;
        await requireCurrentSnapshotCapture(ownedTab, capture);
        publishCurrentSnapshotCapture(ownedTab, capture, () => {
          snapshot.reading.pageMoved ||= snapshotCaptureMoved(capture);
          sendEvent("page.changed", {
            tabId, userSequence: ownedTab.userSequence,
            changeGeneration, changedFrameId: stream.frameId, snapshot,
          });
        });
      } catch (error) {
        if (error.code === "snapshot_superseded") stream.pending = true;
        else if (error.code !== "tab_not_owned") {
          if (error.code === "page_agent_unavailable" || error.code === "page_agent_loading") {
            stream.waitingFrameId = error.details?.frameId ?? stream.frameId;
            if (error.code === "page_agent_unavailable" && stream.waitingFrameId !== 0) readyPageFrames.get(tabId)?.delete(stream.waitingFrameId);
            stream.pending = true;
          }
          sendEvent("page.change_unavailable", {
            tabId, userSequence: ownedTab.userSequence,
            error: {
              code: String(error.code ?? "page_change_read_failed").slice(0, 128),
              message: String(error.message ?? "The changed page could not be read.").slice(0, 1_024),
            },
          });
          if (error.code === "page_agent_unavailable" || error.code === "page_agent_loading") break;
        }
      } finally {
        if (activeSnapshotReads.get(tabId) === capture) activeSnapshotReads.delete(tabId);
        stream.restUntil = performance.now() + (performance.now() - captureStarted) * PASSIVE_CAPTURE_SHARE;
      }
    }
  } finally {
    stream.draining = false;
  }
}

function pageHasArrived(tabId) {
  const top = readyPageFrames.get(tabId)?.get(0);
  if (!top?.documentId) return false;
  const arrival = pageLoads.arrival(tabId, top.documentId, top.url);
  return Boolean(arrival?.by);
}
