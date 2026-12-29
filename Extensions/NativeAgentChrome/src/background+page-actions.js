import { MAX_SNAPSHOT_RESULT_BYTES, pageActionResult, normalizedPageError } from "./page-evidence.js";
import { ProtocolError } from "./protocol-error.js";
import { trustedKeyEvents, typesText } from "./trusted-key-events.js";
import { activePageActions, registerWait, snapshotRoutes, workspace, requireActiveRequest } from "./background.js";
import { sendPageMessage } from "./background+page-reader.js";
import { requireSnapshotRoute } from "./background+snapshots.js";
import { withDebuggerSession } from "./background+debugger.js";
import { watchAct, whatFollowed, documentReplaced } from "./background+act-watch.js";
// Blueprint: | `background+page-actions.js` | Routed page actions, trusted input and settlement |

const trustedInputs = new Map();

function aim({ byName, near, exact }) {
  return { byName, near, exact };
}

async function requireEmbedding(payload, route, actionId) {
  const snapshot = snapshotRoutes.get(payload.snapshotId);
  if (snapshot?.holdsForm) return;
  const chain = snapshot?.embeddingChains.get(route.frameId);
  if (!chain?.has(0)) throw new ProtocolError("snapshot_stale", "The embedding documents are no longer held.");
  const message = { type: "nativeagent.page.embedding.check", actionId, captureId: snapshot.captureId };
  await Promise.all([...chain].filter(([frame]) => frame !== route.frameId).map(async ([, { documentId }]) => {
    const result = await sendPageMessage(payload.tabId, message, { documentId });
    if (!result?.current) throw new ProtocolError("snapshot_stale", "The page containing this control changed.");
  }));
}

export async function holdForm(payload, actionId) {
  const ownedTab = await workspace.requireForPageAction(payload);
  requireActiveRequest(actionId);
  const route = { frameId: payload.frameId, documentId: payload.documentId };
  if (await documentReplaced(ownedTab.tabId, route)) {
    throw new ProtocolError("page_changed", "The page that was read has been replaced; nothing was sent.");
  }
  requireActiveRequest(actionId);
  let committed = false;
  try {
    let response;
    try {
      response = await chrome.tabs.sendMessage(ownedTab.tabId, { type: "nativeagent.page.form.hold", tabId: ownedTab.tabId, actionId,
        userSequence: ownedTab.userSequence, replyBytes: MAX_SNAPSHOT_RESULT_BYTES, holdId: payload.holdId, fields: payload.fields, submit: payload.submit }, { documentId: route.documentId });
    } catch { throw new ProtocolError("page_agent_unavailable", "The page reader that showed these fields is gone; nothing was sent."); }
    if (!response?.ok) {
      const error = normalizedPageError(response);
      throw new ProtocolError(error.code, error.message);
    }
    await workspace.requireForPageAction(payload);
    const { result } = response;
    requireActiveRequest(actionId);
    if (result.held) {
      snapshotRoutes.set(payload.holdId, { tabId: ownedTab.tabId, userSequence: ownedTab.userSequence, passive: false, holdsForm: true,
        routes: new Map(result.controls.map(({ id }) => [id, { ...route, localSnapshotId: payload.holdId, localNodeId: id }])) });
      committed = true;
    }
    return { ...result, tabId: ownedTab.tabId, userSequence: ownedTab.userSequence };
  } finally {
    if (!committed) await releaseForm(payload);
  }
}

export async function releaseForm({ tabId, holdId }) {
  snapshotRoutes.delete(holdId);
  await chrome.tabs.sendMessage(tabId, { type: "nativeagent.page.form.release", holdId }).catch(() => {});
  return { tabId, released: true };
}

export function releaseHeldForms() {
  for (const [holdId, { tabId, holdsForm }] of snapshotRoutes) if (holdsForm) void releaseForm({ tabId, holdId });
}

