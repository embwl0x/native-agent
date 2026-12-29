// Blueprint: | `page-load.js` | Observed document arrival for navigation and page reads |

export class PageLoads {
  constructor(chrome, changed) {
    this.documents = new Map();
    this.changed = changed;
    chrome.webNavigation.onBeforeNavigate.addListener(details => {
      if (details.frameId !== 0) return;
      const state = this.documents.get(details.tabId) ?? this.newDocument(details.tabId);
      state.pending = { url: details.url, superseded: state.pending?.fromTab ? null : state.pending?.url };
      state.stopped = null;
      this.changed(details.tabId);
    });
    chrome.webNavigation.onCommitted.addListener(details => {
      if (details.frameId !== 0) return;
      const state = this.newDocument(details.tabId);
      state.documentId = details.documentId;
      state.committedAt = this.now();
      state.url = details.url;
      state.transitionType = details.transitionType;
      state.transitionQualifiers = details.transitionQualifiers ?? [];
      state.error = null;
      this.changed(details.tabId);
    });
    const routeChanged = details => {
      if (details.frameId !== 0) return;
      const state = this.documents.get(details.tabId) ?? this.newDocument(details.tabId);
      const pending = state.pending?.url === details.url ? null : state.pending;
      this.documents.set(details.tabId, { ...state, documentId: details.documentId, url: details.url, pending, stopped: null, sameDocument: true, loadingReason: null,
        previousOccurrence: state.occurrence, occurrence: null,
        transitionType: details.transitionType, transitionQualifiers: details.transitionQualifiers ?? [], contentAt: null, contentBy: null, loadedAt: null, error: null });
      this.changed(details.tabId);
    };
    chrome.webNavigation.onHistoryStateUpdated.addListener(routeChanged);
    chrome.webNavigation.onReferenceFragmentUpdated.addListener(routeChanged);
    chrome.webNavigation.onCompleted.addListener(details => {
      if (details.frameId !== 0) return;
      const state = this.documents.get(details.tabId);
      if (!state || (details.documentId && state.documentId ? details.documentId !== state.documentId : state.url && state.url !== details.url)) return;
      state.loadedAt = this.now();
      this.changed(details.tabId);
    });
    chrome.webNavigation.onErrorOccurred.addListener(details => {
      if (details.frameId !== 0) return;
      const state = this.documents.get(details.tabId) ?? this.newDocument(details.tabId);
      const error = details.error || "Chrome ended the navigation without a reason.";
      if (state.pending || !details.documentId || !state.documentId) {
        if (state.pending?.superseded === details.url) {
          state.pending.superseded = null;
          return;
        }
        if (state.pending && state.pending.url !== details.url && details.documentId && details.documentId === state.documentId) return;
        state.pending = null;
        state.stopped = { url: details.url, error };
      } else if (details.documentId === state.documentId) state.error = error;
      else return;
      this.changed(details.tabId);
    });
    chrome.tabs.onRemoved.addListener(tabId => this.remove(tabId));
    chrome.tabs.onReplaced.addListener((_added, removed) => this.remove(removed));
  }

  leaving(tab) {
    const state = this.documents.get(tab.id);
    if (state?.pending && !state.pending.fromTab) return true;
    if (tab.pendingUrl && state?.stopped?.url !== tab.pendingUrl) {
      const current = state ?? this.newDocument(tab.id);
      if (current.pending?.url !== tab.pendingUrl) current.pending = { url: tab.pendingUrl, fromTab: true };
      return true;
    }
    if (state?.pending) {
      if (!tab.status) return true;
      state.pending = null;
    }
    return !tab.url && tab.status === "loading";
  }

  now() { return performance.timeOrigin + performance.now(); }

  newDocument(tabId) {
    const state = { documentId: null, transitionQualifiers: null,
      committedAt: null, contentAt: null, contentBy: null, loadedAt: null, blocked: null, error: null };
    this.documents.set(tabId, state);
    return state;
  }

  reader(tabId, state, documentId, observation) {
    if (this.documents.get(tabId) !== state || !observation.occurrence || observation.occurrence === state.previousOccurrence
      || (state.occurrence && state.occurrence !== observation.occurrence) || (state.url && state.url !== observation.url)
      || (state.documentId && state.documentId !== documentId)) return;
    state.occurrence = observation.occurrence;
    state.documentId = documentId;
    state.url = observation.url;
    state.loadingReason = observation.loadingReason;
    state.blocked = null;
    state.contentBy = observation.contentBy ?? null;
    state.contentAt = state.contentBy !== null && Number.isFinite(observation.contentPresentAt) ? observation.contentPresentAt : null;
    this.changed(tabId);
  }

  readerBlocked(tabId, documentId, reason) {
    const state = this.documents.get(tabId);
    if (state?.documentId && state.documentId !== documentId) return;
    const current = state ?? this.newDocument(tabId);
    current.documentId = documentId;
    current.blocked = reason;
    this.changed(tabId);
  }

  blocker(tabId, documentId) {
    const state = this.documents.get(tabId);
    return state?.documentId === documentId ? state.blocked : null;
  }

  arrival(tabId, documentId, url) {
    const state = this.documents.get(tabId);
    if (!state || state.documentId !== documentId || state.url !== url) return null;
    if (state.error) return { error: state.error };
    if (state.contentAt !== null) return { by: state.contentBy };
    if (!state.sameDocument && state.loadedAt !== null) return { by: "document_loaded", ...(state.loadingReason ? { missing: state.loadingReason } : {}) };
    return state.loadingReason ? { by: null, missing: state.loadingReason } : null;
  }

  remove(tabId) {
    this.documents.delete(tabId);
  }
}
