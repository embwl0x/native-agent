import { ProtocolError } from "./protocol-error.js";
// Blueprint: | `page-evidence.js` | Bounded page snapshots and action receipts for transport |

// Reserve response-envelope headroom within the relay's 1,048,576-byte UTF-8 limit.
export const MAX_SNAPSHOT_RESULT_BYTES = 1_000_000;
export const utf8Encoder = new TextEncoder();
function frameAddressFragment(frameId, fragment) {
  if (!fragment) return undefined;
  return frameId === 0 ? fragment : `frame/${frameId}/${fragment}`;
}

function qualifiedPaths(row, frameId) {
  const result = { ...row };
  for (const key of Object.keys(row)) {
    if (key.endsWith("Path") && typeof row[key] === "string" && row[key]) result[key] = `frame/${frameId}/${row[key]}`;
  }
  return result;
}

function publishedRows(localSnapshots, tabId, documentId, url) {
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
      nodes.push({
        ...qualifiedPaths(localNode, frame.frameId),
        nodeId: globalNodeId,
        addressFragment: frameAddressFragment(frame.frameId, localNode.addressFragment),
        inlineText: (localNode.inlineText ?? []).map(part => qualifiedPaths(part, frame.frameId)),
        ...(localNode.more ? { more: { ...localNode.more, tabId, documentId, readLayer, url,
          frameURL: local.url, frameId: frame.frameId, frameDocumentId: frame.documentId } } : {}),
        parentNodeId: localToGlobal.get(localNode.parentNodeId) ?? null,
        frameId: frame.frameId,
        frameDocumentId: frame.documentId,
        ...(frame.frameId ? { frameOrigin: local.frame?.origin } : {}),
      });
    }
    for (const reason of local.summary?.truncationReasons ?? []) truncationReasons.push(reason);
  }
  return { nodes, routes, truncationReasons };
}

export function assemblePage({ tabId, documentId, payload, topSnapshot, localSnapshots, frames,
  maxNodes, maxTextChars, limits, find, cursorFrame, answers, pageMoved, readMore }) {
  const snapshotId = crypto.randomUUID();
  const { nodes, routes, truncationReasons } = publishedRows(localSnapshots, tabId, documentId, topSnapshot.url);
  if (frames.some(frame => frame.error)) limits.add("frame_unavailable");
  truncationReasons.push(...limits);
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
    readMore: readMore ? { ...readMore, tabId, documentId } : null,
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
  }, routes);
  return { result, routes };
}

