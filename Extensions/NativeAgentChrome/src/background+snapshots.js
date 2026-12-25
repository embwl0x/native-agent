import { MAX_SNAPSHOT_RESULT_BYTES, frameAddressFragment, boundSnapshotForTransport } from "./page-evidence.js";
import { tabNotOwnedError } from "./browser-workspace.js";
import { coveredPicture } from "./screen-preview.js";
import { DEFAULT_SNAPSHOT_NODES, DEFAULT_SNAPSHOT_TEXT_CHARS } from "./protocol.js";
import { ProtocolError } from "./protocol-error.js";
import { MAX_SNAPSHOT_FRAMES, LOOK_MAX_PIXELS, LOOK_MAX_JPEG_BYTES, PAGE_VIEW_STORAGE_KEY, snapshotRoutes, activeSnapshotReads, pageDocumentGenerations, pageSnapshotViews, readyPageFrames, pageLoads, workspace, requireActiveRequest, sendEvent } from "./background.js";
import { readIdentityMatches, waitForTabArrival } from "./background+navigation.js";
import { retainCleanup, withDebuggerSession } from "./background+debugger.js";
import { reportPageObservationFailure, sendPageMessage } from "./background+page-reader.js";
import { drainSiteChanges } from "./background+page-changes.js";
// Blueprint: | `background+snapshots.js` | Structured page capture, route publication and invalidation |

let viewWrites = Promise.resolve();

function internalPageRead(tab) {
  if (!/^(chrome|about):/.test(tab.url ?? "")) return null;
  return { tabId: tab.tabId, url: tab.url, title: tab.title, userSequence: tab.userSequence,
    reading: { mode: "none", domAccessible: false, reason: "Chrome allows no reader on its internal pages" } };
}

export async function readStructuredSnapshot(payload, actionId) {
  const start = performance.now();
  payload = { ...payload, scope: payload.scope ?? pageSnapshotViews.get(payload.tabId)?.scope ?? "page" };
  const ownedTab = await workspace.requireForPageAction(payload);
  requireActiveRequest(actionId);
  if (payload.expectedURL && payload.expectedURL !== ownedTab.url) {
    throw new ProtocolError("page_changed", "The address changed before I could read the document.");
  }
  const timings = { arrivalMs: Math.round(performance.now() - start) };
  const internal = internalPageRead(ownedTab);
  if (internal) return internal;
  if (!/^https?:/.test(ownedTab.url ?? "")) {
    return lookAtTab(payload, actionId, { expectedDocumentId: payload.expectedDocumentId, pictureReason: "This Chrome page has no DOM reader; reading the picture Chrome renders." });
  }
  const top = await admitTopDocument(ownedTab.tabId, actionId, payload);
  timings.readerMs = Math.round(performance.now() - start);
  await workspace.requireForPageAction(payload);
  requireActiveRequest(actionId);
  const snapshot = top.kind ? { document: top } : await readDOMSnapshot({ ...payload, expectedDocumentId: top.documentId }, actionId);
  if (snapshot.document && !snapshot.snapshotId) {
    const { kind } = snapshot.document;
    return lookAtTab(payload, actionId, {
      documentKind: kind, expectedDocumentId: snapshot.documentId ?? top.documentId,
      pictureReason: "Reading Chrome's displayed " + kind + " document as a picture." });
  }
  timings.readMs = Math.round(performance.now() - start);
  return { ...snapshot, timings };
}

async function admitTopDocument(tabId, actionId, expected, waitForReader = true) {
  const frame = await chrome.webNavigation.getFrame({ tabId, frameId: 0 });
  if (!frame?.documentId) throw new ProtocolError("page_agent_loading", "Chrome has not identified the current document yet.");
  if (!readIdentityMatches(expected, frame)) {
    throw new ProtocolError("page_changed", "The document changed before I could read it.");
  }
  const admitted = { documentId: frame.documentId, url: frame.url };
  if (readyPageFrames.get(tabId)?.get(0)?.documentId === frame.documentId) return admitted;
  return whileDocumentStands(tabId, frame.documentId, async () => {
    // Chromium's webNavigation filters chrome-extension:// viewer URLs
    // (FrameNavigationState::IsValidUrl). Read the exact top document's
    // contentType instead: Blink's Document::contentType reads its loader MIME
    // even when MimeHandlerView renders a PDF inside an HTML wrapper.
    const contentType = await readDocumentContentType(tabId, frame.documentId);
    if (contentType === "application/pdf") return { ...admitted, kind: "pdf" };
    if (contentType.startsWith("image/")) return { ...admitted, kind: "image" };
    if (!waitForReader) {
      const blocked = pageLoads.blocker(tabId, frame.documentId);
      if (blocked) throw new ProtocolError("page_reader_blocked", blocked);
      throw new ProtocolError("page_agent_loading", "The document reader has not arrived.");
    }
    await waitForTabArrival(tabId, () => workspace.requireForPageAction(expected), actionId, undefined, frame.documentId);
    return admitted;
  });
}

