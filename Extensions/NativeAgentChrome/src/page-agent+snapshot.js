// Blueprint: | `page-agent+snapshot.js` | One frame capture, continuations and the shared cost of prose, choices and their targets |

globalThis.__nativeAgentSnapshot = (page, order, documentReader) => {
  const { generation, during, overlayOf, pageError, nextTask, continuedAnchor, modalName, isVisible, protectedField, normalizedText,
    snapshotText, accessibleName, readingAnchor, headingBefore, sectionHeading, bounded, stableElementPath, boundingRect, implicitRole,
    withinElement, snapshotActions, composedParent, readableElementFragment, elementKind, readingStructure, safeValue, headingLevel,
    isEffectivelyDisabled, ariaBoolean, nullableAriaBoolean, isEditable, safeURL, finite, rowReader, readingBlock, form, inlineTextWindow,
    computedStyle, readText, retain } = page;
  const { readingElementWalk, readingScope, readingViewport, compareReadingPosition } = order;
  const { requireReading, documentKind, pruneObservedShadowRoots, observeShadowRoots, roots, access, readinessOf,
    pageReadiness, contentArrival, waits, scroll } = documentReader;
  const READ_SLICE_MS = 40;

  async function readFrame(message) {
    const embedding = await documentReader.embedding(message.frameReadId);
    requireReading(message);
    if (embedding.cancelled) throw pageError("frame_unreadable", "The embedding read ended before capture.");
    const kind = documentKind();
    if (kind !== "dom" && window === window.top && message.passive !== true) return { document: { kind }, layers: {} };
    const restarted = message.expectedTopURL !== undefined && message.expectedTopURL !== location.href;
    if (restarted) message = { ...message, identityOnly: false, readCursor: null, find: message.explicitFind };
    const read = { message, embedding, restarted, kind, facts: new Map(), documentLinkTargets: new WeakMap(), seen: generation(), view: windowView(),
      moved: false, scrolled: false, overlayFor: embedding.overlay === true ? () => document.documentElement : overlayOf };
    const scrolled = () => { read.scrolled = true; };
    window.addEventListener("scroll", scrolled, { capture: true, passive: true });
    try {
      const places = during(read.facts, () => message.layers.map(readLayer => readingPlace(message, readLayer)));
      const walks = new Map();
      for (const place of places) {
        const { root, target } = place;
        if (!walks.has(target)) {
          const walk = during(read.facts, () => readingElementWalk([root], target, { maximum: page.readLimit, overlayFor: read.overlayFor }));
          walks.set(target, { walk, first: await descend(read, walk) });
        }
        const { walk, first } = walks.get(target);
        place.walk = first;
        place.viewport = first;
        if (first.truncated && place.start && !during(read.facts, () => continuedAnchor(place, first.elements))) {
          walk.resumeAt(place.start);
          place.walk = await descend(read, walk);
        }
      }
      return during(read.facts, () => captureLayers(read, places));
    } finally { window.removeEventListener("scroll", scrolled, { capture: true }); }
  }

  async function descend(read, walk) {
    pruneObservedShadowRoots();
    for (;;) {
      const done = during(read.facts, () => walk.advance(performance.now() + READ_SLICE_MS));
      observeShadowRoots(walk.shadowRoots);
      if (done) return walk.finish();
      await nextTask();
      requireReading(read.message);
      const view = windowView();
      if (read.seen === generation() && !read.scrolled && read.view === view) continue;
      Object.assign(read, { seen: generation(), scrolled: false, view, moved: true });
      read.facts.clear();
    }
  }

  // A hidden tab's scroll event can wait for its next frame, so the offsets are asked as well.
  function windowView() { return [window.scrollX, window.scrollY, window.innerWidth, window.innerHeight].join(); }

  function captureLayers(read, places) {
    const { message } = read, layers = {}, scopes = new Map();
    let { maxNodes, maxTextChars, find } = message, askedAccess;
    for (const place of places) {
      if (!scopes.has(place.walk)) scopes.set(place.walk, readingScope(message.scope ?? "page", place.walk,
        { viewportRoot: place.viewportRoot, overlayFor: read.overlayFor }));
      const scope = scopes.get(place.walk), identityOnly = place.readLayer === "content" && message.identityOnly === true;
      if (askedAccess === undefined) askedAccess = read.kind === "dom" && message.passive !== true ? access(roots(), scope.modals) : null;
      const layer = createSnapshot({ ...message, maxNodes, maxTextChars, find, identityOnly }, read, place, scope, askedAccess);
      layers[place.readLayer] = layer;
      if (layer.deferred) break;
      if (window === window.top && place.readLayer === "content" && read.kind === "dom") {
        const readiness = document.body && place.root === document.body && !place.start && !read.moved
          ? readinessOf("main_content", place.walk, scope.inRegion) : pageReadiness("main_content");
        layer.reading.arrival = contentArrival(readiness);
      }
      if (identityOnly) continue;
      if (layer.reading.find?.matched) find = undefined;
      maxNodes -= layer.nodes.length;
      maxTextChars -= layer.spent.chars;
      if (layer.readMore || place.cursor?.elementOnly || maxNodes <= 0 || maxTextChars <= 0) break;
    }
    return { document: { kind: read.kind }, layers, waited: waits.holdsNow(message.actionId), ...(read.restarted ? { restarted: true } : {}) };
  }

  function readingPlace(message, readLayer) {
    const given = readLayer === message.cursorLayer ? message.readCursor ?? null : null;
    let pageMoved = Boolean(given && (given.frameURL ?? given.url) !== location.href);
    const viewportObservationId = !pageMoved && given?.viewportObservationId;
    const observation = scroll.observationFor(viewportObservationId, message.tabId);
    if (viewportObservationId && !observation) pageMoved = true;
    const target = observation?.target ?? window;
    const viewportRoot = observation?.target === window ? document.body : observation?.target;
    const view = readingViewport(target);
    let cursor = !pageMoved ? given : null;
    if (cursor?.position && (cursor.position.scrollX !== view.scrollX || cursor.position.scrollY !== view.scrollY)) {
      pageMoved = true;
      cursor = null;
    }
    const start = cursor?.position ?? (readLayer === "overlay" ? {
      overlay: true, scrollX: view.scrollX, scrollY: view.scrollY,
      distance: 0, y: -Number.MAX_SAFE_INTEGER, x: -Number.MAX_SAFE_INTEGER,
      flow: [0, 0, -Number.MAX_SAFE_INTEGER, -Number.MAX_SAFE_INTEGER], ordinal: 0,
    } : null);
    return { readLayer, observation, target, viewportRoot, root: viewportRoot ?? document.body, cursor, pageMoved, start };
  }

  function createSnapshot(message, read, place, scope, askedAccess) {
    const snapshotId = crypto.randomUUID();
    const start = locateRows(message, read, place, scope);
    const rows = captureRows(message, read, place, start);
    if (rows.deferred) return rows;
    const snapshot = describeLayer(snapshotId, message, read, place, scope, askedAccess, start, rows);
    retain(message, snapshotId, rows.drafts, start.modalNames, place.walk);
    return snapshot;
  }

  function locateRows(message, read, place, scope) {
    const { overlayFor } = read;
    const { readLayer, observation, walk } = place, { modals } = scope;
    let { cursor } = place;
    let pageMoved = place.pageMoved || read.moved;
    const inLayer = element => Boolean(overlayFor(element)) === (readLayer === "overlay");
    let { admits } = scope;
    let candidates = message.identityOnly ? [] : walk.elements.filter(element => inLayer(element) && admits(element));
    const modalNames = new Map(modals.map(modal => [modal, modalName(modal)]));
    const viewportChanged = observation ? scroll.changed(observation, place.viewport) : null;

    if (cursor?.anchor) {
      const anchor = continuedAnchor(place, candidates);
      if (anchor) {
        const position = walk.positions.get(anchor);
        if (compareReadingPosition(position, cursor.position) !== 0) pageMoved = true;
        cursor = { ...cursor, position };
      } else pageMoved = true;
    }
    if (cursor?.position) candidates = candidates.filter(element => compareReadingPosition(walk.positions.get(element), cursor.position) >= 0);
    const continuedElement = cursor?.position && candidates.find(element => compareReadingPosition(walk.positions.get(element), cursor.position) === 0);
    if (cursor?.position && !continuedElement) pageMoved = true;
    if (cursor?.elementOnly === true) {
      if (continuedElement?.tagName.toLowerCase() === "select") candidates = [continuedElement];
      else { pageMoved = true; cursor = null; }
    }
    const find = message.identityOnly ? undefined : message.find ?? cursor?.find;
    let found = false;
    if (find) {
      const needle = normalizedText(find).toLocaleLowerCase();
      const matches = element => isVisible(element) && !protectedField(element)
        && normalizedText(snapshotText(element) || accessibleName(element, "")).toLocaleLowerCase().includes(needle);
      let index = candidates.findIndex(matches);
      if (index < 0 && message.scope === "main_content") {
        const whole = walk.elements.filter(element => inLayer(element)
          && (!cursor?.position || compareReadingPosition(walk.positions.get(element), cursor.position) >= 0));
        const at = whole.findIndex(matches);
        if (at >= 0) { candidates = whole; index = at; admits = () => true; }
      }
      found = index >= 0;
      candidates = found ? candidates.slice(index) : [];
    }
    return { cursor, pageMoved, inLayer, admits, candidates, modalNames, viewportChanged, continuedElement, find, found };
  }

  function captureRows(message, read, place, start) {
    const { maxNodes, maxTextChars } = message;
    const { readLayer, observation, walk } = place;
    const { cursor, inLayer, admits, candidates, modalNames, continuedElement, find, found } = start;
    let { pageMoved } = start;
    const drafts = [];
    const nodeIdByElement = new Map();
    const truncationReasons = [];
    if (!read.embedding.known) truncationReasons.push("frame_overlay_unavailable");
    const readAt = (element, offsets = {}) => ({ position: walk.positions.get(element), readLayer,
      anchor: readingAnchor(element),
      ...(find && !found ? { find } : {}),
      ...(observation ? { viewportObservationId: observation.id } : {}), name: sectionName, ...offsets });
    let nextRead = null;
    let aggregateNodeText = 0;
    const nodeByteBudget = Math.max(12_000, maxTextChars);
    const utf8 = new TextEncoder();
    let aggregateNodeBytes = 0;
    const opened = candidates.length ? headingBefore(walk, candidates[0], element => inLayer(element) && admits(element)) : null;
    let sectionName = bounded(opened ? sectionHeading(opened) : document.title, 160);
    let sectionStart = null, paragraphStart = null, paragraph = null;
    const sectionPath = () => { const heading = sectionStart?.element ?? opened; return heading && stableElementPath(heading); };
    const representedLinks = new Set();
    const checkpoint = (element) => ({ element, count: drafts.length, chars: aggregateNodeText,
      bytes: aggregateNodeBytes, sectionName,
      hasContent: drafts.some(({ node }) => !["heading", "landmark", "article"].includes(node.kind) && (node.text || node.name)) });
    const foldAtBoundary = () => {
      const boundary = sectionStart?.hasContent ? sectionStart : paragraphStart?.count > 0 ? paragraphStart : null;
      if (!boundary) return false;
      drafts.length = boundary.count;
      aggregateNodeText = boundary.chars; aggregateNodeBytes = boundary.bytes;
      nextRead = readAt(boundary.element, { textOffset: 0, name: boundary.sectionName });
      return true;
    };
    if (walk.truncated) truncationReasons.push("walk_limit");

    const draftNode = draftWriter(read, readLayer, modalNames, drafts, nodeIdByElement);
    const readRow = rowReader(candidates, representedLinks);
    for (const element of candidates) {
      const row = readRow(element, element === continuedElement ? (cursor?.textOffset ?? 0) : 0);
      if (!row) continue;
      const { textOffset, runs, linksByPath, protectedBy, fullText, fragmented } = row;
      let { name, text } = row;
      pageMoved ||= row.moved;
      const heading = sectionHeading(element);
      if (heading) { sectionName = bounded(heading, 160); sectionStart = checkpoint(element); }
      const block = readingBlock(element);
      if (block !== paragraph) { paragraph = block; paragraphStart = checkpoint(element); }
      if (drafts.length >= maxNodes) {
        truncationReasons.push("node_limit");
        if (!foldAtBoundary()) nextRead = readAt(element, { textOffset: 0 });
        break;
      }
      let optionOffset = element === continuedElement ? (cursor?.optionOffset ?? 0) : 0;
      if (element.options && optionOffset > element.options.length) { pageMoved = true; optionOffset = 0; }
      const select = element.localName === "select" ? form.selectRead(element, optionOffset) : null;
      const selectInfo = select?.info;
      if (selectInfo) name = bounded(accessibleName(element, fullText), 500);
      const choices = fitChoices(selectInfo, optionOffset, name, text, maxTextChars - aggregateNodeText,
        nodeByteBudget - aggregateNodeBytes, utf8);
      if (choices.failure) {
        truncationReasons.push("text_limit");
        if (!drafts.length) return { deferred: choices.failure, limit: "text_limit", find };
        if (!foldAtBoundary()) nextRead = readAt(element, { textOffset, optionOffset, ...(cursor?.elementOnly ? { elementOnly: true } : {}) });
        break;
      }
      const { choiceChars, choiceBytes, next } = choices;
      const elementMore = next && { url: location.href, ...readAt(element, { elementOnly: true,
        textOffset: textOffset + next.end, optionOffset: next.option }) };
      if (next) text = text.slice(0, next.end);

      const groupFor = value => {
        const inline = inlineTextWindow(runs, textOffset, value.length);
        const proofs = [];
        for (const path of new Set(inline.map(part => part.elementPath).filter(Boolean))) {
          const link = linksByPath.get(path);
          if (!link) throw pageError("inline_proof_unavailable", "An inline link lost its action evidence during capture.");
          if (link === element || nodeIdByElement.has(link)) continue;
          const text = snapshotText(link), name = bounded(accessibleName(link, text), 500);
          proofs.push({ link, text, name, path });
        }
        const chars = name.length + value.length + choiceChars + proofs.reduce((sum, proof) => sum + 2 * proof.name.length, 0);
        const bytes = utf8.encode(name + value).length + choiceBytes + proofs.reduce((sum, proof) => sum + 2 * utf8.encode(proof.name).length, 0);
        return { inline, proofs, chars, bytes, fits: drafts.length + 1 + proofs.length <= maxNodes
          && aggregateNodeText + chars <= maxTextChars && aggregateNodeBytes + bytes <= nodeByteBudget };
      };
      let group = groupFor(text);
      if (!group.fits) {
        const limit = drafts.length + 1 + group.proofs.length > maxNodes ? "node_limit" : "text_limit";
        truncationReasons.push(limit);
        if (foldAtBoundary()) break;
        const characters = Array.from(text);
        let low = 0, high = characters.length;
        while (low < high) {
          const middle = Math.ceil((low + high) / 2);
          if (groupFor(characters.slice(0, middle).join("")).fits) low = middle;
          else high = middle - 1;
        }
        const prefix = characters.slice(0, low).join("");
        group = groupFor(prefix);
        if (!group.fits || (!prefix && text)) {
          if (!drafts.length) return { limit, find,
            deferred: "The read budget cannot hold the next prose character and its link proof. Increase max_nodes or max_text_chars." };
          nextRead = readAt(element, { textOffset, optionOffset });
          break;
        }
        text = prefix;
        nextRead = readAt(element, { textOffset: textOffset + text.length, optionOffset });
      }
      aggregateNodeText += group.chars;
      aggregateNodeBytes += group.bytes;

      draftNode(element, {
        readPosition: walk.positions.get(element),
        name,
        text,
        textOffset,
        sectionName,
        sectionPath: sectionPath(),
        paragraphPath: stableElementPath(paragraph),
        inlineText: group.inline,
        inline: ["inline", "inline-block", "contents"].includes(computedStyle(element).display),
        ...(selectInfo ? { select: selectInfo } : {}),
        ...(elementMore ? { more: elementMore } : {}),
        ...(!protectedBy && element.validity ? {
          formState: {
            required: element.required === true,
            readOnly: element.readOnly === true,
            valid: element.validity.valid === true,
            failures: ["valueMissing", "typeMismatch", "patternMismatch", "tooLong", "tooShort", "rangeUnderflow", "rangeOverflow", "stepMismatch", "badInput", "customError"]
              .filter((key) => element.validity[key] === true),
          },
        } : {}),
      }, fragmented ? snapshotText(element) : fullText, select);
      for (const proof of group.proofs) draftNode(proof.link, {
        readPosition: walk.positions.get(element), textOffset, sectionName,
        sectionPath: sectionPath(),
        paragraphPath: stableElementPath(paragraph),
        parentNodeId: null, name: proof.name, text: proof.name, inlineProof: true,
      }, proof.text);
      for (const part of group.inline) if (part.elementPath) representedLinks.add(part.elementPath);
      if (nextRead) break;
    }
    if (!message.identityOnly && !cursor?.elementOnly && !nextRead && walk.nextElement
      && inLayer(walk.nextElement)
      && (!cursor?.position || compareReadingPosition(walk.positions.get(walk.nextElement), cursor.position) > 0)) {
      const nextSection = bounded(sectionHeading(walk.nextElement) || sectionName, 160);
      if (!foldAtBoundary()) nextRead = readAt(walk.nextElement, { textOffset: 0, name: nextSection });
    }
    return { drafts, truncationReasons, pageMoved, nextRead, spent: { chars: aggregateNodeText, bytes: aggregateNodeBytes } };
  }

  function draftWriter(read, readLayer, modalNames, drafts, nodeIdByElement) {
    const { embedding, overlayFor } = read, modals = [...modalNames.keys()];
    return function draftNode(element, presentation, fullText, select) {
      const nodeId = "n" + (drafts.length + 1), readAnchor = readingAnchor(element);
      nodeIdByElement.set(element, nodeId);
      const rect = boundingRect(element);
      const role = element.getAttribute("role") ?? implicitRole(element);
      const blockedByModal = modals.length > 0 && (modals.length !== 1 || !withinElement(element, modals[0]));
      const blockingDialogs = blockedByModal ? modals.filter(modal => !withinElement(element, modal))
        .map(modal => modalNames.get(modal)).filter(Boolean) : [];
      const actions = snapshotActions(element, role, blockedByModal);
      let parent = composedParent(element);
      while (parent && !nodeIdByElement.has(parent)) parent = composedParent(parent);
      const node = {
        nodeId, elementIdentity: readAnchor.identity, elementPath: stableElementPath(element),
        readAnchor, readLayer,
        addressFragment: readableElementFragment(element, presentation.sectionName, read.documentLinkTargets),
        parentNodeId: parent ? nodeIdByElement.get(parent) : null,
        kind: elementKind(element), role, ...readingStructure(element), value: safeValue(element),
        overlay: Boolean(overlayFor(element)),
        ...(!embedding.known ? { overlayUnknown: true } : {}),
        level: headingLevel(element), visible: true,
        states: {
          disabled: isEffectivelyDisabled(element), checked: ariaBoolean(element, "aria-checked", "checked"),
          selected: protectedField(element) ? null : ariaBoolean(element, "aria-selected", "selected"),
          expanded: nullableAriaBoolean(element.getAttribute("aria-expanded")), editable: isEditable(element), blockedByModal,
          ...(blockingDialogs.length ? { blockingDialogs } : {}),
        },
        actions, url: safeURL(element), scrollable: actions.includes("scroll"),
        bounds: { x: finite(rect.x), y: finite(rect.y), width: Math.max(0, finite(rect.width)), height: Math.max(0, finite(rect.height)) },
        ...presentation,
      };
      drafts.push({ node, element, fullText, select });
    };
  }

  function fitChoices(selectInfo, optionOffset, name, text, charsLeft, bytesLeft, utf8) {
    if (!selectInfo) return { choiceChars: 0, choiceBytes: 0 };
    let optionChars = 0, optionBytes = 0;
    const optionCosts = selectInfo.options.map((option, index) => {
      const json = JSON.stringify(option), comma = Number(index > 0);
      const chars = json.length + comma, bytes = utf8.encode(json).length + comma;
      optionChars += chars; optionBytes += bytes;
      return { chars, bytes };
    });
    let envelopeSize = selectEnvelopeSize(selectInfo), next;
    if (optionOffset || selectInfo.optionsTruncated || name.length + text.length + optionChars + envelopeSize > charsLeft
      || utf8.encode(name + text).length + optionBytes + envelopeSize > bytesLeft) {
      selectInfo.optionOffset = optionOffset;
      envelopeSize = selectEnvelopeSize(selectInfo);
      const room = charsLeft - name.length;
      const byteRoom = bytesLeft - utf8.encode(name).length;
      const offered = selectInfo.options.length;
      while (selectInfo.options.length && (optionChars + envelopeSize > room || optionBytes + envelopeSize > byteRoom)) {
        selectInfo.options.pop();
        const { chars, bytes } = optionCosts[selectInfo.options.length];
        optionChars -= chars; optionBytes -= bytes;
        if (!selectInfo.optionsTruncated) {
          selectInfo.optionsTruncated = true;
          envelopeSize = selectEnvelopeSize(selectInfo);
        }
      }
      if (optionChars + envelopeSize > room || optionBytes + envelopeSize > byteRoom || (offered && !selectInfo.options.length)) {
        return { failure: "The read budget cannot hold this control's name and next choice. Increase max_text_chars." };
      }
      const textRoom = room - optionChars - envelopeSize, textByteRoom = byteRoom - optionBytes - envelopeSize;
      let end = 0, bytes = 0;
      for (const character of text) {
        const size = utf8.encode(character).length;
        if (end + character.length > textRoom || bytes + size > textByteRoom) break;
        end += character.length; bytes += size;
      }
      const nextOption = optionOffset + selectInfo.options.length;
      if (end < text.length || nextOption < selectInfo.optionCount) {
        if (!end && nextOption === optionOffset) {
          return { failure: "The read budget cannot hold the next character. Increase max_text_chars." };
        }
        next = { end, option: nextOption };
      } else if (!optionOffset) {
        delete selectInfo.optionOffset;
        envelopeSize = selectEnvelopeSize(selectInfo);
      }
    }
    return { choiceChars: optionChars + envelopeSize, choiceBytes: optionBytes + envelopeSize, next };
  }

  function describeLayer(snapshotId, message, read, place, scope, askedAccess, start, rows) {
    const { maxTextChars } = message, { embedding } = read, { mainContentAvailable } = scope;
    const { observation, walk } = place, { find, found, viewportChanged } = start;
    const { drafts, pageMoved, truncationReasons, nextRead, spent } = rows;
    const nodes = [], sections = new Set();
    let length = !drafts.length && !find && !document.body?.children?.length ? normalizedText(readText(document.body)).length : 0;
    for (const { node } of drafts) {
      nodes.push(node);
      if (node.inlineProof) continue;
      if (node.sectionName) sections.add(node.sectionName);
      const text = node.text || node.name;
      if (text) length += text.length + (length ? 1 : 0);
    }
    if (length > maxTextChars) truncationReasons.push("text_limit");
    return {
      snapshotId,
      tabId: message.tabId,
      userSequence: message.userSequence,
      capturedAt: new Date().toISOString(),
      url: location.href,
      title: bounded(document.title ?? "", 1_024),
      ...(read.kind === "dom" ? {} : { document: { kind: read.kind, ...(read.kind === "pdf" ? { status: "unread" } : {}) } }),
      access: askedAccess,
      language: bounded(document.documentElement?.lang ?? navigator.language ?? "", 64),
      rendering: {
        visibility: ["visible", "hidden"].includes(document.visibilityState) ? document.visibilityState : "unknown",
        readyState: ["loading", "interactive", "complete"].includes(document.readyState) ? document.readyState : "unknown",
        scope: "rendered_dom_only",
      },
      reading: { scope: message.scope ?? "page", mainContentAvailable,
        overlayKnown: embedding.known,
        ...(find ? { find: { text: find, matched: found, walkLimited: walk.truncated } } : {}),
        sections: [...sections],
        fromViewport: true, pageMoved, viewportObservationId: observation?.id ?? null,
        ...(observation ? { viewportChanged } : {}) },
      viewport: {
        width: finite(window.innerWidth),
        height: finite(window.innerHeight),
        scrollX: finite(window.scrollX),
        scrollY: finite(window.scrollY),
        documentWidth: finite(document.documentElement?.scrollWidth),
        documentHeight: finite(document.documentElement?.scrollHeight),
      },
      summary: {
        truncationReasons: [...new Set(truncationReasons)],
        gaps: embedding.known ? [] : [{ code: "frame_overlay_unavailable",
          message: embedding.cause }],
      },
      nodes,
      spent,
      readMore: nextRead ? { url: location.href, ...nextRead, name: bounded(normalizedText(nextRead.name || "Remaining page"), 160) } : null,
      frame: {
        name: bounded(frameName(), 500),
        url: location.href,
        origin: self.origin,
      },
    };
  }

  function selectEnvelopeSize(selectInfo) {
    return JSON.stringify({ ...selectInfo, options: [] }).length;
  }

  function frameName() {
    try {
      return document.title || window.name || document.documentElement?.getAttribute("aria-label") || "";
    } catch {
      return document.title || "";
    }
  }

  return readFrame;
};
