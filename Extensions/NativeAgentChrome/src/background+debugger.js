import { tabNotOwnedError } from "./browser-workspace.js";
import { ProtocolError } from "./protocol-error.js";
import { workspace, recordNativeError, requireActiveRequest } from "./background.js";
// Blueprint: | `background+debugger.js` | Chrome debugger leases, rendering and history commands |

function cleanupFailure(error) {
  return { code: "debugger_release_failed", message: String(error.message ?? error) };
}

export function retainCleanup(error, cleanupError) {
  if (!cleanupError) return error;
  const failure = error instanceof ProtocolError ? error
    : new ProtocolError("debugger_operation_failed", String(error.message ?? error));
  failure.details = { ...failure.details, cleanupError };
  failure.message += " Debugger release also failed: " + cleanupError.message;
  return failure;
}

const RENDER_HOLD_MS = 60_000;
export const debuggerSessions = new Map();
let renderCanceled = false;

export async function keepRendering(ownedTab, actionId) {
  if (renderCanceled) return;
  const admit = async () => {
    await workspace.requireForPageAction({ tabId: ownedTab.tabId, expectedUserSequence: ownedTab.userSequence });
    requireActiveRequest(actionId);
  };
  try {
    const result = await withDebuggerSession(ownedTab.tabId, admit, null, { automatic: true, focus: true });
    if (result?.cleanupError) recordNativeError(result.cleanupError.message);
  } catch (error) { recordNativeError(error.message ?? String(error)); }
}

export async function keepOwnedTabRendering(payload, actionId) {
  await keepRendering(await workspace.requireForPageAction(payload), actionId);
}

function releaseDebugger(session) {
  if (!session.releasing || session.releaseFailed) {
    const reconcile = session.releaseFailed;
    session.releaseFailed = false;
    session.releasing = session.ready.then(async () => {
      if (reconcile && !session.detached) {
        const targets = await chrome.debugger.getTargets();
        if (!targets.some(target => target.tabId === session.target.tabId && target.attached)) return;
      }
      if (!session.detached) await chrome.debugger.detach(session.target);
    }, () => {}).then(() => undefined, cleanupFailure).then(error => {
      session.releaseFailed = Boolean(error && !session.detached);
      if (!session.releaseFailed && debuggerSessions.get(session.target.tabId) === session) debuggerSessions.delete(session.target.tabId);
      return error;
    });
  }
  return session.releasing;
}

export function endRendering(session, invalidate = false) {
  if (!session) return;
  clearTimeout(session.timer);
  session.timer = null;
  if (invalidate || !session.borrowers) {
    void releaseDebugger(session).then(error => { if (error) recordNativeError(error.message); });
  }
}

export function debuggerDetached({ tabId }, reason) {
  if (reason === "canceled_by_user") renderCanceled = true;
  const session = debuggerSessions.get(tabId);
  if (session) { session.detached = true; endRendering(session, true); }
}

export async function withDebuggerSession(tabId, admit, body, { focus = false, automatic = false, existingOnly = false } = {}) {
  const sequence = workspace.tabForId(tabId)?.userSequence;
  let session;
  do {
    await admit();
    if (sequence === undefined || workspace.tabForId(tabId)?.userSequence !== sequence) throw tabNotOwnedError(tabId, "ownership_changed");
    if (automatic && renderCanceled) return;
    session = debuggerSessions.get(tabId);
    if (!session?.releasing) break;
    const error = await releaseDebugger(session);
    if (error) throw new ProtocolError(error.code, error.message);
  } while (true);
  if (!session) {
    if (existingOnly) return;
    session = { target: { tabId }, borrowers: 0, timer: null };
    debuggerSessions.set(tabId, session);
    session.ready = chrome.debugger.attach(session.target, "1.3");
  }
  const target = () => {
    if (session.releasing || debuggerSessions.get(tabId) !== session) throw new ProtocolError("debugger_detached", "The admitted debugger session ended.");
    return session.target;
  };
  session.borrowers++;
  let value, error, cleanupError;
  try {
    await session.ready;
    await admit();
    target();
    if (focus && !(automatic && renderCanceled)) {
      session.focus ??= chrome.debugger.sendCommand(target(), "Emulation.setFocusEmulationEnabled", { enabled: true });
      await session.focus;
      await admit();
      target();
    }
    if (automatic) {
      if (!renderCanceled) {
        clearTimeout(session.timer);
        session.timer = setTimeout(() => endRendering(session), RENDER_HOLD_MS);
      }
    } else value = await body(target);
  } catch (failure) { error = failure; }
  finally {
    session.borrowers--;
    if (!session.timer && !session.borrowers) cleanupError = await releaseDebugger(session);
  }
  if (error) throw retainCleanup(error, cleanupError);
  return { value, cleanupError };
}

// The entry beside the current one in this tab's own history, by id, so a
// page reached by a scripted click is not skipped (Chrome's history
// manipulation intervention marks such entries skippable for tabs.goBack).
export async function stepTabHistory(tabId, direction, admit, dispatched) {
  return withDebuggerSession(tabId, admit, async target => {
    await admit();
    const { currentIndex, entries } = await chrome.debugger.sendCommand(target(), "Page.getNavigationHistory");
    const entry = entries?.[currentIndex + (direction === "back" ? -1 : 1)];
    if (!entry) throw new ProtocolError("history_unavailable", "This tab has no " + direction + " entry to go to.");
    await admit();
    const destination = target();
    dispatched();
    await chrome.debugger.sendCommand(destination, "Page.navigateToHistoryEntry", { entryId: entry.id });
  });
}