async function whileDocumentStands(tabId, documentId, work) {
  try { return await work(); }
  catch (error) {
    if (error instanceof ProtocolError && error.code !== "page_agent_unavailable") throw error;
    const current = await chrome.webNavigation.getFrame({ tabId, frameId: 0 });
    if (current?.documentId !== documentId) throw new ProtocolError("page_changed", `The document changed while it was being read: ${error.message}`);
    throw error;
  }
}

export async function readTopDocumentReadiness(tabId, actionId, scope = "page", expected = {}) {
  const top = await admitTopDocument(tabId, actionId, expected, false);
  const document = top.kind ? { kind: top.kind } : await whileDocumentStands(tabId, top.documentId,
    () => sendPageMessage(tabId, { type: "nativeagent.page.readiness", actionId, scope }, { documentId: top.documentId }));
  if (!["dom", "image", "pdf"].includes(document?.kind)
    || (document.kind === "dom" && (typeof document.busy !== "boolean"
      || (document.busy && (typeof document.busyReason !== "string" || !document.busyReason))))) {
    throw new ProtocolError("page_document_unavailable", "The current page reader did not return document and busy evidence.");
  }
  const current = await chrome.webNavigation.getFrame({ tabId, frameId: 0 });
  if (current?.documentId !== top.documentId) throw new ProtocolError("page_changed", "The document changed before its readiness was answered.");
  return { document, documentId: top.documentId, url: top.url };
}

export async function readDocumentContentType(tabId, documentId) {
  let evidence;
  try {
    evidence = await chrome.scripting.executeScript({
      target: { tabId, documentIds: [documentId] },
      injectImmediately: true,
      func: () => document.contentType,
    });
  } catch (error) {
    const current = await chrome.webNavigation.getFrame({ tabId, frameId: 0 });
    if (current?.documentId !== documentId) throw new ProtocolError("page_changed", "The document changed while observing its content type.");
    throw new ProtocolError("page_reader_blocked", `Chrome let no reader into this page: ${error.message ?? error}`);
  }
  const mime = evidence.find(result => result.frameId === 0 && result.documentId === documentId);
  if (typeof mime?.result !== "string" || !mime.result) {
    throw new ProtocolError("page_document_unavailable", "Chrome did not return the admitted top document's content type; no reader was selected.");
  }
  return mime.result;
}

function wholeView({ find, cursor }) {
  return !find && (!cursor || Boolean(cursor.viewportObservationId && !cursor.position && !cursor.find));
}

async function readDOMSnapshot(payload, actionId) {
  const ownedTab = await workspace.requireForPageAction(payload);
  const previousView = pageSnapshotViews.get(ownedTab.tabId);
  payload = { ...(!payload.find && previousView?.readCursor ? { readCursor: previousView.readCursor } : {}), ...payload };
  invalidateTabSnapshots(ownedTab.tabId, false);
  requireActiveRequest(actionId);
  const capture = beginSnapshotCapture(ownedTab.tabId, { actionId, readCursor: payload.readCursor });
  try {
    const snapshot = await whileDocumentStands(ownedTab.tabId, payload.expectedDocumentId, () => readStructuredSnapshotForCapture(payload, ownedTab, capture));
    if (!snapshot.snapshotId) return snapshot;
    if (!readIdentityMatches(payload, snapshot)) {
      throw new ProtocolError("page_changed", "The navigation's document changed during capture; no different page was served.");
    }
    await requireCurrentSnapshotCapture(ownedTab, capture);
    const cursor = capture.readCursor && snapshot.reading.cursor;
    if (wholeView(snapshot.reading)) capture.publishedView = {
      maxNodes: payload.maxNodes ?? DEFAULT_SNAPSHOT_NODES, maxTextChars: payload.maxTextChars ?? DEFAULT_SNAPSHOT_TEXT_CHARS,
      scope: payload.scope ?? "page",
      // Keep the scroller, never the point reached by a one-off read-more.
      ...(cursor?.viewportObservationId && !capture.invalidatedFrameIds.has(cursor.frameId)
        && snapshot.reading.viewportObservationId === cursor.viewportObservationId ? { readCursor: {
        url: cursor.url, frameURL: cursor.frameURL, frameId: cursor.frameId,
        tabId: ownedTab.tabId, documentId: snapshot.documentId, readLayer: "content",
        frameDocumentId: cursor.frameDocumentId,
        viewportObservationId: cursor.viewportObservationId,
      } } : {}),
    };
    // A search and a page turn are looks inside the page; what the agent is watching stays the view it had.
    if (capture.publishedView) {
      publishCurrentSnapshotCapture(ownedTab, capture, () => pageSnapshotViews.set(ownedTab.tabId, capture.publishedView));
      await persistPageViews(ownedTab);
    }
    const tab = await chrome.tabs.get(ownedTab.tabId);
    await requireCurrentSnapshotCapture(ownedTab, capture);
    return publishCurrentSnapshotCapture(ownedTab, capture, () => {
      if (payload.expectedURL && tab.url !== payload.expectedURL) throw new ProtocolError("page_changed", "The address changed during capture.");
      snapshot.reading.pageMoved ||= snapshotCaptureMoved(capture);
      const loaded = tab.status === "complete" && !tab.pendingUrl && tab.url === snapshot.url;
      const error = pageLoads.arrival(ownedTab.tabId, snapshot.documentId, snapshot.url)?.error;
      if (error) throw new ProtocolError("navigation_failed", error);
      const arrival = snapshot.reading.arrival;
      if (tab.pendingUrl) snapshot.reading.arrival = { by: null, missing: "Chrome is opening another address." };
      else if (!arrival.by && !arrival.missing) snapshot.reading.arrival = loaded && snapshot.rendering.readyState === "complete"
        ? { by: "document_loaded" } : { by: null, missing: "I haven't seen the main content or the end of loading yet." };
      return { ...snapshot, rendering: { ...snapshot.rendering, loaded } };
    });
  } finally {
    if (activeSnapshotReads.get(ownedTab.tabId) === capture) activeSnapshotReads.delete(ownedTab.tabId);
    void drainSiteChanges(ownedTab.tabId);
  }
}