export async function clickSnapshotNode(payload, actionId) {
  if (payload.button !== undefined && payload.button !== "left") {
    throw new ProtocolError("button_not_supported", "Structured page clicks currently support the left button only.");
  }
  return mutateRoutedNode(payload, actionId, "click", "nativeagent.page.click", { button: payload.button ?? "left", onlyInside: payload.onlyInside });
}

export async function fillSnapshotNode(payload, actionId) {
  return trustedInput(payload, actionId, "fill");
}

export async function typeIntoSnapshotNode(payload, actionId) {
  return trustedInput(payload, actionId, "type");
}

export async function selectSnapshotNode(payload, actionId) {
  return mutateRoutedNode(payload, actionId, "select", "nativeagent.page.select", { values: payload.values });
}

export async function keypressSnapshotNode(payload, actionId) {
  return trustedInput(payload, actionId, "keypress");
}

async function trustedInput(payload, actionId, action) {
  const ownedTab = await workspace.requireForPageAction(payload);
  const route = requireSnapshotRoute(ownedTab, payload);
  if (!route.documentId) throw new ProtocolError("snapshot_stale", "Read the exact document before sending input.");
  if (trustedInputs.has(ownedTab.tabId)) throw new ProtocolError("input_busy", "Another input action is still settling on this tab.");
  trustedInputs.set(ownedTab.tabId, actionId);
  activePageActions.set(actionId, ownedTab.tabId);
  const startedAt = new Date().toISOString(), deadline = Date.now() + 20_000;
  const requested = action === "fill" ? payload.value : action === "type" ? payload.text : "";
  let dispatchedText = "", acknowledgedText = "", inputMode = "chrome_trusted", effectDispatched = false, prepared = false, arrived = false, acknowledged = false, detail = {}, failure, cleanupError, keyReleaseError;
  const pressed = new Set();
  const act = action === "keypress" ? watchAct(ownedTab, route, actionId) : null;
  const page = async (operation, extra = {}) => {
    if (route.frameId && action !== "type" && ["prepare", "check"].includes(operation)) await requireEmbedding(payload, route, actionId);
    const response = await chrome.tabs.sendMessage(ownedTab.tabId, {
      type: "nativeagent.page.input." + operation, actionId, action,
      tabId: ownedTab.tabId, userSequence: ownedTab.userSequence,
      snapshotId: route.localSnapshotId, nodeId: route.localNodeId, ...aim(payload), ...extra,
    }, { documentId: route.documentId });
    if (!response?.ok) throw new ProtocolError(response?.error?.code ?? "input_reply_lost",
      response?.error?.message ?? "The exact input document did not acknowledge the operation.");
    return response.result;
  };
  const admit = async (settling = false, dispatch = () => {}) => {
    await workspace.requireForPageAction(payload);
    // Finish custody/attach/focus waits before the final identity read. An
    // input dispatch runs in this continuation: no await may follow this read.
    const frame = await chrome.webNavigation.getFrame({ tabId: ownedTab.tabId, frameId: route.frameId });
    // Revocation events can run during getFrame; read the workspace owner's
    // current sequence synchronously rather than starting another custody wait.
    if (workspace.tabForId(ownedTab.tabId)?.userSequence !== ownedTab.userSequence) {
      throw new ProtocolError("tab_not_owned", "The tab's custody ended during input admission; no further input was sent.");
    }
    if (!settling) requireActiveRequest(actionId);
    if (frame?.documentId !== route.documentId) throw new ProtocolError("page_changed", "The admitted input document changed; no further input was sent.");
    if (!settling && Date.now() >= deadline) throw new ProtocolError("execution_deadline", "The input deadline ended; inspect the retained text before continuing.");
    return dispatch();
  };
  try {
    await admit();
    prepared = true;
    detail = await page("prepare", { value: payload.value, key: payload.key, onlyInside: payload.onlyInside });
    if (detail.mode === "atomic") {
      if (route.frameId) await requireEmbedding(payload, route, actionId);
      inputMode = "native_value";
      detail = await admit(false, () => {
        effectDispatched = true;
        return page("atomic", { value: payload.value });
      });
      if (detail.filled) acknowledgedText = requested;
    }
    else {
      const settlement = await withDebuggerSession(ownedTab.tabId, admit, async debuggerTarget => {
        // Every Input.* command, including key-up settlement, goes through this
        // owner. Nothing suspends between final admission and dispatch.
        const sendInput = (method, event, { settling = false, onDispatch = () => {} } = {}) => admit(settling, () => {
          const target = debuggerTarget();
          effectDispatched = true;
          onDispatch();
          return chrome.debugger.sendCommand(target, method, event);
        });
        await admit();
        debuggerTarget();
        const focused = await page("focus");
        const press = async (key, place = {}) => {
          const spec = trustedKeyEvents(key);
          let downDispatched = false, pressFailure;
          try {
            await page("check", { expectedKeydown: spec.expectedKeydown, ...place });
            await sendInput("Input.dispatchKeyEvent", spec.events[0], { onDispatch: () => { downDispatched = true; pressed.add(key); } });
            acknowledged = true;
          } catch (error) { pressFailure = error; }
          finally {
            // Stop ends text/default work, never the release of a key already
            // sent. Release only in the same document under current custody.
            if (downDispatched) try {
              await page("keyup");
              await sendInput("Input.dispatchKeyEvent", spec.events.at(-1), { settling: true });
            } catch (error) {
              keyReleaseError = { code: error.code ?? "key_release_failed", message: String(error.message ?? error) };
              if (!pressFailure) pressFailure = error;
            }
          }
          if (pressFailure) throw pressFailure;
        };
        if (action === "keypress") await press(payload.key);
        else {
          if (focused.selection === "native_selection") await press(action === "fill" ? "Meta+A" : "Meta+ArrowRight");
          if (action === "fill" && requested === "") await press("Backspace", { sentText: "" });
          else {
            const chunks = action === "type" && payload.delayMs > 0 ? Array.from(requested) : [requested];
            for (let index = 0; index < chunks.length; index++) {
              if (!chunks[index]) continue;
              await page("check", { sentText: acknowledgedText });
              await sendInput("Input.insertText", { text: chunks[index] }, { onDispatch: () => { dispatchedText += chunks[index]; } });
              acknowledgedText = dispatchedText;
              if (index + 1 < chunks.length && payload.delayMs > 0) await waitInputDelay(payload.delayMs, actionId);
            }
          }
        }
      }, { focus: true });
      cleanupError = settlement.cleanupError;
    }
  } catch (error) {
    failure = { code: error.code ?? "trusted_input_failed", message: String(error.message ?? error) };
    cleanupError = error.details?.cleanupError;
  } finally {
    arrived = action === "keypress" ? pressed.has(payload.key)
      : dispatchedText !== "" || (requested === "" && (action === "type" || pressed.has("Backspace")));
    const left = act !== null && arrived && await documentReplaced(ownedTab.tabId, route);
    if (left) {
      if (acknowledged) failure = undefined;
      detail = { mode: "keyboard", landed: "page_left", key: payload.key,
        ...(acknowledged ? { outcome: "succeeded", verification: "page_acknowledged" } : { outcome: "outcome_unknown", verification: "outcome_unknown" }) };
    } else if (inputMode === "native_value" && failure) {
      detail = { mode: "atomic", landed: effectDispatched ? "unknown" : "not_sent",
        verification: effectDispatched ? "outcome_unknown" : "not_verified" };
    } else if (detail.mode === "keyboard") {
      try { detail = await page("readback", { sentText: dispatchedText, arrived, key: payload.key }); }
      catch (error) { detail = { outcome: "outcome_unknown", verification: "outcome_unknown",
        readbackError: { code: error.code ?? "input_readback_unavailable", message: String(error.message ?? error) } }; }
    }
    if (act && (left || detail.outcome === "succeeded")) {
      detail = { ...detail, ...await whatFollowed(act, detail) };
    }
    if (prepared && !left) {
      try { await page("release"); }
      catch (error) { detail.targetReleaseError = { code: "input_target_release_failed", message: String(error.message ?? error) }; }
    }
    trustedInputs.delete(ownedTab.tabId);
  }
  const completed = !failure && detail.outcome === "succeeded";
  const settled = dispatchedText === acknowledgedText;
  const partial = failure && action === "type" && settled && acknowledgedText !== "" && acknowledgedText !== requested && detail.outcome === "succeeded";
  const seen = !failure || (settled && detail.outcome === "value_mismatch");
  const keyKnown = detail.key !== undefined || (action === "keypress" && !typesText(payload.key));
  const outcome = partial ? "partially_completed" : seen ? detail.outcome : effectDispatched ? "outcome_unknown" : "refused";
  return pageActionResult({ actionId, action, ownedTab, payload, startedAt,
    outcome, verification: partial ? "page_acknowledged" : seen ? detail.verification : effectDispatched ? "outcome_unknown" : "not_verified",
    detail: { landed: effectDispatched ? "unknown" : "not_sent", ...detail, snapshotId: payload.snapshotId, nodeId: payload.nodeId, frameId: route.frameId,
      input: inputMode, completed, dispatched: effectDispatched,
      sent: inputMode === "native_value" ? detail.filled ?? effectDispatched : arrived && dispatchedText === requested,
      ...(action === "keypress" ? (keyKnown ? { key: payload.key } : { keyWithheld: true }) : { characterCount: Array.from(acknowledgedText).length,
        requestedCharacterCount: Array.from(requested).length, nextUTF16Offset: acknowledgedText.length,
        characterUnit: "unicode_code_point" }),
      ...(failure ? { error: failure } : {}), ...(keyReleaseError ? { keyReleaseError } : {}),
      ...(cleanupError ? { cleanupError } : {}) } });
}