function boundSnapshotForTransport(snapshot, routes, byteLimit = MAX_SNAPSHOT_RESULT_BYTES) {
  const encodedBytes = (value) => utf8Encoder.encode(JSON.stringify(value)).byteLength;
  if (encodedBytes(snapshot) <= byteLimit) return snapshot;

  const candidates = snapshot.nodes;
  snapshot.nodes = [];
  snapshot.frames = snapshot.frames.map((frame) => ({ ...frame, nodeCount: 0 }));
  snapshot.summary = {
    ...snapshot.summary,
    nodeCount: 0,
    truncated: true,
    truncationReasons: [...new Set([...snapshot.summary.truncationReasons, "encoded_size_limit"])],
  };
  // Counts grow by at most four digits; reserve accounting margin and measure each retained node once.
  let remainingBytes = byteLimit - encodedBytes(snapshot) - 1_024;
  if (remainingBytes < 0) {
    throw new ProtocolError(
      "snapshot_metadata_too_large",
      "Snapshot metadata exceeds the transport budget; request a smaller text budget or a narrower page view.",
    );
  }
  const retainedIDs = new Set();
  const frameCounts = new Map();
  const retainedOrder = [];
  let sectionKey = null, paragraphKey = null, sectionStart = null, paragraphStart = null, contentCount = 0;
  const byPath = new Map(candidates.map(node => [node.elementPath, node]));
  for (const node of candidates) {
    if (node.inlineProof === true || retainedIDs.has(node.nodeId)) continue;
    const key = `${node.overlay === true}:${node.frameId}:${node.sectionPath ?? ""}`;
    if (key !== sectionKey) { sectionKey = key; sectionStart = { node, count: retainedOrder.length, contentCount }; }
    const block = `${node.frameId}:${node.paragraphPath ?? node.elementPath}`;
    if (block !== paragraphKey) { paragraphKey = block; paragraphStart = { node, count: retainedOrder.length }; }
    const group = new Map([[node.nodeId, node]]);
    for (const part of node.inlineText ?? []) {
      if (!part.elementPath) continue;
      const target = byPath.get(part.elementPath);
      if (!target) throw new ProtocolError("snapshot_link_proof_missing", "An inline link has no action proof in this capture; the incomplete prose was not delivered.");
      if (!retainedIDs.has(target.nodeId)) group.set(target.nodeId, target);
    }
    const cost = [...group.values()].reduce((sum, member) => sum + encodedBytes(member) + 1, 0);
    if (cost > remainingBytes) {
      if (!retainedIDs.size) throw new ProtocolError("snapshot_group_too_large", "This prose and its link proofs exceed the transport window. Read with a smaller max_text_chars budget.");
      const boundary = sectionStart?.contentCount > 0 ? sectionStart : paragraphStart?.count > 0 ? paragraphStart : null;
      const nextNode = boundary?.node ?? node;
      if (boundary) for (const id of retainedOrder.splice(boundary.count)) retainedIDs.delete(id);
      snapshot.readMore = { url: snapshot.url, tabId: snapshot.tabId, documentId: snapshot.documentId,
        frameId: nextNode.frameId, readLayer: nextNode.readLayer, anchor: nextNode.readAnchor,
        frameURL: snapshot.frames.find(frame => frame.frameId === nextNode.frameId)?.url,
        frameDocumentId: nextNode.frameDocumentId,
        position: nextNode.readPosition, textOffset: nextNode.textOffset ?? 0,
        ...(snapshot.reading.viewportObservationId && nextNode.frameId === snapshot.reading.cursor?.frameId
          ? { viewportObservationId: snapshot.reading.viewportObservationId } : {}),
        name: String(nextNode.sectionName || snapshot.title).slice(0, 160) };
      break;
    }
    remainingBytes -= cost;
    for (const member of group.values()) {
      retainedIDs.add(member.nodeId);
      retainedOrder.push(member.nodeId);
    }
    if (!["heading", "landmark", "article"].includes(node.kind) && (node.text || node.name)) contentCount += 1;
  }
  snapshot.nodes = candidates.filter(node => retainedIDs.has(node.nodeId));
  for (const nodeID of routes.keys()) {
    if (!retainedIDs.has(nodeID)) routes.delete(nodeID);
  }
  for (const node of snapshot.nodes) {
    frameCounts.set(node.frameId, (frameCounts.get(node.frameId) ?? 0) + 1);
    if (node.parentNodeId && !retainedIDs.has(node.parentNodeId)) node.parentNodeId = null;
  }
  for (const frame of snapshot.frames) frame.nodeCount = frameCounts.get(frame.frameId) ?? 0;
  snapshot.summary.nodeCount = snapshot.nodes.length;
  snapshot.summary.text = [...snapshot.nodes].sort((a, b) => Number(a.overlay === true) - Number(b.overlay === true))
    .filter(node => !node.inlineProof)
    .map(node => node.text || node.name).filter(Boolean).join("\n").slice(0, snapshot.reading.maxTextChars);
  snapshot.reading.sections = [...new Set(snapshot.nodes.map(node => node.sectionName).filter(Boolean))];
  return snapshot;
}
export function pageActionResult({ actionId, action, ownedTab, payload, startedAt, outcome, verification, detail }) {
  const receipt = {
    id: actionId,
    action,
    tabId: ownedTab.tabId,
    userSequence: ownedTab.userSequence,
    snapshotId: payload.snapshotId ?? null,
    nodeId: payload.nodeId ?? payload.targetNodeId ?? null,
    outcome,
    verification,
    retry: outcome === "outcome_unknown" ? "never_automatic"
      : outcome === "partially_completed" ? "fresh_snapshot_then_remaining_text_only" : "fresh_snapshot_required",
    startedAt,
    completedAt: new Date().toISOString(),
  };
  return { ...detail, tabId: ownedTab.tabId,
    ...(action === "media" ? { url: ownedTab.url, title: ownedTab.title } : {}),
    userSequence: ownedTab.userSequence, outcome, verification, receipt };
}

export function normalizedPageError(response) {
  return {
    code: response?.error?.code ?? "page_action_failed",
    message: response?.error?.message ?? "The structured page action failed.",
  };
}