function canonicalJSON(value) {
  if (Array.isArray(value)) return "[" + value.map(canonicalJSON).join(",") + "]";
  if (value && typeof value === "object") {
    return "{" + Object.keys(value).sort().map(key => JSON.stringify(key) + ":" + canonicalJSON(value[key])).join(",") + "}";
  }
  return JSON.stringify(value) ?? "null";
}

export function persistPageViews(ownedTab) {
  viewWrites = viewWrites.catch(() => {}).then(async () => {
    const views = Object.fromEntries([...pageSnapshotViews].filter(([id]) => workspace.tabs.has(id)));
    const stored = await chrome.storage.session.get(PAGE_VIEW_STORAGE_KEY);
    // Chrome returns stored objects with sorted keys; compare by value, not by key order.
    if (canonicalJSON(stored[PAGE_VIEW_STORAGE_KEY]) === canonicalJSON(views)) return;
    await chrome.storage.session.set({ [PAGE_VIEW_STORAGE_KEY]: views });
  });
  void viewWrites.catch((error) => sendEvent("page.change_unavailable", {
    tabId: ownedTab.tabId, userSequence: ownedTab.userSequence,
    error: { code: "page_view_persistence_failed", message: String(error.message ?? "The page change view could not be retained.").slice(0, 1_024) },
  }));
  return viewWrites;
}

export function beginSnapshotCapture(tabId, properties) {
  cancelSnapshotCapture(tabId);
  if (!pageDocumentGenerations.has(tabId)) pageDocumentGenerations.set(tabId, Symbol());
  const capture = { ...properties, id: crypto.randomUUID(), documentGeneration: pageDocumentGenerations.get(tabId),
    invalidatedFrameIds: new Set(), localSnapshotKeys: new Set(), invalidatedSnapshotKeys: new Set(), invalidationOverflow: false };
  activeSnapshotReads.set(tabId, capture);
  return capture;
}

// The check and publication share one continuation: no commit can run between
// them. Every caller finishes its asynchronous ownership check before entering.
export function publishCurrentSnapshotCapture(ownedTab, capture, publish) {
  requireActiveRequest(capture.actionId);
  if (capture.readerError) throw capture.readerError;
  const current = activeSnapshotReads.get(ownedTab.tabId);
  // Replacement owns the interruption even if its passive read already began.
  // Only a newer capture of this same document makes the interrupted read yield.
  if (pageDocumentGenerations.get(ownedTab.tabId) !== capture.documentGeneration) {
    throw new ProtocolError("snapshot_superseded", "A document change superseded this snapshot capture.", { reason: "document_changed" });
  }
  if (current !== capture) {
    throw new ProtocolError("snapshot_superseded", "A newer read superseded this snapshot capture.", { reason: "newer_read" });
  }
  return publish();
}

export async function requireCurrentSnapshotCapture(ownedTab, capture) {
  await workspace.requireForPageAction({ tabId: ownedTab.tabId, expectedUserSequence: ownedTab.userSequence });
  publishCurrentSnapshotCapture(ownedTab, capture, () => {});
}

export function snapshotCaptureMoved(capture) {
  return capture.invalidatedFrameIds.size > 0 || capture.invalidationOverflow
    || [...capture.localSnapshotKeys].some((key) => capture.invalidatedSnapshotKeys.has(key));
}