function waitInputDelay(milliseconds, actionId) {
  return new Promise((resolve, reject) => {
    const finish = error => {
      clearTimeout(timer);
      release();
      if (error) reject(error); else resolve();
    };
    const release = registerWait(actionId, finish);
    const timer = setTimeout(() => finish(), milliseconds);
  });
}

export async function setCheckedSnapshotNode(payload, actionId) {
  return mutateRoutedNode(payload, actionId, "set_checked", "nativeagent.page.set_checked", { checked: payload.checked });
}

export async function doubleClickSnapshotNode(payload, actionId) {
  return mutateRoutedNode(payload, actionId, "double_click", "nativeagent.page.double_click", { onlyInside: payload.onlyInside });
}

async function mutateRoutedNode(payload, actionId, action, type, extra) {
  const ownedTab = await workspace.requireForPageAction(payload);
  const route = requireSnapshotRoute(ownedTab, payload);
  if (route.frameId && ["click", "select"].includes(action)) await requireEmbedding(payload, route, actionId);
  return performSnapshotMutation({
    ownedTab, route, payload, actionId, action,
    pageMessage: {
      type,
      snapshotId: route.localSnapshotId,
      nodeId: route.localNodeId,
      ...aim(payload), ...extra,
    },
  });
}

export async function dragSnapshotNode(payload, actionId) {
  const ownedTab = await workspace.requireForPageAction(payload);
  const route = requireSnapshotRoute(ownedTab, payload);
  const target = requireSnapshotRoute(ownedTab, { ...payload, nodeId: payload.targetNodeId });
  if (route.frameId !== target.frameId || route.localSnapshotId !== target.localSnapshotId) {
    throw new ProtocolError("cross_frame_drag_unsupported", "Drag source and target must be in the same observed frame.");
  }
  return performSnapshotMutation({
    ownedTab, route, payload, actionId, action: "drag",
    pageMessage: { type: "nativeagent.page.drag", snapshotId: route.localSnapshotId,
      nodeId: route.localNodeId, targetNodeId: target.localNodeId },
  });
}

