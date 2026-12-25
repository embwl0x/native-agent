import { workspace, sendEvent, recordNativeError, requireActiveRequest } from "./background.js";
import { ProtocolError } from "./protocol-error.js";
// Blueprint: | `background+walls.js` | Tabs handed to the user at a wall: which walls still stand and in which tabs, kept across restarts, and when an address says one is past |

const WALL_STORAGE_KEY = "nativeAgentWallsV1";
let walls = null;
let turns = Promise.resolve();

export function tellWalls() { return inTurn(async () => sayWalls()); }

export function readWalls() {
  return inTurn(async () => {
    const stored = (await chrome.storage.local.get(WALL_STORAGE_KEY))[WALL_STORAGE_KEY] ?? {};
    const open = new Map();
    for (const { tabs } of Object.values(stored)) {
      for (const { tabId } of tabs) open.set(tabId, await workspace.currentTab(tabId));
    }
    walls = new Map(Object.entries(stored));
    await judge(({ wanted, tabs }) => {
      const standing = tabs.filter(({ tabId }) => open.get(tabId));
      return standing.some(({ tabId, stoodAt }) => isReached(wanted, open.get(tabId).url) && !isReached(wanted, stoodAt)) ? [] : standing;
    });
  }).catch(report);
}

export function handOver({ wallId, tabId, expectedUserSequence, url }, requestId) {
  return inTurn(async () => {
    const tab = await workspace.requireForPageAction({ tabId, expectedUserSequence });
    if (!walls) throw new ProtocolError("walls_unread", "Chrome did not give back the extension's own record of what waits on the user; nothing was handed over.");
    if (!isPage(tab.url)) throw new ProtocolError("not_a_wall", "This tab shows no web page the user could answer; nothing was handed over.");
    requireActiveRequest(requestId);
    const others = (walls.get(wallId)?.tabs ?? []).filter(other => other.tabId !== tabId);
    const next = new Map(walls).set(wallId, { wanted: url, tabs: [...others, { tabId, stoodAt: tab.url }] });
    await keepWalls(next);
    walls = next;
    await workspace.yieldForTab(tabId, "handed_over");
    sayWalls();
    return { wallId, url: tab.url, title: tab.title };
  });
}

export function wallTabMoved(tabId, url) {
  void inTurn(() => judge(({ wanted, tabs }) => tabs.some(tab => tab.tabId === tabId) && isReached(wanted, url) ? [] : tabs)).catch(report);
}

export function wallTabClosed(tabId) {
  void inTurn(() => judge(({ tabs }) => tabs.filter(tab => tab.tabId !== tabId))).catch(report);
}

export function wallTabReplaced(tabId, former) {
  void inTurn(() => judge(({ tabs }) => tabs.map(tab => tab.tabId === former ? { ...tab, tabId } : tab))).catch(report);
}

function inTurn(work) {
  const turn = turns.then(work);
  turns = turn.catch(() => {});
  return turn;
}

function report(error) { recordNativeError(error.message ?? String(error)); }

function isPage(url) { return /^https?:/.test(url ?? ""); }

function isReached(wanted, url) {
  if (!isPage(url)) return false;
  const asked = new URL(wanted), at = new URL(url);
  return at.origin === asked.origin && at.pathname === asked.pathname && (asked.hash === "" || at.hash === asked.hash)
    && [...asked.searchParams].every(([name, value]) => at.searchParams.getAll(name).includes(value));
}

async function judge(tabsStanding) {
  if (!walls?.size) return;
  let next;
  for (const [id, wall] of walls) {
    const tabs = tabsStanding(wall);
    if (tabs.length && tabs.length === wall.tabs.length && tabs.every((tab, index) => tab === wall.tabs[index])) continue;
    next ??= new Map(walls);
    if (tabs.length) next.set(id, { ...wall, tabs });
    else next.delete(id);
  }
  if (!next) return;
  const past = next.size < walls.size;
  walls = next;
  if (past) sayWalls();
  await keepWalls(walls);
}

function sayWalls() { if (walls) sendEvent("walls.changed", { walls: [...walls.keys()] }); }

function keepWalls(kept) { return chrome.storage.local.set({ [WALL_STORAGE_KEY]: Object.fromEntries(kept) }); }