async function readFrame(ownedTab, capture, frame, message) {
  const tabId = ownedTab.tabId;
  const documents = new Map();
  let childNonce = null;
  for (let next = frame; ; next = capture.frames.get(next.parentFrameId)) {
    if (!next?.documentId || documents.has(next.frameId)) {
      throw new ProtocolError("frame_unreadable", "Chrome did not identify the complete embedding document chain.");
    }
    if (capture.invalidatedFrameIds.has(next.frameId)) {
      throw new ProtocolError("frame_document_changed", "An embedding document changed during capture.");
    }
    const parentNonce = next.frameId === 0 ? null : crypto.randomUUID();
    documents.set(next.frameId, { documentId: next.documentId, parentNonce, childNonce });
    if (!parentNonce) break;
    childNonce = parentNonce;
  }
  const ports = [];
  const frameReadId = crypto.randomUUID();
  let rejectRead, stopCause;
  const stopped = new Promise((_, reject) => { rejectRead = reject; });
  const stop = cause => { stopCause ??= cause; rejectRead(stopCause); };
  const requireReading = () => { if (stopCause) throw stopCause; };
  capture.embeddingChains.set(frame.frameId, documents);
  capture.frameRead = { documents, stop };
  void stopped.catch(() => {});
  try {
    publishCurrentSnapshotCapture(ownedTab, capture, () => {});
    if (frame.frameId === 0) {
      return await Promise.race([stopped, sendPageMessage(tabId, message, { documentId: frame.documentId }, requireReading)]);
    }
    const ready = [...documents.values()].map(({ documentId, parentNonce, childNonce }) => new Promise((resolve, reject) => {
      const port = chrome.tabs.connect(tabId, { documentId, name: "nativeagent.embedding" });
      ports.push(port);
      port.onDisconnect.addListener(() => {
        const cause = chrome.runtime.lastError?.message ?? "The embedding reader disconnected.";
        stop(new ProtocolError("frame_unreadable", cause));
      });
      port.onMessage.addListener(reply => {
        if (reply.ready === frameReadId) resolve();
        else reject(new ProtocolError("frame_unreadable", "The embedding reader did not acknowledge this read."));
      });
      port.postMessage({ frameReadId, parentNonce, childNonce });
    }));
    await Promise.race([Promise.all(ready), stopped]);
    await Promise.race([stopped, requireCurrentSnapshotCapture(ownedTab, capture)]);
    requireReading();
    return await Promise.race([stopped, sendPageMessage(tabId, { ...message, frameReadId }, { documentId: frame.documentId }, requireReading)]);
  } finally {
    delete capture.frameRead;
    for (const port of ports) port.disconnect();
  }
}