export async function performSnapshotMutation({ ownedTab, route, payload, actionId, action, pageMessage }) {
  const startedAt = new Date().toISOString();
  let response;
  await workspace.requireForPageAction(payload);
  requireActiveRequest(actionId);
  const click = action === "click" || action === "double_click";
  const act = click ? watchAct(ownedTab, route, actionId) : null;
  try {
    response = await chrome.tabs.sendMessage(ownedTab.tabId, { ...pageMessage, tabId: ownedTab.tabId, userSequence: ownedTab.userSequence, actionId },
      route.documentId ? { documentId: route.documentId } : { frameId: route.frameId });
  } catch (failure) {
    if (String(failure?.message).includes("Receiving end does not exist")) {
      return pageActionResult({
        actionId, action, ownedTab, payload, startedAt,
        outcome: "refused", verification: "not_verified",
        detail: { error: { code: "page_agent_unavailable", message: "No page reader was there to receive the action; nothing was sent." } },
      });
    }
    const replaced = await documentReplaced(ownedTab.tabId, route);
    return pageActionResult({
      actionId, action, ownedTab, payload, startedAt,
      outcome: "outcome_unknown", verification: "outcome_unknown",
      detail: {
        ...(act ? await whatFollowed(act, {}) : {}),
        error: {
          code: "page_reply_lost",
          message: `${replaced ? "The document was gone before it answered" : "The page's answer was lost after the act was sent"}; whether it went through is unknown, and it is not repeated.`,
        },
      },
    });
  }
  if (!response?.ok) {
    const error = normalizedPageError(response);
    const ambiguous = error.code === "action_outcome_unknown";
    return pageActionResult({
      actionId, action, ownedTab, payload, startedAt,
      outcome: ambiguous ? "outcome_unknown" : "refused",
      verification: ambiguous ? "outcome_unknown" : "not_verified",
      detail: { error, ...(action === "select" && !ambiguous ? { dispatched: false } : {}) },
    });
  }
  const { result } = response;
  if (act && result.destination) act.destination = result.destination;
  const judged = act ? await whatFollowed(act, result) : { verification: result.verification };
  if (result.openIn && judged.consequence === "none_seen") judged.consequence = "opens_another_tab";
  return pageActionResult({
    actionId, action, ownedTab, payload, startedAt,
    outcome: judged.outcome ?? result.outcome,
    verification: judged.verification,
    detail: {
      ...result, ...judged,
      snapshotId: payload.snapshotId ?? null,
      ...(payload.nodeId !== undefined ? { nodeId: payload.nodeId } : {}),
      ...(payload.targetNodeId !== undefined ? { targetNodeId: payload.targetNodeId } : {}),
      frameId: route.frameId,
    },
  });
}

