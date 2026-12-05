import { pageActionResult, normalizedPageError } from "./page-evidence.js";
import { ProtocolError } from "./protocol-error.js";
import { trustedKeyEvents } from "./trusted-key-events.js";
import { activePageActions, activeRequestWaits, pageLoads, workspace, requireActiveRequest } from "./background.js";
import { waitForReadablePage } from "./background+navigation.js";
import { requireSnapshotRoute } from "./background+snapshots.js";
import { withDebuggerSession } from "./background+debugger.js";
// Blueprint: | `background+page-actions.js` | Routed page actions, trusted input and settlement |

const trustedInputs = new Map();

export async function clickSnapshotNode(payload, actionId) {
  if (payload.button !== undefined && payload.button !== "left") {
    throw new ProtocolError("button_not_supported", "Structured page clicks currently support the left button only.");
  }
  return mutateRoutedNode(payload, actionId, "click", "nativeagent.page.click", { button: payload.button ?? "left" });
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
  let sentText = "", inputMode = "chrome_trusted", effectDispatched = false, inputInFlight = false, prepared = false, detail = {}, failure, cleanupError, keyReleaseError;
  const page = async (operation, extra = {}) => {
    const response = await chrome.tabs.sendMessage(ownedTab.tabId, {
      type: "nativeagent.page.input." + operation, actionId, action,
      tabId: ownedTab.tabId, userSequence: ownedTab.userSequence,
      snapshotId: route.localSnapshotId, nodeId: route.localNodeId, ...extra,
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
    detail = await page("prepare", { value: payload.value });
    if (detail.mode === "atomic") {
      inputMode = "native_value";
      detail = await admit(false, () => {
        effectDispatched = true;
        return page("atomic", { value: payload.value });
      });
      if (detail.filled) sentText = requested;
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
        const press = async key => {
          const spec = trustedKeyEvents(key);
          let downDispatched = false, pressFailure;
          try {
            await page("check", { expectedKeydown: spec.expectedKeydown });
            await sendInput("Input.dispatchKeyEvent", spec.events[0], { onDispatch: () => { downDispatched = true; } });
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
          if (action === "fill" && requested === "") await press("Backspace");
          else {
            const chunks = action === "type" && payload.delayMs > 0 ? Array.from(requested) : [requested];
            for (let index = 0; index < chunks.length; index++) {
              if (!chunks[index]) continue;
              await page("check");
              await sendInput("Input.insertText", { text: chunks[index] }, { onDispatch: () => { inputInFlight = true; } });
              sentText += chunks[index];
              inputInFlight = false;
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
    if (inputMode === "native_value" && failure) {
      detail = { mode: "atomic", landed: effectDispatched ? "unknown" : "not_landed",
        verification: effectDispatched ? "outcome_unknown" : "not_verified" };
    } else if (detail.mode === "keyboard") {
      try { detail = await page("readback", { sentText }); }
      catch (error) { detail = { outcome: "outcome_unknown", verification: "outcome_unknown",
        readbackError: { code: error.code ?? "input_readback_unavailable", message: String(error.message ?? error) } }; }
    }
    if (prepared) {
      try { await page("release"); }
      catch (error) { detail.targetReleaseError = { code: "input_target_release_failed", message: String(error.message ?? error) }; }
    }
    trustedInputs.delete(ownedTab.tabId);
  }
  const completed = !failure && detail.outcome === "succeeded"
    && (detail.mode === "atomic" ? detail.filled : action === "keypress" || sentText === requested);
  const partial = failure && action === "type" && !inputInFlight && sentText.length > 0 && sentText !== requested && detail.landed === "landed";
  const outcome = partial ? "partially_completed" : failure ? (effectDispatched ? "outcome_unknown" : "refused") : detail.outcome;
  return pageActionResult({ actionId, action, ownedTab, payload, startedAt,
    outcome, verification: partial ? "page_acknowledged" : failure ? (effectDispatched ? "outcome_unknown" : "not_verified") : detail.verification,
    detail: { ...detail, snapshotId: payload.snapshotId, nodeId: payload.nodeId, frameId: route.frameId,
      input: inputMode, completed, dispatched: effectDispatched,
      ...(action === "keypress" ? { key: payload.key } : { characterCount: Array.from(sentText).length,
        requestedCharacterCount: Array.from(requested).length, nextUTF16Offset: sentText.length,
        characterUnit: "unicode_code_point" }),
      ...(failure ? { error: failure } : {}), ...(keyReleaseError ? { keyReleaseError } : {}),
      ...(cleanupError ? { cleanupError } : {}) } });
}

function waitInputDelay(milliseconds, actionId) {
  return new Promise((resolve, reject) => {
    const finish = error => {
      clearTimeout(timer);
      activeRequestWaits.delete(actionId);
      if (error) reject(error); else resolve();
    };
    const timer = setTimeout(() => finish(), milliseconds);
    activeRequestWaits.set(actionId, finish);
    try { requireActiveRequest(actionId); } catch (error) { finish(error); }
  });
}

export async function setCheckedSnapshotNode(payload, actionId) {
  return mutateRoutedNode(payload, actionId, "set_checked", "nativeagent.page.set_checked", { checked: payload.checked });
}

export async function doubleClickSnapshotNode(payload, actionId) {
  return mutateRoutedNode(payload, actionId, "double_click", "nativeagent.page.double_click", {});
}

async function mutateRoutedNode(payload, actionId, action, type, extra) {
  const ownedTab = await workspace.requireForPageAction(payload);
  const route = requireSnapshotRoute(ownedTab, payload);
  return performSnapshotMutation({
    ownedTab, route, payload, actionId, action,
    pageMessage: {
      type,
      snapshotId: route.localSnapshotId,
      nodeId: route.localNodeId,
      ...extra,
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

export async function waitForPage(payload, actionId) {
  const ownedTab = await workspace.requireForPageAction(payload);
  const startedAt = new Date().toISOString();
  const timeoutMs = payload.timeoutMs ?? 5_000;
  if (payload.condition === "navigation_settled") {
    const settlement = await waitForReadablePage(ownedTab.tabId, timeoutMs,
      () => workspace.requireForPageAction(payload), actionId,
      { settleMs: payload.settleMs ?? 0, scope: payload.scope ?? "page",
        expectedDocumentId: payload.expectedDocumentId, expectedURL: payload.expectedURL });
    const tab = await chrome.tabs.get(ownedTab.tabId);
    await workspace.requireForPageAction(payload);
    const complete = tab.id === ownedTab.tabId && tab.status === "complete" && !tab.pendingUrl;
    const matched = !tab.pendingUrl && settlement.matched;
    return pageActionResult({
      actionId,
      action: "wait",
      ownedTab,
      payload,
      startedAt,
      outcome: matched ? "succeeded" : "not_settled",
      verification: matched ? "verified" : "not_verified",
      detail: {
        condition: payload.condition,
        matched,
        documentId: settlement.documentId,
        reason: tab.pendingUrl ? "Chrome still has a pending URL." : settlement.reason,
        loaded: complete,
        url: tab.url ?? "",
        title: tab.title ?? "",
      },
    });
  }

  let response;
  const route = requireSnapshotRoute(ownedTab, payload);
  requireActiveRequest(actionId);
  try {
    response = await chrome.tabs.sendMessage(ownedTab.tabId, {
      type: "nativeagent.page.wait",
      tabId: ownedTab.tabId,
      actionId,
      snapshotId: route.localSnapshotId,
      nodeId: route.localNodeId,
      state: payload.state,
      timeoutMs,
    }, { frameId: route.frameId });
  } catch {
    return pageActionResult({
      actionId, action: "wait", ownedTab, payload, startedAt,
      outcome: "refused", verification: "not_verified",
      detail: {
        condition: payload.condition,
        matched: false,
        error: { code: "page_agent_unavailable", message: "The structured page agent became unavailable." },
      },
    });
  }
  await workspace.requireForPageAction(payload);
  if (!response?.ok) {
    return pageActionResult({
      actionId, action: "wait", ownedTab, payload, startedAt,
      outcome: "refused", verification: "not_verified",
      detail: {
        condition: payload.condition,
        matched: false,
        error: normalizedPageError(response),
      },
    });
  }
  const matched = response.result?.matched === true;
  return pageActionResult({
    actionId, action: "wait", ownedTab, payload, startedAt,
    outcome: matched ? "succeeded" : "timed_out",
    verification: matched ? "verified" : "not_verified",
    detail: { ...response.result, snapshotId: payload.snapshotId, nodeId: payload.nodeId, frameId: route.frameId },
  });
}

export async function performSnapshotMutation({ ownedTab, route, payload, actionId, action, pageMessage }) {
  const startedAt = new Date().toISOString();
  let response;
  await workspace.requireForPageAction(payload);
  requireActiveRequest(actionId);
  const click = action === "click" || action === "double_click";
  const { documentId: previousDocument, url: previousURL } = click ? pageLoads.documents.get(ownedTab.tabId) ?? {} : {};
  try {
    response = await chrome.tabs.sendMessage(ownedTab.tabId, { ...pageMessage, tabId: ownedTab.tabId, userSequence: ownedTab.userSequence, actionId }, { frameId: route.frameId });
  } catch {
    return pageActionResult({
      actionId, action, ownedTab, payload, startedAt,
      outcome: "outcome_unknown", verification: "outcome_unknown",
      detail: {
        error: {
          code: "page_reply_lost",
          message: "The page reply was lost after dispatch; the action will not be retried automatically.",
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
      detail: { error },
    });
  }
  const current = click ? pageLoads.documents.get(ownedTab.tabId) : null;
  const navigated = previousDocument && previousURL && current?.documentId && current.url && !current.error
    && current.transitionQualifiers && (current.documentId !== previousDocument || current.url !== previousURL);
  return pageActionResult({
    actionId, action, ownedTab, payload, startedAt,
    outcome: response.result.outcome,
    // A committed navigation without a redirect is the click's own effect landing: verified. A redirect stays named, not verified.
    verification: navigated && !current.transitionQualifiers.some(q => q === "client_redirect" || q === "server_redirect")
      ? "verified" : response.result.verification,
    detail: {
      ...response.result,
      ...(navigated ? { documentId: current.documentId, url: current.url, transitionQualifiers: current.transitionQualifiers } : {}),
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
  // Only when the host says the user is away (idle or locked): the
  // debugging bar must never appear while they are using the Mac.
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