export async function readStructuredSnapshotForCapture(payload, ownedTab, capture) {
  const maxNodes = payload.maxNodes ?? DEFAULT_SNAPSHOT_NODES;
  const maxTextChars = payload.maxTextChars ?? DEFAULT_SNAPSHOT_TEXT_CHARS;
  const discovered = await chrome.webNavigation.getAllFrames({ tabId: ownedTab.tabId });
  await requireCurrentSnapshotCapture(ownedTab, capture);
  const ordered = (discovered ?? []).sort((left, right) => left.frameId - right.frameId);
  capture.frames = new Map(ordered.map(frame => [frame.frameId, frame]));
  capture.embeddingChains = new Map();
  if (!capture.frames.has(0)) throw new ProtocolError("top_frame_unavailable", "The structured page agent is unavailable in the top frame.");
  const documentId = capture.frames.get(0).documentId;
  if (!readIdentityMatches(payload, capture.frames.get(0))) {
    throw new ProtocolError("page_changed", "The document changed before capture.");
  }
  const documentReplaced = payload.readCursor && payload.readCursor.documentId !== documentId;
  if (documentReplaced) payload = { ...payload, readCursor: undefined };
  let pageMoved = Boolean(documentReplaced);
  let find = payload.find ?? payload.readCursor?.find;
  const expectedTopURL = payload.readCursor?.url;
  let cursorFrame = payload.readCursor?.frameId ?? 0;
  if (payload.readCursor && !capture.frames.has(cursorFrame)) {
    pageMoved = true;
    payload = { ...payload, readCursor: undefined };
    cursorFrame = 0;
  }
  if (payload.readCursor && payload.readCursor.frameDocumentId !== capture.frames.get(cursorFrame)?.documentId) {
    pageMoved = true;
    payload = { ...payload, readCursor: { url: payload.readCursor.url,
      tabId: ownedTab.tabId, documentId: payload.readCursor.documentId,
      frameId: cursorFrame, frameDocumentId: capture.frames.get(cursorFrame)?.documentId,
      readLayer: "content", ...(find ? { find } : {}) } };
  }
  const recorded = new Map();
  const localSnapshots = [];
  const answers = [];
  let remainingNodes = maxNodes;
  let remainingText = maxTextChars;
  let topSnapshot = null;
  let finding = find;
  let readMore = null;
  let truncationReasonsForFrames = false;

  let cursorLayer = payload.readCursor?.readLayer ?? "content";
  const held = new Map(), unreadable = new Set();
  // What a frame already answered stands unless the search has ended since or its rows no longer fit what the other frames left.
  function heldLayer(frame, readLayer) {
    const answer = held.get(frame.frameId), layer = answer?.layers[readLayer];
    if (!layer || (layer.reading?.find?.text ?? undefined) !== finding) return null;
    return layer.nodes.length <= remainingNodes && layer.spent.chars <= remainingText
      && layer.spent.bytes <= Math.max(12_000, remainingText) ? layer : null;
  }
  async function askFrame(frame, readLayer, identityOnly) {
    const layers = [readLayer];
    if (readLayer === "content" && !(payload.readCursor && (payload.readCursor.elementOnly || (cursorLayer === "overlay" && frame.frameId < cursorFrame)))) layers.push("overlay");
    const message = {
      type: "nativeagent.page.snapshot",
      actionId: capture.actionId ?? capture.id,
      tabId: ownedTab.tabId,
      userSequence: ownedTab.userSequence,
      passive: capture.passive === true,
      captureId: capture.id, layers, identityOnly: Boolean(identityOnly),
      ...(frame.frameId === 0 && readLayer === "content" && expectedTopURL ? { expectedTopURL, explicitFind: payload.find } : {}),
      maxNodes: remainingNodes,
      maxTextChars: Math.max(1, remainingText),
      scope: payload.scope ?? "page",
      ...(finding ? { find: finding } : {}),
      ...(payload.readCursor && frame.frameId === cursorFrame && layers.includes(cursorLayer) ? { cursorLayer, readCursor: payload.readCursor } : {}),
    };
    const answer = await readFrame(ownedTab, capture, frame, message);
    if (!answer?.document || !answer.layers || (frame.frameId === 0 && readLayer === "content"
      && answer.document.kind === "dom" && !answer.layers.content?.reading?.arrival)) {
      throw new ProtocolError("snapshot_reader_outdated", "This page has an older reader. Reload the page before reading it.");
    }
    if (typeof answer.waited === "boolean") answers.push(answer.waited);
    held.set(frame.frameId, answer);
    return answer;
  }
  function recordFrame(value) {
    const previous = recorded.get(value.frameId);
    if (previous) Object.assign(previous, value, { nodeCount: previous.nodeCount + value.nodeCount,
      accessible: previous.accessible || value.accessible });
    else recorded.set(value.frameId, value);
  }
  layers: for (const readLayer of ["content", "overlay"]) for (const frame of ordered) {
    const identityOnly = frame.frameId === 0 && readLayer === "content" && payload.readCursor
      && (cursorFrame !== 0 || cursorLayer !== "content");
    if (payload.readCursor && !identityOnly && ((cursorLayer === "overlay" && readLayer === "content")
      || (readLayer === cursorLayer && frame.frameId < cursorFrame))) continue;
    if (unreadable.has(frame.frameId)) continue;
    if (recorded.size >= MAX_SNAPSHOT_FRAMES) truncationReasonsForFrames = true;
    if (truncationReasonsForFrames && !frame.documentId) continue;
    if (frame.documentId && (remainingNodes <= 0 || remainingText <= 0 || truncationReasonsForFrames)) {
      readMore = { url: topSnapshot.url, frameURL: frame.url, frameId: frame.frameId, readLayer,
        frameDocumentId: frame.documentId, ...(finding ? { find: finding } : {}), name: "Embedded page" };
      break layers;
    }
    await requireCurrentSnapshotCapture(ownedTab, capture);
    if (!frame.documentId) {
      const error = { code: "frame_document_unavailable", message: "Chrome supplied no identity for this frame's document." };
      if (frame.frameId === 0 || payload.readCursor?.frameId === frame.frameId) throw new ProtocolError(error.code, error.message);
      unreadable.add(frame.frameId);
      recordFrame({ frameId: frame.frameId, parentFrameId: frame.parentFrameId, url: frame.url ?? "", name: "",
        accessible: false, nodeCount: 0, error });
      continue;
    }
    let local, restarted = false;
    try {
      if (capture.invalidatedFrameIds.has(frame.frameId)) {
        throw new ProtocolError("frame_document_changed", "This embedded document changed during capture; its siblings were retained.");
      }
      if ((capture.passive || frame.frameId === 0) && /^https?:/.test(frame.url ?? "")) {
        const ready = readyPageFrames.get(ownedTab.tabId)?.get(frame.frameId);
        if (!ready || ready.documentId !== frame.documentId) {
          throw new ProtocolError("page_agent_loading", "This frame has not reported readiness for its current document.", { frameId: frame.frameId });
        }
      }
      local = heldLayer(frame, readLayer);
      if (!local) {
        const answer = await askFrame(frame, readLayer, identityOnly);
        restarted = answer.restarted === true;
        if (frame.frameId === 0 && !answer.layers[readLayer] && answer.document.kind !== "dom") {
          return { document: answer.document, documentId: frame.documentId };
        }
        local = answer.layers[readLayer];
      }
    } catch (error) {
      if (frame.frameId === 0) {
        error.details = { ...error.details, frameId: frame.frameId };
        throw error;
      }
      await requireCurrentSnapshotCapture(ownedTab, capture);
      if (payload.readCursor?.textOffset !== undefined && frame.frameId === cursorFrame) throw error;
      unreadable.add(frame.frameId);
      recordFrame({
        frameId: frame.frameId,
        parentFrameId: frame.parentFrameId,
        url: frame.url ?? "",
        name: "",
        accessible: false,
        nodeCount: 0,
        error: { code: error.code ?? "frame_unavailable", message: error.message },
      });
      continue;
    }
    capture.localSnapshotKeys.add(JSON.stringify([frame.frameId, local.snapshotId]));
    await requireCurrentSnapshotCapture(ownedTab, capture);
    const nodes = Array.isArray(local.nodes) ? local.nodes : [];
    const text = String(local.summary?.text ?? "").slice(0, remainingText);
    remainingNodes -= nodes.length;
    remainingText -= text.length;
    if (frame.frameId === 0 && readLayer === "content") topSnapshot = local;
    if (frame.frameId === 0 && local.url !== topSnapshot?.url) pageMoved = true;
    if (restarted) {
      pageMoved = true;
      payload = { ...payload, readCursor: undefined };
      cursorFrame = 0;
      cursorLayer = "content";
      find = finding = payload.find;
    }
    if (identityOnly && !restarted) {
      remainingNodes += nodes.length; remainingText += text.length;
      continue;
    }
    // An identity-only top capture above cannot consume the pending search.
    if (local.reading?.find?.matched === true) finding = undefined;
    localSnapshots.push({ frame, local, readLayer });
    recordFrame({
      frameId: frame.frameId,
      parentFrameId: frame.parentFrameId,
      url: local.frame?.url ?? frame.url ?? "",
      name: local.frame?.name ?? "",
      accessible: true,
      nodeCount: nodes.length,
    });
    // A control continuation reads only that control, including in an inner
    // frame. Its own folded content must not replay the rest of the document.
    if (payload.readCursor?.elementOnly === true && frame.frameId === cursorFrame && readLayer === cursorLayer) break layers;
    if (local.readMore) {
      readMore = { ...local.readMore, readLayer, url: topSnapshot?.url ?? local.url, frameURL: local.url,
        frameId: frame.frameId, frameDocumentId: frame.documentId };
      break layers;
    }
  }

  const frames = [...recorded.values()];
  const snapshotId = crypto.randomUUID();
  const nodes = [];
  const routes = new Map();
  const truncationReasons = [];
  for (const { frame, local, readLayer } of localSnapshots) {
    const localToGlobal = new Map();
    for (const localNode of local.nodes ?? []) {
      const globalNodeId = `n${routes.size + 1}`;
      localToGlobal.set(localNode.nodeId, globalNodeId);
      routes.set(globalNodeId, {
        frameId: frame.frameId,
        documentId: frame.documentId,
        localSnapshotId: local.snapshotId,
        localNodeId: localNode.nodeId,
      });
    }
    for (const localNode of local.nodes ?? []) {
      const globalNodeId = localToGlobal.get(localNode.nodeId);
      nodes.push({
        ...localNode,
        nodeId: globalNodeId,
        addressFragment: frameAddressFragment(frame.frameId, localNode.addressFragment),
        ...(typeof localNode.elementPath === "string" && localNode.elementPath
          ? { elementPath: `frame/${frame.frameId}/${localNode.elementPath}` } : {}),
        inlineText: (localNode.inlineText ?? []).map(part => ({ ...part,
          ...(part.elementPath ? { elementPath: `frame/${frame.frameId}/${part.elementPath}` } : {}) })),
        ...(localNode.more ? { more: { ...localNode.more, tabId: ownedTab.tabId, documentId, readLayer, url: topSnapshot.url,
          frameURL: local.url, frameId: frame.frameId, frameDocumentId: frame.documentId } } : {}),
        parentNodeId: localToGlobal.get(localNode.parentNodeId) ?? null,
        frameId: frame.frameId,
        frameDocumentId: frame.documentId,
        ...(frame.frameId ? { frameOrigin: local.frame?.origin } : {}),
      });
    }
    for (const reason of local.summary?.truncationReasons ?? []) truncationReasons.push(reason);
  }
  if (truncationReasonsForFrames) truncationReasons.push("frame_limit");
  if (frames.some((frame) => frame.error)) truncationReasons.push("frame_unavailable");
  if (remainingNodes <= 0) truncationReasons.push("node_limit");
  if (remainingText <= 0) truncationReasons.push("text_limit");
  const joinedSummary = nodes.filter(node => !node.inlineProof).map(node => node.text || node.name).filter(Boolean).join("\n");
  if (joinedSummary.length > maxTextChars) truncationReasons.push("text_limit");
  const summaryText = joinedSummary.slice(0, maxTextChars);
  const { frame: _topFrameMetadata, spent: _spent, ...topPage } = topSnapshot;
  const result = boundSnapshotForTransport({
    ...topPage,
    access: topPage.access ?? (summaryText.length < 600 ? localSnapshots.find(({ local }) => local.access)?.local.access : null) ?? null,
    snapshotId,
    documentId,
    reading: {
      scope: payload.scope ?? "page",
      arrival: topSnapshot.reading.arrival,
      mainContentAvailable: localSnapshots.some(({ local }) => local.reading?.mainContentAvailable === true),
      sections: [...new Set(localSnapshots.flatMap(({ local }) => local.reading?.sections ?? []))],
      maxNodes,
      maxTextChars,
      transportByteLimit: MAX_SNAPSHOT_RESULT_BYTES,
      cursor: payload.readCursor ?? null,
      ...(find ? { find: {
        text: find,
        matched: localSnapshots.some(({ local }) => local.reading?.find?.matched === true),
        walkLimited: localSnapshots.some(({ local }) => local.reading?.find?.walkLimited === true),
      } } : {}),
      ...(answers.length ? { waited: answers.every(Boolean) } : {}),
      fromViewport: true,
      pageMoved: pageMoved || localSnapshots.some(({ local }) => local.reading?.pageMoved === true),
      viewportObservationId: localSnapshots.find(({ frame }) => frame.frameId === cursorFrame)?.local.reading?.viewportObservationId ?? null,
      ...(payload.readCursor?.viewportObservationId ? {
        viewportChanged: localSnapshots.find(({ frame }) => frame.frameId === cursorFrame)?.local.reading?.viewportChanged ?? null,
      } : {}),
    },
    nodes,
    readMore: readMore ? { ...readMore, tabId: ownedTab.tabId, documentId } : null,
    frames,
    summary: {
      text: summaryText,
      nodeCount: nodes.length,
      truncated: truncationReasons.length > 0 || frames.some((frame) => !frame.accessible),
      truncationReasons: [...new Set(truncationReasons)],
      gaps: [...frames.filter(frame => frame.error).map(frame => ({ frameId: frame.frameId, url: frame.url, ...frame.error })),
        ...localSnapshots.flatMap(({ frame, local }) => {
          const gaps = local.summary?.gaps;
          const unidentified = evidence => ({ frameId: frame.frameId, url: frame.url, evidence });
          if (!Array.isArray(gaps)) return [unidentified(gaps)];
          return gaps.map(gap => gap && typeof gap === "object" && !Array.isArray(gap)
            ? { ...gap, frameId: frame.frameId, url: frame.url } : unidentified(gap));
        })],
    },
  }, routes, MAX_SNAPSHOT_RESULT_BYTES);
  await requireCurrentSnapshotCapture(ownedTab, capture);
  return publishCurrentSnapshotCapture(ownedTab, capture, () => {
    result.reading.pageMoved ||= snapshotCaptureMoved(capture);
    // A moved page is readable evidence, but an invalidated node is still no
    // authority to act. Mutation notices before route publication count too.
    for (const [id, route] of [...routes]) {
      const key = JSON.stringify([route.frameId, route.localSnapshotId]);
      if (capture.invalidatedFrameIds.has(route.frameId) || capture.invalidationOverflow || (capture.invalidatedSnapshotKeys.has(key)
        && !capture.retainedNavigationNodes?.get(key)?.includes(route.localNodeId))) routes.delete(id);
    }
    snapshotRoutes.set(snapshotId, {
      tabId: ownedTab.tabId,
      userSequence: ownedTab.userSequence,
      passive: capture.passive === true,
      routes,
    });
    return result;
  });
}