export async function scrollPage(payload, actionId) {
  const ownedTab = await workspace.requireForPageAction(payload);
  const route = payload.targetNodeId ? requireSnapshotRoute(ownedTab, {
    ...payload,
    nodeId: payload.targetNodeId,
  }) : { frameId: 0, localSnapshotId: payload.snapshotId, localNodeId: undefined };
  requireActiveRequest(actionId);
  const perform = async () => {
    const topDocument = await chrome.webNavigation.getFrame({ tabId: ownedTab.tabId, frameId: 0 });
    if (!topDocument?.documentId || !topDocument.url) {
      throw new ProtocolError("page_changed", "Chrome has not identified the document and URL for this scroll.");
    }
    const frameDocumentId = route.frameId === 0 ? topDocument.documentId : route.documentId;
    if (!frameDocumentId) throw new ProtocolError("frame_document_unavailable", "The scroll target has no admitted frame document.");
    const result = await performSnapshotMutation({
      ownedTab, route, payload, actionId, action: "scroll",
      pageMessage: {
        type: "nativeagent.page.scroll",
        tabId: ownedTab.tabId,
        snapshotId: route.localSnapshotId,
        targetNodeId: route.localNodeId,
        deltaX: payload.deltaX,
        deltaY: payload.deltaY,
      },
    });
    if (result.readCursor) {
      await workspace.requireForPageAction(payload);
      result.readCursor = { ...result.readCursor, url: topDocument.url, tabId: ownedTab.tabId,
        documentId: topDocument.documentId, readLayer: "content",
        frameDocumentId,
        frameURL: result.readCursor.url, frameId: route.frameId };
    }
    return result;
  };
  return perform();
}
