// Blueprint: | `page-agent+order.js` | The one descent through a page in reading order, its columns, and the regions a read is about |

globalThis.__nativeAgentOrder = (page, survey) => {
  const { composedParent, elementShadowRoot, isPageContentElement, elementKind, openModals, normalizedText, finite, pageError } = page;
  const { computedStyle, boundingRect, isVisible, insideNavigation, inPageChrome, isReadinessControlText, overlayOf, standsIn, protectedField } = survey;
  const MAINS = "main, [role=main], [role=feed]";
  const ARTICLES = "article, [role=article], [role=document], [itemprop~=articleBody]";

  function readingViewport(target) {
    const box = target === window ? null : boundingRect(target);
    return {
      left: box ? Math.max(0, box.left + target.clientLeft) : 0,
      top: box ? Math.max(0, box.top + target.clientTop) : 0,
      right: box ? Math.min(window.innerWidth, box.left + target.clientLeft + target.clientWidth) : window.innerWidth,
      bottom: box ? Math.min(window.innerHeight, box.top + target.clientTop + target.clientHeight) : window.innerHeight,
      scrollX: finite(target === window ? window.scrollX : target.scrollLeft),
      scrollY: finite(target === window ? window.scrollY : target.scrollTop),
    };
  }

  function compareReadingPosition(left, right) {
    const layer = Number(left.overlay === true) - Number(right.overlay === true);
    if (layer) return layer;
    for (let index = 0; index < Math.min(left.flow.length, right.flow.length); index++) {
      const difference = left.flow[index] - right.flow[index];
      if (difference) return difference;
    }
    return left.flow.length - right.flow.length || left.ordinal - right.ordinal;
  }

  // Expand the nearest layout branches first. Offscreen feed rows cannot
  // exhaust the walk before the viewport is reached. On continuation, the
  // already-read prefix does not spend the next window's walk budget. Still
  // descend through it: overflowing children can occupy an unread position.
  // What is not displayed holds nothing to read, so its whole branch is left.
  // A walk can be left and taken up again at any step: advance answers whether it is done.
  function readingElementWalk(roots, target, { maximum = 5_000, start = null, overlayFor = overlayOf } = {}) {
    const heap = [], entries = [], passed = [], shadowRoots = [];
    const seen = new Set(), coincident = new Map(), positions = new Map();
    let view = readingViewport(target), sequence = 0, next = null;
    const geometry = box => ({
      distance: Math.max(0, view.top - box.bottom, box.top - view.bottom)
        + Math.max(0, view.left - box.right, box.left - view.right),
      y: finite(box.top - view.top + view.scrollY), x: finite(box.left - view.left + view.scrollX),
    });
    const prefix = readingPrefixes(geometry, overlayFor);
    const position = function* (element) {
      const groups = yield* prefix(element), place = geometry(boundingRect(element));
      const complementary = insideNavigation(element) || inPageChrome(element);
      return { scrollX: view.scrollX, scrollY: view.scrollY,
        ...(overlayFor(element) ? { overlay: true } : {}),
        ...(complementary ? { complementary: true } : {}),
        ...place, flow: [...groups, Number(complementary), place.distance, place.y, place.x], ordinal: 0 };
    };
    const compare = (a, b) => compareReadingPosition(a.position, b.position) || a.order - b.order;
    const offer = function* (element) {
      if (!element || seen.has(element)) return;
      seen.add(element);
      if (computedStyle(element).display === "none") return;
      const entry = { element, position: yield* position(element), order: sequence++ };
      let index = heap.length;
      heap.push(entry);
      while (index > 0) {
        const parent = (index - 1) >> 1;
        if (compare(heap[parent], entry) <= 0) break;
        heap[index] = heap[parent]; index = parent;
      }
      heap[index] = entry;
    };
    const take = () => {
      const first = heap[0], tail = heap.pop();
      if (heap.length) {
        let index = 0;
        while (index * 2 + 1 < heap.length) {
          let child = index * 2 + 1;
          if (child + 1 < heap.length && compare(heap[child + 1], heap[child]) < 0) child++;
          if (compare(tail, heap[child]) <= 0) break;
          heap[index] = heap[child]; index = child;
        }
        heap[index] = tail;
      }
      return first;
    };
    const visit = function* (entry) {
      const { element, position } = entry;
      const key = [position.overlay === true, position.complementary === true, ...position.flow].join(":");
      position.ordinal = coincident.get(key) ?? 0;
      coincident.set(key, position.ordinal + 1);
      const inWindow = () => !start || compareReadingPosition(position, start) >= 0;
      while (entries.length >= maximum && inWindow()) {
        positions.set(element, position);
        next = element;
        yield;
      }
      if (inWindow()) { positions.set(element, position); entries.push(entry); }
      else if (elementKind(element) === "heading") passed.push(entry);
      if (!isPageContentElement(element) || elementKind(element) === "image") return;
      const shadow = elementShadowRoot(element);
      if (shadow) {
        shadowRoots.push(shadow);
        for (const child of Array.from(shadow.children)) { yield* offer(child); yield; }
      }
      for (const child of Array.from(element.children)) { yield* offer(child); yield; }
    };
    const work = (function* () {
      for (const root of roots) yield* offer(root);
      while (heap.length) yield* visit(take());
    })();
    function advance(until = Infinity) {
      view = readingViewport(target);
      while (!next && !work.next().done) if (!next && until < Infinity && performance.now() >= until) return false;
      return true;
    }
    function finish() {
      const inOrder = list => list.sort(compare).map(entry => entry.element);
      return { elements: inOrder(entries), passed: inOrder(passed), positions, shadowRoots, truncated: next !== null, nextElement: next };
    }
    function resumeAt(position) {
      start = position;
      next = null;
      const first = entries.findIndex(entry => compareReadingPosition(entry.position, start) >= 0);
      for (const entry of entries.splice(0, first < 0 ? entries.length : first)) {
        if (elementKind(entry.element) === "heading") passed.push(entry);
      }
    }
    return { advance, finish, resumeAt, shadowRoots };
  }

  function walkNow(roots, target, options) {
    const walk = readingElementWalk(roots, target, options);
    walk.advance();
    return walk.finish();
  }

  // Geometry identifies sibling columns, not site names or landmark roles.
  // Their shared place in the page precedes the prose-ranked column and its
  // own positions. That same key travels with a fold, so more finishes a
  // column rather than returning to rows beside it at the same height.
  function readingPrefixes(geometry, overlayFor) {
    const prefixes = new WeakMap(), groups = new WeakMap(), prose = new WeakMap();
    let region = 0;
    function* proseSize(root) {
      if (prose.has(root)) return prose.get(root);
      const stack = [root];
      let size = 0, visited = 0;
      while (stack.length && visited++ < 2_000 && size < 32_000) {
        const element = stack.pop();
        if (!isPageContentElement(element) || overlayFor(element) || element.matches("nav, [role=navigation]")
          || inPageChrome(element) || protectedField(element)) continue;
        if (isVisible(element)) for (const node of element.childNodes) {
          if (node.nodeType === 3 && !isReadinessControlText(node, { includeComplementary: false })) size += normalizedText(node.textContent ?? "").length;
        }
        for (const child of [...element.children, ...(elementShadowRoot(element)?.children ?? [])]) { stack.push(child); yield; }
        yield;
      }
      prose.set(root, size);
      return size;
    }
    const around = items => geometry(items.reduce((extent, { box }) => ({ left: Math.min(extent.left, box.left), right: Math.max(extent.right, box.right),
      top: Math.min(extent.top, box.top), bottom: Math.max(extent.bottom, box.bottom) }), { left: Infinity, right: -Infinity, top: Infinity, bottom: -Infinity }));
    const lead = (parent, place, rank) => [Number(insideNavigation(parent) || inPageChrome(parent)), place.distance, place.y, place.x, rank];
    // A row's cells are read in the row's order, each whole. A table says that order in its
    // source; a grid may place its cells anywhere, so there it is the order on screen.
    function* cellRanks(row) {
      const cells = [];
      for (const element of row.children) {
        yield;
        if (elementKind(element) === "cell" && !overlayFor(element) && isVisible(element)) cells.push({ element, box: boundingRect(element) });
      }
      if (row.tagName !== "TR") {
        const beside = Math.max(...cells.map(({ box }) => box.top)) < Math.min(...cells.map(({ box }) => box.bottom));
        cells.sort((a, b) => (beside ? 0 : a.box.top - b.box.top) || a.box.left - b.box.left);
      }
      const place = around(cells);
      return new Map(cells.map(({ element }, rank) => [element, lead(row, place, rank)]));
    }
    function* columns(parent) {
      if (groups.has(parent)) return groups.get(parent);
      if (elementKind(parent) === "row") {
        const cells = yield* cellRanks(parent);
        groups.set(parent, cells);
        return cells;
      }
      const ranks = new Map(), candidates = [];
      let lefts = -Infinity, rights = Infinity;
      for (const element of [...parent.children, ...(elementShadowRoot(parent)?.children ?? [])]) {
        yield;
        if (overlayFor(element) || !isVisible(element)) continue;
        const box = boundingRect(element);
        if (box.width < 80 || box.height < 120) continue;
        candidates.push({ element, box });
        lefts = Math.max(lefts, box.left); rights = Math.min(rights, box.right);
      }
      // A long, vertically stacked list shares one horizontal strip and has
      // no beside pair. Establish that in one pass before considering pairs.
      if (candidates.length < 2 || lefts + 4 < rights) {
        groups.set(parent, ranks);
        return ranks;
      }
      const beside = (a, b) => (a.box.right <= b.box.left + 4 || b.box.right <= a.box.left + 4)
        && Math.min(a.box.bottom, b.box.bottom) - Math.max(a.box.top, b.box.top)
          >= Math.max(80, Math.min(a.box.height, b.box.height) * 0.5);
      const closed = [];
      let open = [];
      for (const item of candidates.sort((a, b) => a.box.top - b.box.top)) {
        let own = { items: [item], reach: [item] };
        const apart = [];
        for (const group of open) {
          const { reach } = group;
          let index = 0;
          while (index < reach.length && !beside(item, reach[index])) {
            yield;
            if (reach[index].box.bottom - item.box.top >= 80) { index++; continue; }
            const last = reach.pop();
            if (index < reach.length) reach[index] = last;
          }
          if (index < reach.length) {
            const [large, small] = own.items.length > group.items.length ? [own, group] : [group, own];
            for (const each of small.items) { yield; large.items.push(each); }
            for (const each of small.reach) { yield; large.reach.push(each); }
            own = large;
          } else (reach.length ? apart : closed).push(group);
        }
        open = [...apart, own];
      }
      for (const { items } of [...closed, ...open]) {
        if (items.length < 2) continue;
        const place = around(items);
        // Vertically stacked siblings beside one rail are one column, too.
        const lanes = [];
        let near = [];
        for (const item of items.sort((a, b) => a.box.left - b.box.left)) {
          near = near.filter(lane => lane.right > item.box.left);
          let lane = near.find(lane => Math.min(lane.right, item.box.right) - Math.max(lane.left, item.box.left)
            >= Math.min(lane.right - lane.left, item.box.width) * 0.5);
          if (!lane) { lane = { left: item.box.left, right: item.box.right, items: [], prose: 0 }; lanes.push(lane); near.push(lane); }
          lane.items.push(item); lane.prose += yield* proseSize(item.element);
          lane.left = Math.min(lane.left, item.box.left); lane.right = Math.max(lane.right, item.box.right);
          yield;
        }
        lanes.sort((a, b) => b.prose - a.prose || a.left - b.left);
        lanes.forEach((lane, rank) => lane.items.forEach(({ element }) => ranks.set(element, lead(parent, place, rank))));
      }
      groups.set(parent, ranks);
      return ranks;
    }
    return function* prefix(element) {
      const waiting = [];
      let current = element;
      while (current && !prefixes.has(current)) { waiting.push(current); current = composedParent(current); }
      while (waiting.length) {
        const next = waiting.pop(), parent = composedParent(next);
        const path = parent ? [...prefixes.get(parent), ...((yield* columns(parent)).get(next) ?? [])] : [];
        const navigation = insideNavigation(next), chrome = inPageChrome(next);
        if ((navigation && (!parent || !insideNavigation(parent))) || (chrome && (!parent || !inPageChrome(parent)))
          || next.matches("menu, [role=menu], [role=tree]")
          || ((navigation || chrome) && next.matches("ul, ol, details, [role=list], [role=group]"))) {
          path.push(...lead(next, geometry(boundingRect(next)), region++));
        }
        prefixes.set(next, path);
      }
      return prefixes.get(element);
    };
  }

  // The regions are passes over what the walk settled: which modals are open, whether the page declares its main content,
  // and which elements a read of this scope admits. The body stands in where no region is declared.
  function contentRegions(roots, around = []) {
    const shown = selector => [...new Set([...roots.flatMap(root => [...root.querySelectorAll(selector)]), ...around.filter(element => element.matches(selector))])]
      .filter(isVisible);
    const mains = shown(MAINS);
    return mains.length ? mains : shown(ARTICLES);
  }

  function readingScope(scope, walk, { viewportRoot = null, overlayFor = overlayOf } = {}) {
    if (!["page", "main_content"].includes(scope)) throw pageError("invalid_snapshot_scope", "Read the page or its semantic main content.");
    const roots = [document, ...new Set(walk.shadowRoots)];
    const modals = openModals(roots);
    const around = [];
    if (viewportRoot) for (let parent = viewportRoot; parent; parent = composedParent(parent)) around.push(parent);
    const regions = contentRegions(roots, around);
    const inRegion = standsIn(regions.length ? regions : [document.body].filter(Boolean)), inModal = standsIn(modals);
    return { modals, inRegion, mainContentAvailable: regions.length > 0,
      // A long sidebar must not spend the content budget before the article.
      admits: element => scope === "page" || Boolean(overlayFor(element)) || inModal(element) || (inRegion(element) && !insideNavigation(element)) };
  }

  return { readingViewport, compareReadingPosition, readingElementWalk, walkNow, contentRegions, readingScope };
};