export async function lookAtTab(payload, actionId, { pictureReason, documentKind, expectedDocumentId } = {}) {
  const ownedTab = await workspace.requireForPageAction(payload);
  requireActiveRequest(actionId);
  const internal = internalPageRead(ownedTab);
  if (internal) return internal;
  const frame = await chrome.webNavigation.getFrame({ tabId: ownedTab.tabId, frameId: 0 });
  const documentId = expectedDocumentId ?? frame?.documentId;
  const admit = async () => {
    await workspace.requireForPageAction({ ...payload, expectedUserSequence: ownedTab.userSequence });
    const current = await chrome.webNavigation.getFrame({ tabId: ownedTab.tabId, frameId: 0 });
    requireActiveRequest(actionId);
    const tab = workspace.tabForId(ownedTab.tabId);
    if (tab?.userSequence !== ownedTab.userSequence) throw tabNotOwnedError(ownedTab.tabId, "ownership_changed");
    if (!documentId || current?.documentId !== documentId) throw new ProtocolError("page_changed", "The exact picture document changed.");
    return tab;
  };
  const settlement = await withDebuggerSession(ownedTab.tabId, admit, target => coveredPicture(ownedTab.tabId, target, async () => {
    try {
      // The picture is bounded where it is taken: the visible viewport, scaled so
      // its long side is at most LOOK_MAX_PIXELS device pixels (what the image
      // slot shows anyway), so a Retina tab is not refused for its size.
      await admit();
      const { cssVisualViewport: viewport } = await chrome.debugger.sendCommand(target(), "Page.getLayoutMetrics");
      await admit();
      const { result: ratio } = await chrome.debugger.sendCommand(target(), "Runtime.evaluate",
        { expression: "window.devicePixelRatio", returnByValue: true });
      const dpr = Number(ratio?.value) > 0 ? Number(ratio.value) : 1;
      const width = Math.max(1, Math.round(viewport?.clientWidth ?? 0));
      const height = Math.max(1, Math.round(viewport?.clientHeight ?? 0));
      const scale = Math.min(1, LOOK_MAX_PIXELS / (Math.max(width, height) * dpr));
      await admit();
      const capture = await chrome.debugger.sendCommand(target(), "Page.captureScreenshot", {
        format: "jpeg", quality: 85, fromSurface: true,
        clip: { x: viewport?.pageX ?? 0, y: viewport?.pageY ?? 0, width, height, scale },
      });
      if (typeof capture?.data !== "string" || !capture.data.length) throw new Error("No picture data.");
      return { data: capture.data, type: "image/jpeg", extent: { width, height } };
    } catch (error) {
      if (error instanceof ProtocolError) throw error;
      throw new ProtocolError("tab_not_painted", "Chrome did not render this hidden tab for a picture. Nothing was changed; the tab was not activated.");
    }
  }, { quality: 0.85 }));
  const { value: picture, cleanupError } = settlement;
  try {
    if (picture.data.length * 3 / 4 > LOOK_MAX_JPEG_BYTES) {
      throw new ProtocolError("picture_too_large", "Chrome's picture exceeds the image slot's 8 MiB; it was not delivered. Nothing was changed; the tab was not activated.");
    }
    // A picture captured while the user took this tab is never delivered.
    const tab = await admit();
    return { tabId: tab.tabId, url: tab.url, title: tab.title,
      userSequence: tab.userSequence, ...picture,
      ...(cleanupError ? { cleanupError } : {}),
      ...(documentKind ? { document: { kind: documentKind, status: "unread" } } : {}),
      ...(pictureReason ? { reading: { mode: "picture", reason: pictureReason, domAccessible: false } } : {}) };
  } catch (error) { throw retainCleanup(error, cleanupError); }
}

