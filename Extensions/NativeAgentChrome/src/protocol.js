import { ProtocolError } from "./protocol-error.js";
import { trustedKeyEvents } from "./trusted-key-events.js";
// Blueprint: | `protocol.js` | Native request envelopes, action payload validation and result encoding |

export const HOST_ID = "com.nativeagent.chrome";
export const PROTOCOL_VERSION = 1;
// About eight screens of a page per read; find and more reach further without putting a whole site in every turn.
export const DEFAULT_SNAPSHOT_NODES = 400;
export const DEFAULT_SNAPSHOT_TEXT_CHARS = 32_000;
export const MAX_SNAPSHOT_NODES = 2_000;
export const MAX_SNAPSHOT_TEXT_CHARS = 200_000;

export const ACTIONS = Object.freeze([
  "attach",
  "extension.reload",
  "tab.close",
  "tab.hand_over",
  "navigate",
  "page.snapshot.read",
  "page.look",
  "page.preview",
  "page.form.hold",
  "page.form.release",
  "page.element.click",
  "page.element.fill",
  "page.element.type",
  "page.element.select",
  "page.element.keypress",
  "page.element.set_checked",
  "page.element.double_click",
  "page.element.drag",
  "page.wait",
  "page.scroll",
  "page.media",
]);

const ACTION_SET = new Set(ACTIONS);
const ID_PATTERN = /^[A-Za-z0-9._:-]{1,128}$/;

export function validateRequest(value) {
  if (!isObject(value)) {
    throw new ProtocolError("invalid_envelope", "Request must be a JSON object.");
  }
  if (value.version !== PROTOCOL_VERSION) {
    throw new ProtocolError(
      "unsupported_version",
      `Protocol version ${String(value.version)} is not supported.`,
      { supportedVersions: [PROTOCOL_VERSION] },
    );
  }
  if (value.type !== "request") {
    throw new ProtocolError("invalid_envelope", "Request type must be 'request'.");
  }
  requireId(value.id, "id");
  if (!ACTION_SET.has(value.action)) {
    throw new ProtocolError("unknown_action", `Unknown action '${String(value.action)}'.`);
  }
  const payload = value.payload ?? {};
  if (!isObject(payload)) {
    throw new ProtocolError("invalid_payload", "Request payload must be a JSON object.");
  }
  validatePayload(value.action, payload);
  return { ...value, payload };
}

export function successResponse(request, result) {
  return {
    version: PROTOCOL_VERSION,
    type: "response",
    id: request.id,
    action: request.action,
    ok: true,
    result,
  };
}

export function tabStripLockError(error) {
  // Chrome supplies no code for its global tab-strip drag lock.
  return String(error?.message ?? error).includes("Tabs cannot be edited right now (user may be dragging a tab)")
    ? new ProtocolError("tab_strip_locked", "Chrome's tab strip is locked in some window: a tab drag that has not ended. None of your tabs is involved. It clears when the drag ends or Chrome is restarted.")
    : undefined;
}

export function errorResponse(request, error) {
  const normalized = tabStripLockError(error) ?? (error instanceof ProtocolError
    ? error
    : new ProtocolError("internal_error", `The extension could not complete the request: ${String(error?.message ?? error).slice(0, 300)}`));
  return {
    version: PROTOCOL_VERSION,
    type: "response",
    id: validId(request?.id) ? request.id : "invalid-request",
    action: validId(request?.action) ? request.action : "invalid-action",
    ok: false,
    error: {
      code: normalized.code,
      message: normalized.message,
      ...(normalized.details === undefined ? {} : { details: normalized.details }),
    },
  };
}

export function eventEnvelope(event, payload) {
  if (!ID_PATTERN.test(event)) {
    throw new ProtocolError("invalid_event", "Event name is invalid.");
  }
  return {
    version: PROTOCOL_VERSION,
    type: "event",
    event,
    occurredAt: new Date().toISOString(),
    payload,
  };
}

