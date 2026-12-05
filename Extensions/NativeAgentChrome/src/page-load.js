// Blueprint: | `page-load.js` | Observed document arrival for navigation and page reads |

export class PageLoads {
  constructor(chrome, changed) {
    this.documents = new Map();
    this.changed = changed;
    chrome.webNavigation.onBeforeNavigate.addListener(details => {
      if (details.frameId !== 0) return;
      this.newDocument(details.tabId);
      this.changed(details.tabId);
    });
    chrome.webNavigation.onCommitted.addListener(details => {
      if (details.frameId !== 0) return;
      const previous = this.documents.get(details.tabId);
      const state = previous && previous.documentId === details.documentId ? previous : this.newDocument(details.tabId);
      state.documentId = details.documentId;
      state.committedAt = this.now();
      state.url = details.url;
      state.transitionQualifiers = details.transitionQualifiers ?? [];
      state.error = null;
      this.changed(details.tabId);
    });
    const routeChanged = (details, fragment) => {
      if (details.frameId !== 0) return;
      const state = this.documents.get(details.tabId) ?? this.newDocument(details.tabId);
      const anchor = fragment && state.documentId === details.documentId && !state.error
        && (state.contentAt !== null || state.loadedAt !== null) && state.url !== details.url
        && state.url?.split("#")[0] === details.url.split("#")[0]
        ? { from: state.occurrence, previousURL: state.url, url: details.url, loadedAt: state.loadedAt, contentAt: state.contentAt } : null;
      this.documents.set(details.tabId, { ...state, documentId: details.documentId, url: details.url,
        previousOccurrence: state.url === details.url ? null : state.occurrence, occurrence: null, anchor,
        transitionQualifiers: details.transitionQualifiers ?? [], contentAt: null, loadedAt: null, error: null });
      this.changed(details.tabId);
    };
    chrome.webNavigation.onHistoryStateUpdated.addListener(details => routeChanged(details, false));
    chrome.webNavigation.onReferenceFragmentUpdated.addListener(details => routeChanged(details, true));
    // Chrome's own load-completed event: a page with no readable prose has still arrived when its document finishes loading.
    chrome.webNavigation.onCompleted.addListener(details => {
      if (details.frameId !== 0) return;
      const state = this.documents.get(details.tabId);
      if (!state || (state.url && state.url !== details.url) || (details.documentId && state.documentId && details.documentId !== state.documentId)) return;
      state.loadedAt = this.now();
      this.changed(details.tabId);
    });
    chrome.webNavigation.onErrorOccurred.addListener(details => {
      if (details.frameId !== 0) return;
      const state = this.documents.get(details.tabId) ?? this.newDocument(details.tabId);
      if (details.documentId && state.documentId && details.documentId !== state.documentId) return;
      state.error = details.error;
      this.changed(details.tabId);
    });
    chrome.tabs.onRemoved.addListener(tabId => this.remove(tabId));
    chrome.tabs.onReplaced.addListener((_added, removed) => this.remove(removed));
  }

  now() { return performance.timeOrigin + performance.now(); }

  newDocument(tabId) {
    const state = { documentId: null, transitionQualifiers: null,
      committedAt: null, contentAt: null, loadedAt: null, error: null };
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
    const anchor = state.anchor;
    const bind = anchor && !anchor.from && observation.anchorFrom && anchor.previousURL === observation.previousURL;
    if (bind) anchor.from = observation.anchorFrom;
    if (anchor && observation.anchorConfirmed && observation.anchorFrom === anchor.from) state.loadedAt ??= anchor.loadedAt;
    state.contentAt = observation.contentPresent === true && Number.isFinite(observation.contentPresentAt) ? observation.contentPresentAt : null;
    this.changed(tabId);
    return Boolean(bind);
  }

  arrival(tabId, documentId, url) {
    const state = this.documents.get(tabId);
    if (!state || state.documentId !== documentId || state.url !== url) return null;
    if (state.error) return { error: state.error };
    const content = state.contentAt !== null;
    // Chrome's loaded event also admits documents whose prose the reader does not recognize.
    // Either event proves arrival, not completion of later script-rendered content.
    if (content) return { by: "content_present" };
    return state.loadedAt !== null ? { by: "document_loaded" } : null;
  }

  remove(tabId) {
    this.documents.delete(tabId);
  }
}