export function requireSnapshotRoute(ownedTab, payload) {
  const snapshot = snapshotRoutes.get(payload.snapshotId);
  if (!snapshot || snapshot.tabId !== ownedTab.tabId
      || snapshot.userSequence !== ownedTab.userSequence) {
    throw new ProtocolError("snapshot_stale", "The page changed after this snapshot was captured.");
  }
  const route = snapshot.routes.get(payload.nodeId);
  if (!route) throw new ProtocolError("node_stale", "The snapshot node is no longer available.");
  return route;
}

function invalidatePageBaseline(tabId) {
  // Advancing an existing generation also fences a frame whose reply has not
  // arrived yet (and therefore has no local snapshot key to invalidate).
  if (pageDocumentGenerations.has(tabId)) pageDocumentGenerations.set(tabId, Symbol());
  sendEvent("page.invalidated", { tabId });
}

export function invalidateTabSnapshots(tabId, invalidateBaseline) {
  // The app owns subscription baselines too, including same-URL reloads.
  // An explicit read replaces routes but publishes its own fresh baseline.
  if (invalidateBaseline) invalidatePageBaseline(tabId);
  cancelSnapshotCapture(tabId);
  activeSnapshotReads.delete(tabId);
  for (const [snapshotId, snapshot] of snapshotRoutes) {
    if (snapshot.tabId === tabId && (invalidateBaseline || !snapshot.holdsForm)) snapshotRoutes.delete(snapshotId);
  }
}