export function requireHttpURL(value, field = "url") {
  if (typeof value !== "string" || value.length > 8192) {
    throw new ProtocolError("invalid_payload", `${field} must be a bounded URL string.`);
  }
  let parsed;
  try {
    parsed = new URL(value);
  } catch {
    throw new ProtocolError("invalid_url", `${field} is not a valid URL.`);
  }
  if (parsed.protocol !== "http:" && parsed.protocol !== "https:") {
    throw new ProtocolError("url_scheme_not_allowed", `${field} must use http or https.`);
  }
  return parsed.href;
}

// Navigation authority is wider than content-script access. Validate before
// creating a tab: rejected URLs must leave even the tab inventory untouched.
function requireNavigationURL(value, allowViewSource = true) {
  if (typeof value !== "string" || value.length > 8192) {
    throw new ProtocolError("invalid_url", "url must be a bounded URL string; nothing was dispatched.");
  }
  let parsed;
  try { parsed = new URL(value); }
  catch { throw new ProtocolError("invalid_url", "url is not a valid URL; nothing was dispatched."); }
  if (parsed.protocol === "view-source:" && allowViewSource) {
    return requireNavigationURL(value.slice("view-source:".length), false);
  }
  if (!["http:", "https:", "chrome:", "about:", "file:"].includes(parsed.protocol)) {
    throw new ProtocolError("url_scheme_not_allowed", `Navigation does not support ${parsed.protocol}; nothing was dispatched.`);
  }
  // These are browser process commands, not pages a tab can display.
  const command = parsed.protocol === "about:" ? parsed.pathname.split(/[/?#]/)[0].toLowerCase() : parsed.hostname;
  if (["chrome:", "about:"].includes(parsed.protocol) && ["crash", "crashdump", "kill", "hang", "shorthang", "quit", "restart", "inducebrowsercrashforrealz", "memory-exhaust"].includes(command)) {
    throw new ProtocolError("navigation_url_blocked", `${parsed.href} is a browser process command, not a readable page; nothing was dispatched.`);
  }
  return parsed.href;
}

export function validateSnapshotView(payload) {
  optionalInteger(payload.maxNodes, "maxNodes", 1, MAX_SNAPSHOT_NODES);
  optionalInteger(payload.maxTextChars, "maxTextChars", 1, MAX_SNAPSHOT_TEXT_CHARS);
  if (payload.scope !== undefined && !["page", "main_content"].includes(payload.scope)) {
    throw new ProtocolError("invalid_payload", "Snapshot scope must be page or main_content.");
  }
}

function validatePayload(action, payload) {
  if (["page.element.click", "page.element.fill", "page.element.select", "page.element.keypress"].includes(action)) {
    optionalBoolean(payload.byName, "byName");
    optionalBoolean(payload.exact, "exact");
    optionalString(payload.near, "near", 240);
    if (payload.near !== undefined && !payload.near.trim()) throw new ProtocolError("invalid_payload", "near needs surrounding words.");
  }
  switch (action) {
    case "attach":
      optionalString(payload.clientName, "clientName", 128);
      optionalString(payload.clientVersion, "clientVersion", 64);
      optionalBoolean(payload.confirmAttach, "confirmAttach");
      return;
    case "extension.reload":
      requireId(payload.reloadId, "reloadId");
      return;
    case "tab.close":
    case "page.look":
      requireInteger(payload.tabId, "tabId", 0);
      optionalInteger(payload.expectedUserSequence, "expectedUserSequence", 0, Number.MAX_SAFE_INTEGER);
      return;
    case "tab.hand_over":
      requireInteger(payload.tabId, "tabId", 0);
      optionalInteger(payload.expectedUserSequence, "expectedUserSequence", 0, Number.MAX_SAFE_INTEGER);
      requireId(payload.wallId, "wallId");
      requireHttpURL(payload.url);
      return;
    case "page.preview":
      requireInteger(payload.tabId, "tabId", 0);
      optionalInteger(payload.expectedUserSequence, "expectedUserSequence", 0, Number.MAX_SAFE_INTEGER);
      requireInteger(payload.maxWidth, "maxWidth", 1, 4096);
      return;
    case "navigate":
      optionalInteger(payload.tabId, "tabId", 0, Number.MAX_SAFE_INTEGER);
      optionalInteger(payload.expectedUserSequence, "expectedUserSequence", 0, Number.MAX_SAFE_INTEGER);
      optionalBoolean(payload.newTab, "newTab");
      optionalBoolean(payload.forRead, "forRead");
      if (payload.newTab === true && (payload.tabId !== undefined || ["back", "forward"].includes(payload.url))) {
        throw new ProtocolError("invalid_payload", "newTab opens a destination in a new tab; omit tabId and do not use back/forward.");
      }
      if (payload.search !== undefined) {
        optionalString(payload.search, "search", 2048);
        if (payload.url !== undefined || !payload.search.trim()) {
          throw new ProtocolError("invalid_payload", "search is words, in place of a url; nothing was dispatched.");
        }
      } else if (payload.url !== "back" && payload.url !== "forward") requireNavigationURL(payload.url);
      return;
    case "page.snapshot.read":
      requireInteger(payload.tabId, "tabId", 0);
      if (payload.navigationStartedAtMs !== undefined) {
        requireFiniteNumber(payload.navigationStartedAtMs, "navigationStartedAtMs", 0, Number.MAX_SAFE_INTEGER);
      }
      optionalString(payload.expectedDocumentId, "expectedDocumentId", 128);
      if (payload.expectedURL !== undefined) requireNavigationURL(payload.expectedURL);
      optionalInteger(payload.expectedUserSequence, "expectedUserSequence", 0, Number.MAX_SAFE_INTEGER);
      if (payload.readCursor !== undefined) {
        const cursor = requireObject(payload.readCursor, "readCursor");
        requireInteger(cursor.tabId, "readCursor.tabId", 0);
        if (cursor.tabId !== payload.tabId) throw new ProtocolError("invalid_payload", "This continuation belongs to another tab.");
        requireId(cursor.documentId, "readCursor.documentId");
        requireId(cursor.frameDocumentId, "readCursor.frameDocumentId");
        if (!["content", "overlay"].includes(cursor.readLayer)) throw new ProtocolError("invalid_payload", "A continuation must name its reading layer.");
        requireHttpURL(cursor.url);
        optionalString(cursor.frameURL, "frameURL", 8192);
        requireInteger(cursor.frameId, "frameId", 0);
        if (cursor.position !== undefined) {
          const position = requireObject(cursor.position, "position");
          for (const key of ["scrollX", "scrollY", "x", "y"]) {
            requireFiniteNumber(position[key], `position.${key}`, -Number.MAX_SAFE_INTEGER, Number.MAX_SAFE_INTEGER);
          }
          requireFiniteNumber(position.distance, "position.distance", 0, Number.MAX_SAFE_INTEGER);
          requireInteger(position.ordinal, "position.ordinal", 0);
          if (!Array.isArray(position.flow) || position.flow.length < 4) {
            throw new ProtocolError("invalid_payload", "A reading position needs its layout order. Read the current page for a new continuation.");
          }
          for (const value of position.flow) requireFiniteNumber(value, "position.flow", -Number.MAX_SAFE_INTEGER, Number.MAX_SAFE_INTEGER);
          optionalBoolean(position.overlay, "position.overlay");
          optionalBoolean(position.complementary, "position.complementary");
        }
        if (cursor.anchor !== undefined) {
          const anchor = requireObject(cursor.anchor, "readCursor.anchor");
          requireId(anchor.identity, "readCursor.anchor.identity");
          requireId(anchor.key, "readCursor.anchor.key");
          if (!cursor.position) throw new ProtocolError("invalid_payload", "A content anchor needs its reading position.");
        }
        optionalInteger(cursor.textOffset, "textOffset", 0, Number.MAX_SAFE_INTEGER);
        optionalString(cursor.find, "readCursor.find", 2_048);
        optionalInteger(cursor.optionOffset, "optionOffset", 0, Number.MAX_SAFE_INTEGER);
        optionalBoolean(cursor.elementOnly, "elementOnly");
        if (cursor.viewportObservationId !== undefined) {
          requireId(cursor.viewportObservationId, "viewportObservationId");
        }
        if ((cursor.elementOnly === true || cursor.optionOffset !== undefined || cursor.textOffset !== undefined) && !cursor.position) {
          throw new ProtocolError("invalid_payload", "A folded continuation requires its page position.");
        }
        if (cursor.elementPath !== undefined || cursor.addressFragment !== undefined) {
          throw new ProtocolError("invalid_payload", "Read continuations use page positions; read the current viewport to get a new continuation.");
        }
      }
      validateSnapshotView(payload);
      optionalString(payload.find, "find", 2_048);
      if (payload.find !== undefined && (!payload.find.trim() || payload.readCursor !== undefined)) {
        throw new ProtocolError("invalid_payload", "find needs text and cannot be combined with a continuation.");
      }
      return;
    case "page.form.hold":
      requireTabAndSequence(payload);
      requireInteger(payload.frameId, "frameId", 0);
      requireId(payload.documentId, "documentId");
      requireId(payload.holdId, "holdId");
      if (!Array.isArray(payload.fields) || payload.fields.length > 100) {
        throw new ProtocolError("invalid_payload", "fields must be a list of at most 100 controls.");
      }
      for (const field of payload.fields) requireHeldControl(field, ["fill", "set_checked", "select"]);
      if (payload.submit !== undefined) requireHeldControl(payload.submit, ["click"]);
      if (!payload.fields.length && payload.submit === undefined) throw new ProtocolError("invalid_payload", "A hold names at least one control.");
      return;
    case "page.form.release":
      requireTabAndSequence(payload);
      requireId(payload.holdId, "holdId");
      return;
    case "page.element.click":
      requireTabAndSequence(payload);
      requireId(payload.snapshotId, "snapshotId");
      requireId(payload.nodeId, "nodeId");
      optionalString(payload.button, "button", 16);
      optionalBoolean(payload.onlyInside, "onlyInside");
      return;
    case "page.element.fill":
      requireSnapshotNodeAction(payload);
      requireBoundedText(payload.value, "value", 50_000);
      return;
    case "page.element.type":
      requireSnapshotNodeAction(payload);
      requireBoundedText(payload.text, "text", 50_000);
      optionalInteger(payload.delayMs, "delayMs", 0, 250);
      return;
    case "page.element.select":
      requireSnapshotNodeAction(payload);
      requireStringArray(payload.values, "values", 1, 100, 1_024);
      return;
    case "page.element.keypress":
      requireSnapshotNodeAction(payload);
      requireKeySpec(payload.key);
      optionalBoolean(payload.onlyInside, "onlyInside");
      return;
    case "page.element.set_checked":
      requireSnapshotNodeAction(payload);
      requireBoolean(payload.checked, "checked");
      return;
    case "page.element.double_click":
      requireSnapshotNodeAction(payload);
      optionalBoolean(payload.onlyInside, "onlyInside");
      return;
    case "page.element.drag":
      requireSnapshotNodeAction(payload);
      requireId(payload.targetNodeId, "targetNodeId");
      return;
    case "page.wait":
      requireTabAndSequence(payload);
      if (payload.condition === "element_state") {
        requireId(payload.snapshotId, "snapshotId");
        requireId(payload.nodeId, "nodeId");
        if (!["visible", "hidden", "enabled", "disabled", "changed", "settled"].includes(payload.state)) {
          throw new ProtocolError("invalid_payload", "page.wait state is unsupported.");
        }
      } else if (payload.condition === "text") {
        requireBoundedText(payload.text, "text", 2_048);
        if (!payload.text.trim()) throw new ProtocolError("invalid_payload", "Waiting for text needs the text.");
      } else if (payload.condition !== "navigation_settled") {
        throw new ProtocolError("invalid_payload", "page.wait condition is unsupported.");
      }
      optionalInteger(payload.timeoutMs, "timeoutMs", 100, 10_000);
      optionalInteger(payload.settleMs, "settleMs", 0, 2_000);
      if (payload.snapshot !== undefined) {
        validatePayload("page.snapshot.read", { ...requireObject(payload.snapshot, "snapshot"),
          tabId: payload.tabId, expectedUserSequence: payload.expectedUserSequence });
      }
      return;
    case "page.media":
      requireTabAndSequence(payload);
      if (!["play", "pause", "seek"].includes(payload.operation)) {
        throw new ProtocolError("invalid_payload", "Media operation must be play, pause or seek.");
      }
      if (payload.operation === "seek") requireFiniteNumber(payload.seconds, "seconds", 0, Number.MAX_SAFE_INTEGER);
      return;
    case "page.scroll":
      requireTabAndSequence(payload);
      optionalId(payload.snapshotId, "snapshotId");
      optionalId(payload.targetNodeId, "targetNodeId");
      requireFiniteNumber(payload.deltaX, "deltaX", -100000, 100000);
      requireFiniteNumber(payload.deltaY, "deltaY", -100000, 100000);
      return;
    default:
      throw new ProtocolError("unknown_action", `Unknown action '${action}'.`);
  }
}

function requireHeldControl(value, acts) {
  const control = requireObject(value, "control");
  requireId(control.id, "control.id");
  requireId(control.element, "control.element");
  requireBoundedText(control.label, "control.label", 2_048);
  if (!acts.includes(control.act)) throw new ProtocolError("invalid_payload", `control.act must be ${acts.join(", ")}.`);
  if (control.act === "fill") requireBoundedText(control.value, "control.value", 50_000);
  if (control.act === "set_checked") requireBoolean(control.checked, "control.checked");
  if (control.act === "select") requireStringArray(control.choices, "control.choices", 1, 100, 1_024);
}

function requireSnapshotNodeAction(payload) {
  requireTabAndSequence(payload);
  requireId(payload.snapshotId, "snapshotId");
  requireId(payload.nodeId, "nodeId");
}

function requireBoundedText(value, field, maximumLength) {
  if (typeof value !== "string" || value.length > maximumLength) {
    throw new ProtocolError("invalid_payload", `${field} must be a bounded string.`);
  }
}

function requireStringArray(value, field, minimumCount, maximumCount, maximumItemLength) {
  if (!Array.isArray(value) || value.length < minimumCount || value.length > maximumCount
      || value.some((item) => typeof item !== "string" || item.length > maximumItemLength)) {
    throw new ProtocolError(
      "invalid_payload",
      `${field} must contain ${minimumCount} through ${maximumCount} bounded strings.`,
    );
  }
}

function requireKeySpec(value) {
  trustedKeyEvents(value);
}

function requireTabAndSequence(payload) {
  requireInteger(payload.tabId, "tabId", 0);
  requireInteger(payload.expectedUserSequence, "expectedUserSequence", 0);
}

function validId(value) {
  return typeof value === "string" && ID_PATTERN.test(value);
}

function requireId(value, field) {
  if (!validId(value)) {
    throw new ProtocolError("invalid_payload", `${field} must be a stable identifier.`);
  }
}

function optionalId(value, field) {
  if (value !== undefined) requireId(value, field);
}

function optionalString(value, field, maximumLength) {
  if (value !== undefined && (typeof value !== "string" || value.length > maximumLength)) {
    throw new ProtocolError("invalid_payload", `${field} must be a bounded string.`);
  }
}

function requireObject(value, field) {
  if (!isObject(value)) {
    throw new ProtocolError("invalid_payload", `${field} must be a JSON object.`);
  }
  return value;
}

function requireInteger(value, field, minimum, maximum) {
  if (!Number.isInteger(value) || value < minimum || (maximum !== undefined && value > maximum)) {
    const range = maximum === undefined ? `>= ${minimum}` : `from ${minimum} through ${maximum}`;
    throw new ProtocolError("invalid_payload", `${field} must be an integer ${range}.`);
  }
}

function optionalInteger(value, field, minimum, maximum) {
  if (value !== undefined) requireInteger(value, field, minimum, maximum);
}

function requireFiniteNumber(value, field, minimum, maximum) {
  if (typeof value !== "number" || !Number.isFinite(value) || value < minimum || value > maximum) {
    throw new ProtocolError("invalid_payload", `${field} must be a finite number from ${minimum} through ${maximum}.`);
  }
}

function optionalBoolean(value, field) {
  if (value !== undefined && typeof value !== "boolean") {
    throw new ProtocolError("invalid_payload", `${field} must be a boolean.`);
  }
}

function requireBoolean(value, field) {
  if (typeof value !== "boolean") {
    throw new ProtocolError("invalid_payload", `${field} must be a boolean.`);
  }
}

function isObject(value) {
  return value !== null && typeof value === "object" && !Array.isArray(value);
}
