import { ProtocolError } from "./protocol-error.js";
// Blueprint: | `screen-preview.js` | Every picture of a tab: what is protected in any frame, painted over before the picture goes anywhere |

const FIELDS = "src/page-agent+fields.js";
const NOTHING = { areas: [], embeds: null };

export async function captureScreenPreview(payload, workspace, admit, withDebuggerSession) {
  const owned = await workspace.requireForPageAction(payload);
  const receipt = { tabId: owned.tabId, url: owned.url, title: owned.title, userSequence: owned.userSequence };
  let background;
  let stage = "tab inspection";
  try {
    await admit();
    const tab = await chrome.tabs.get(owned.tabId);
    background = !tab.active;
    const covered = (target, capture) => {
      stage = "covered tab capture";
      return coveredPicture(tab.id, target, async () => {
        await admit();
        const data = await capture();
        if (typeof data !== "string" || !data.length) throw new Error("Chrome returned no tab picture");
        return { data, type: "image/png" };
      }, { maxWidth: payload.maxWidth, quality: 0.75 });
    };
    let picture;
    if (background) {
      stage = "debugger session admission";
      const result = await withDebuggerSession(tab.id, admit, target => covered(target, async () => (
        await chrome.debugger.sendCommand(target(), "Page.captureScreenshot", {
          format: "png", fromSurface: true, captureBeyondViewport: false,
        }))?.data), { existingOnly: true });
      if (!result) return { ...receipt, state: "background", reason: "tab is in the background without a NativeAgent debugger session" };
      if (result.cleanupError) receipt.cleanupError = result.cleanupError;
      picture = result.value;
    } else {
      picture = await covered(null, async () => {
        // This window's selected tab must remain the exact target; never select a tab to capture it.
        const selected = await chrome.tabs.query({ windowId: tab.windowId, active: true });
        if (selected.length !== 1 || selected[0].id !== tab.id) throw new Error("The visible tab changed before capture");
        return (await chrome.tabs.captureVisibleTab(tab.windowId, { format: "png" })).split(",")[1];
      });
    }
    stage = "tab identity check";
    if (picture.data.length * 3 / 4 > 650_000) throw new Error("The covered picture exceeds the preview transport bound");
    await admit();
    const current = await chrome.tabs.get(tab.id);
    if (current.active !== tab.active || current.windowId !== tab.windowId || current.url !== tab.url) {
      return { ...receipt, state: "unavailable", reason: "the tab changed during capture; picture withheld" };
    }
    return { ...receipt, state: "frame", ...picture };
  } catch (error) {
    if (error.details?.cleanupError) receipt.cleanupError = error.details.cleanupError;
    return { ...receipt, state: "unavailable", reason: `${background ? "tab is in the background; " : ""}${stage} could not supply a safe picture` };
  }
}

export async function coveredPicture(tabId, target, capture, { maxWidth = Infinity, quality }) {
  const before = await protectedAreas(tabId, target);
  const picture = await capture();
  const after = await protectedAreas(tabId, target);
  const embedded = before.embedded || after.embedded;
  const standing = ({ documentId, view, areas, embeds }) => JSON.stringify([documentId, view, areas, embedded ? embeds : null]);
  if (standing(before) !== standing(after)) {
    throw withheld("The page moved while its picture was taken, so what is protected on it could not be placed. Look again once it is still.");
  }
  return painted(picture, after.view, [...after.areas, ...(embedded ? after.embeds : [])], { maxWidth, quality });
}

function withheld(message) { return new ProtocolError("picture_withheld", `${message} No picture was delivered; the page can still be read as text.`); }

async function protectedAreas(tabId, target) {
  const everyFrame = { target: { tabId, allFrames: true }, injectImmediately: true };
  const frames = await chrome.webNavigation.getAllFrames({ tabId }) ?? [];
  await chrome.scripting.executeScript({ ...everyFrame, files: [FIELDS] }).catch(() => []);
  const answers = await chrome.scripting.executeScript({ ...everyFrame, func: () => globalThis.__nativeAgentFields().protectedAreas() }).catch(() => []);
  const answered = new Map(answers.filter(({ result }) => result).map(({ documentId, result }) => [documentId, result]));
  const top = frames.find(({ frameId }) => frameId === 0);
  const own = top && (answered.get(top.documentId) ?? (top.errorOccurred ? NOTHING
    : target && !/^https?:/.test(top.url) ? await areasThroughDebugger(target) : null));
  if (!own) throw withheld("Chrome let no reader check this page for protected fields.");
  let embedded = false;
  if (own.embeds?.length) {
    embedded = answers.some(({ frameId, result }) => frameId !== 0 && result?.areas.length);
    for (const { frameId, documentId, errorOccurred } of embedded ? [] : frames) {
      if (frameId === 0 || answered.has(documentId) || errorOccurred) continue;
      if (await chrome.webNavigation.getFrame({ tabId, frameId })) { embedded = true; break; }
    }
  }
  return { documentId: top.documentId, ...own, embedded };
}

async function areasThroughDebugger(target) {
  const source = await (await fetch(chrome.runtime.getURL(FIELDS))).text();
  const { frameTree } = await chrome.debugger.sendCommand(target(), "Page.getFrameTree");
  const { executionContextId } = await chrome.debugger.sendCommand(target(), "Page.createIsolatedWorld",
    { frameId: frameTree.frame.id, worldName: "nativeagent" });
  const { result } = await chrome.debugger.sendCommand(target(), "Runtime.evaluate",
    { expression: `${source}\n;globalThis.__nativeAgentFields().protectedAreas()`, contextId: executionContextId, returnByValue: true });
  return result?.value ?? null;
}

async function painted({ data, type, extent }, view, areas, { maxWidth, quality }) {
  const bitmap = await createImageBitmap(new Blob([Uint8Array.from(atob(data), character => character.charCodeAt(0))], { type }));
  try {
    if (!areas.length && type === "image/jpeg" && bitmap.width <= maxWidth) return { format: "jpeg", width: bitmap.width, height: bitmap.height, data };
    if (bitmap.width <= 0 || bitmap.height <= 0 || bitmap.width * bitmap.height > 32_000_000) {
      throw withheld("The picture is empty or too large to cover.");
    }
    const scale = Math.min(1, maxWidth / bitmap.width);
    const width = Math.max(1, Math.round(bitmap.width * scale)), height = Math.max(1, Math.round(bitmap.height * scale));
    const canvas = new OffscreenCanvas(width, height), context = canvas.getContext("2d");
    context.drawImage(bitmap, 0, 0, width, height);
    context.fillStyle = "#181818";
    const shown = extent ?? view?.window;
    for (const area of areas) {
      const left = Math.floor((area.x - view.x) / shown.width * width) - 2, top = Math.floor((area.y - view.y) / shown.height * height) - 2;
      const right = Math.ceil((area.x + area.width - view.x) / shown.width * width) + 2;
      const bottom = Math.ceil((area.y + area.height - view.y) / shown.height * height) + 2;
      context.fillRect(left, top, right - left, bottom - top);
    }
    const bytes = new Uint8Array(await (await canvas.convertToBlob({ type: "image/jpeg", quality })).arrayBuffer());
    let binary = "";
    for (let start = 0; start < bytes.length; start += 8192) binary += String.fromCharCode(...bytes.subarray(start, start + 8192));
    return { format: "jpeg", width, height, data: btoa(binary) };
  } finally { bitmap.close(); }
}