function cancelSnapshotCapture(tabId) {
  const capture = activeSnapshotReads.get(tabId);
  capture?.frameRead?.stop(new ProtocolError("snapshot_superseded", "The snapshot capture was superseded."));
  if (capture) void chrome.tabs.sendMessage(tabId, { type: "nativeagent.page.action.cancel",
    requestId: capture.actionId ?? capture.id }).catch(error => reportPageObservationFailure(tabId, error));
}

export function invalidateSubframeSnapshots(tabId, frameId) {
  sendEvent("page.frame_invalidated", { tabId, frameId });
  const capture = activeSnapshotReads.get(tabId);
  if (capture) {
    capture.invalidatedFrameIds.add(frameId);
    if (capture.frameRead?.documents.has(frameId)) {
      capture.frameRead.stop(new ProtocolError("frame_document_changed", "An embedding document changed during capture."));
    }
    for (const [child, documents] of capture.embeddingChains ?? []) {
      if (documents.has(frameId)) capture.invalidatedFrameIds.add(child);
    }
  }
  for (const snapshot of snapshotRoutes.values()) {
    if (snapshot.tabId !== tabId) continue;
    for (const [nodeId, route] of [...snapshot.routes]) {
      if (route.frameId === frameId || capture?.invalidatedFrameIds.has(route.frameId)) snapshot.routes.delete(nodeId);
    }
  }
}

export function invalidateFrameSnapshots(tabId, frameId, localSnapshotIds, retainedNavigationNodes) {
  const invalidated = new Set(Array.isArray(localSnapshotIds) ? localSnapshotIds : []);
  const capture = activeSnapshotReads.get(tabId);
  if (capture) {
    for (const id of invalidated) {
      if (capture.invalidatedSnapshotKeys.size >= MAX_SNAPSHOT_FRAMES * 2) {
        capture.invalidationOverflow = true;
        break;
      }
      capture.invalidatedSnapshotKeys.add(JSON.stringify([frameId, id]));
      capture.retainedNavigationNodes ??= new Map();
      capture.retainedNavigationNodes.set(JSON.stringify([frameId, id]), retainedNavigationNodes?.[id] ?? []);
    }
  }
  for (const snapshot of snapshotRoutes.values()) {
    if (snapshot.tabId !== tabId) continue;
    for (const [nodeId, route] of snapshot.routes) {
      if (route.frameId !== frameId || !invalidated.has(route.localSnapshotId)) continue;
      const allowed = retainedNavigationNodes?.[route.localSnapshotId];
      if (!Array.isArray(allowed) || !allowed.includes(route.localNodeId)) snapshot.routes.delete(nodeId);
    }
  }
}
