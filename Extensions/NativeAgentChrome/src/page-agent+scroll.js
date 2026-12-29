// Blueprint: | `page-agent+scroll.js` | One scroll and the viewport evidence kept until readback |

globalThis.__nativeAgentScroll = (page, { walkNow }) => {
  const { requireActionableSnapshotNode, openModals, finite, pageError, reading, nextTask, isPageContentElement, isVisible,
    intersectsViewport, boundingRect, snapshotText, accessibleName, safeValue, isEffectivelyDisabled, safeURL } = page;
  let scrollObservation = null;

  function observationFor(viewportObservationId, tabId) {
    return viewportObservationId && scrollObservation?.id === viewportObservationId
      && scrollObservation.tabId === tabId
      && (scrollObservation.target === window || scrollObservation.target.isConnected) ? scrollObservation : null;
  }

  async function scrollPage(message) {
    let target = window;
    if (!message.targetNodeId && openModals().length) {
      throw pageError("modal_target_required", "A modal is open; use a fresh scrollable node inside it rather than scrolling the page behind it.");
    }
    if (message.targetNodeId) {
      target = requireActionableSnapshotNode(message.snapshotId, message.targetNodeId, "scroll");
    }
    const position = () => ({
      x: finite(target === window ? window.scrollX : target.scrollLeft),
      y: finite(target === window ? window.scrollY : target.scrollTop),
    });
    const before = position();
    const observation = { id: crypto.randomUUID(), tabId: message.tabId, target, before: reading(() => captureViewport(target)) };
    scrollObservation = observation;

    // `auto` inherits CSS smooth scrolling, so its immediate readback can
    // precede the movement. Explicit instant scrolling also works in inactive
    // tabs without waiting on a throttled animation frame.
    target.scrollBy({ left: message.deltaX, top: message.deltaY, behavior: "instant" });
    const after = position();
    const extent = target === window ? (document.scrollingElement ?? document.documentElement) : target;
    const viewportHeight = target === window ? window.innerHeight : target.clientHeight;
    const maximumY = Math.max(0, finite(extent?.scrollHeight) - finite(viewportHeight));
    const movedX = after.x - before.x;
    const movedY = after.y - before.y;
    let scrollNotification = "browser_managed";
    if ((movedX !== 0 || movedY !== 0) && document.visibilityState === "hidden") {
      // Chrome can defer native scroll events with hidden-page rendering even
      // though layout offsets already changed. Notify ordinary page listeners
      // without activating the tab or manufacturing trusted user input. A later
      // native event is still Chrome's to deliver; never intercept it.
      const eventTarget = target === window ? document : target;
      eventTarget.dispatchEvent(new Event("scroll", { bubbles: target === window }));
      scrollNotification = "supplemental_untrusted_hidden";
    }

    const generation = page.generation();
    if (movedX !== 0 || movedY !== 0) {
      await nextTask();
    }
    return {
      snapshotId: message.snapshotId ?? null,
      targetNodeId: message.targetNodeId ?? null,
      scrolled: movedX !== 0 || movedY !== 0,
      outcome: "succeeded", verification: "page_acknowledged",
      coordinateScope: target === window ? "window" : "element",
      scrollX: after.x,
      scrollY: after.y,
      movedX,
      movedY,
      scrollNotification,
      remainingUp: Math.max(0, after.y),
      remainingDown: Math.max(0, maximumY - after.y),
      atTop: after.y <= 1,
      atBottom: after.y >= maximumY - 1,
      observationScope: "immediate_position_not_feed_completion",
      contentChangedAfterScroll: page.generation() !== generation,
      readCursor: { url: location.href, viewportObservationId: observation.id },
    };
  }

  // Keep the before evidence locally, bound to this exact scroll and tab.
  // The comparison happens in the read itself, so a load between the action
  // reply and readback cannot be mistaken for an unchanged viewport.
  function captureViewport(target, walk = walkNow([target === window ? document.body : target], target)) {
    if (walk.truncated && walk.positions.get(walk.nextElement).distance === 0) return null;
    const rows = walk.elements.filter(element => isPageContentElement(element) && isVisible(element) && intersectsViewport(element)).map(element => {
      const rect = boundingRect(element);
      const text = snapshotText(element);
      return { element, content: JSON.stringify([text, accessibleName(element, text), safeValue(element),
        element.getAttribute("role"), element.getAttribute("aria-expanded"), element.getAttribute("aria-checked"),
        element.getAttribute("aria-selected"), element.checked, element.selected, isEffectivelyDisabled(element),
        element.options ? Array.from(element.options, option => option.selected) : null,
        safeURL(element), rect.x, rect.y, rect.width, rect.height]) };
    });
    return { rows, x: target === window ? window.scrollX : target.scrollLeft,
      y: target === window ? window.scrollY : target.scrollTop };
  }

  function viewportChange(before, after) {
    if (!before || !after) return null;
    return before.x !== after.x || before.y !== after.y || before.rows.length !== after.rows.length
      || before.rows.some((item, index) => item.element !== after.rows[index].element || item.content !== after.rows[index].content);
  }

  return { scrollPage, observationFor, clear: () => { scrollObservation = null; },
    changed: (observation, walk) => viewportChange(observation.before, captureViewport(observation.target, walk)) };
};
