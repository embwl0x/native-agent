import { PAGE_CHANGE_STORAGE_KEY, snapshotRoutes, activeSnapshotReads, activeNavigations, pageChangeStreams, pageChangeGenerations, pageSnapshotViews, readyPageFrames, pageLoads, workspace, sendEvent } from "./background.js";
import { validateSnapshotView } from "./protocol.js";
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
  queueCapture(ownedTab.tabId, sender.frameId);
}

export function restorePageChanges(pages) {
  for (const page of pages) {
    const { tabId, userSequence, view } = page ?? {};
    const tab = workspace.tabForId(tabId);
    if (!tab || tab.userSequence !== userSequence) continue;
    const previous = pageSnapshotViews.get(tabId);
    const { scope, maxNodes, maxTextChars } = view ?? previous ?? {};
    const restored = { scope, maxNodes, maxTextChars };
    try {
      validateSnapshotView(restored);
    } catch (error) {
      sendEvent("page.change_unavailable", { tabId, userSequence, error: { code: error.code, message: error.message } });
      continue;
    }
    if (!previous) pageSnapshotViews.set(tabId, restored);
    else if (previous.readCursor) restored.readCursor = previous.readCursor;
    queueCapture(tabId, 0, restored);
  }
}

function queueCapture(tabId, frameId, restoration) {
  let stream = pageChangeStreams.get(tabId);
  if (!stream || stream.tabId !== tabId) {
    stream = { tabId, pending: false, draining: false, frameId };
    pageChangeStreams.set(tabId, stream);
  }
  if (restoration) stream.restoration = restoration;
  stream.frameId = frameId;
  // The newest change notice defines what to capture; a frame that was
  // loading before may since have been removed, so its wait ends here.
  stream.waitingFrameId = undefined;
  stream.pending = true;
  void drainSiteChanges(tabId);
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

function canCapture(tabId, stream) {
  const frames = readyPageFrames.get(tabId);
  return pageChangeStreams.get(tabId) === stream && !activeSnapshotReads.has(tabId) && !activeNavigations.has(tabId)
    && pageHasArrived(tabId) && frames?.has(stream.frameId)
    && (stream.waitingFrameId === undefined || frames.has(stream.waitingFrameId));
}

export async function drainSiteChanges(tabId) {
  const stream = pageChangeStreams.get(tabId);
  if (!stream?.pending || stream.draining) return;
  stream.draining = true;
  try {
    while (stream.pending && canCapture(tabId, stream)) {
      if (siteChangesResting(tabId, stream)) break;
      stream.waitingFrameId = undefined;
      stream.pending = false;
      const restoration = stream.restoration;
      let ownedTab;
      try { ownedTab = await workspace.requireTab(tabId); } catch { continue; }
      if (restoration !== stream.restoration) continue;
      if (!canCapture(tabId, stream)) {
        stream.pending = true;
        break;
      }
      const captureStarted = performance.now();
      const view = restoration ?? pageSnapshotViews.get(ownedTab.tabId) ?? { scope: "page" };
      const payload = { tabId: ownedTab.tabId, expectedUserSequence: ownedTab.userSequence, ...view };
      const capture = beginSnapshotCapture(tabId, { passive: true });
      // A passive read must leave the explicit reader’s control proofs intact.
      for (const [id, route] of snapshotRoutes) {
        if (route.tabId === tabId && route.passive === true) snapshotRoutes.delete(id);
      }
      try {
        const snapshot = await readStructuredSnapshotForCapture(payload, ownedTab, capture);
        await requireCurrentSnapshotCapture(ownedTab, capture);
        if (!pageHasArrived(tabId)) {
          stream.pending = true;
          continue;
        }
        const changeGeneration = (pageChangeGenerations.get(ownedTab.tabId) ?? 0) + 1;
        pageChangeGenerations.set(ownedTab.tabId, changeGeneration);
        generationWrites = generationWrites.catch(() => {}).then(() => chrome.storage.session.set({
          [PAGE_CHANGE_STORAGE_KEY]: Object.fromEntries([...pageChangeGenerations]
            .filter(([id]) => workspace.tabs.has(id))),
        }));
        await generationWrites;
        await requireCurrentSnapshotCapture(ownedTab, capture);
        publishCurrentSnapshotCapture(ownedTab, capture, () => {
          if (pageChangeStreams.get(tabId) !== stream || restoration !== stream.restoration) return;
          if (!pageHasArrived(tabId)) { stream.pending = true; return; }
          snapshot.reading.pageMoved ||= snapshotCaptureMoved(capture);
          if (sendEvent("page.changed", {
            tabId, userSequence: ownedTab.userSequence,
            changeGeneration, changedFrameId: stream.frameId, snapshot,
          })) stream.restoration = undefined;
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
  if (!top?.documentId || pageLoads.leaving({ id: tabId })) return false;
  const arrival = pageLoads.arrival(tabId, top.documentId, top.url);
  return Boolean(arrival?.by);
}
