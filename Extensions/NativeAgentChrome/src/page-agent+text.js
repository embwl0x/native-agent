// Blueprint: | `page-agent+text.js` | Rendered words and links, names, structure and stable reading places |

globalThis.__nativeAgentText = (page) => {
  const { composedParent, elementShadowRoot, normalizedText, bounded, contentKey, settled, once, computedStyle, boundingRect,
    transparent, isTextClipped, isVisible, isUnpictured, insideNavigation, hasUncontrolledWords, protectedField,
    readText, stableElementPath } = page;
  const elementIdentities = new WeakMap();
  const elementFragments = new WeakMap();
  const fragmentCounts = new Map();
  const allocatedFragments = new Set();
  function snapshotText(element, runs = null) { return once(element, "text", () => textShown(element, runs)); }

  function textShown(element, runs) {
    if (protectedField(element)) return "";

    const kind = elementKind(element);
    if (!isPageContentElement(element) || kind === "image") return "";
    if (isPreformatted(element)) return readText(element);
    if (element.tagName === "TIME") return normalizedText(readText(element));
    const control = ["button", "link", "tab", "menuitem", "heading", "option", "select", "input"].includes(kind);
    const raw = !control && element.children?.length && element.childNodes
      ? (runs ?? inlineText(element)).map((part) => part.text).join("")
      : (["button", "link", "tab", "menuitem", "heading"].includes(kind)
        ? visibleControlText(element) : readText(element));
    return element.querySelector("code") && !element.closest("pre") ? raw : normalizedText(raw);
  }

  function inlineText(element, linkTargets, includeText = () => true) {
    if (protectedField(element)) return [];
    const parts = [];
    const preformatted = isPreformatted(element);
    function visit(parent, link = null, code = false) {
      for (const child of parent.childNodes ?? []) {
        if (child.nodeType === 3) {
          if (!includeText(child)) continue;
          if (link) linkTargets?.set(stableElementPath(link), link);
          parts.push({ text: child.textContent ?? "", ...(link ? { elementPath: stableElementPath(link), href: safeURL(link) } : {}), ...(code ? { code: true } : {}) });
        }
        else if (child.nodeType === 1) {
          if (!isPageContentElement(child) || protectedField(child)) continue;
          if (elementKind(child) === "image") continue;
          if (insideNavigation(child) && !insideNavigation(element)) continue;
          if (child.tagName === "BR") { parts.push({ text: preformatted ? "\n" : " " }); continue; }
          const style = computedStyle(child);
          if (style.display === "none" || style.visibility === "hidden" || transparent(child, style)) continue;
          if (isTextClipped(child, style)) continue;
          if (preformatted || ["inline", "inline-block", "inline-flex", "contents"].includes(style.display)) visit(child, child.tagName === "A" ? child : link, code || child.tagName === "CODE");
        }
      }
    }
    visit(element, element.tagName === "A" ? element : null, element.tagName === "CODE");

    let space = true;
    for (const part of parts) {
      if (preformatted) continue;
      if (!part.code) part.text = part.text.replace(/\s+/g, " ");
      if (space && !part.code) part.text = part.text.replace(/^ /, "");
      if (part.text) space = !part.code && part.text.endsWith(" ");
    }
    if (!preformatted && parts.length && !parts[parts.length - 1].code) parts[parts.length - 1].text = parts[parts.length - 1].text.replace(/ $/, "");
    const joined = [];
    for (const part of parts) {
      const previous = joined[joined.length - 1];
      if (previous && previous.elementPath === part.elementPath && previous.code === part.code) previous.text += part.text;
      else joined.push(part);
    }
    return joined;
  }

  function visibleControlText(element) {
    if (protectedField(element)) return "";
    const navigational = insideNavigation(element);
    if (![...element.querySelectorAll("*")].some(child => isTextClipped(child)
      || transparent(child, computedStyle(child)) || (insideNavigation(child) && !navigational))) {
      return readText(element);
    }
    return [...element.childNodes].map(child => {
      if (child.nodeType === 3) return child.textContent ?? "";
      if (child.nodeType !== 1 || !isPageContentElement(child) || elementKind(child) === "image") return "";
      const style = computedStyle(child);
      if (style.display === "none" || style.visibility === "hidden" || transparent(child, style)
        || isTextClipped(child, style) || (insideNavigation(child) && !insideNavigation(element))) return "";
      if (child.tagName === "BR") return "\n";
      const value = visibleControlText(child);
      return ["inline", "inline-block", "inline-flex", "contents"].includes(style.display) ? value : "\n" + value + "\n";
    }).join("");
  }

  function inlineTextWindow(runs, offset, length) {
    let position = 0;
    return runs.flatMap(part => {
      const start = position; position += part.text.length;
      const text = part.text.slice(Math.max(0, offset - start), Math.max(0, Math.min(part.text.length, offset + length - start)));
      return text ? [{ ...part, text }] : [];
    });
  }

  function fragmentedTextGlyphCounts(elements) {
    const places = new Map(elements.map((element, index) => [element, index])), counts = new Map();
    const runsOnIn = (parent, child) => places.get(child) > places.get(parent) && ["inline", "inline-block"].includes(computedStyle(child).display);
    const plain = element => elementKind(element) === "other" && !element.getAttribute("role")
      && !["PRE", "CODE"].includes(element.tagName) && !element.getAttribute("aria-label") && !element.getAttribute("aria-labelledby")
      && !elementShadowRoot(element) && element.localName !== "slot" && element instanceof HTMLElement
      && !element.isContentEditable && !page.isKeypressable(element, "") && !page.isScrollable(element) && element.draggable !== true;
    return function count(element) {
      const waiting = [element];
      while (waiting.length) {
        const current = waiting[waiting.length - 1];
        if (counts.has(current)) { waiting.pop(); continue; }
        const children = [...current.children];
        if (!plain(current) || !children.every(child => runsOnIn(current, child))) { counts.set(current, null); continue; }
        const unsettled = children.filter(child => !counts.has(child));
        if (unsettled.length) { for (const child of unsettled) waiting.push(child); continue; }
        const glyphs = [...current.childNodes].filter(node => node.nodeType === 3 && [...normalizedText(node.textContent ?? "")].length === 1).length;
        counts.set(current, children.some(child => counts.get(child) === null) ? null
          : children.reduce((sum, child) => sum + counts.get(child), glyphs));
      }
      return counts.get(element);
    };
  }

  function visibleFragmentedText(element) {
    if (protectedField(element)) return "";
    const raw = Array.from(element.childNodes).map((node) => {
      if (node.nodeType === 3) return node.textContent ?? "";
      if (node.nodeType === 1 && node.tagName === "BR") return "\n";
      return node.nodeType === 1 ? visibleFragmentedText(node) : "";
    }).join("");

    // Keep whitespace-only spans, including those with no measurable box.
    // Normalize only after joining so spaces between visible glyphs survive.
    // A glyph must be seen AND on screen: a run crossing the viewport edge
    // keeps only what is in view, as each glyph row did before collapsing.
    return !normalizedText(raw) || isVisible(element) ? raw : "";
  }

  function elementKind(element) {
    const tag = element.tagName.toLowerCase();
    const role = element.getAttribute("role") ?? "";
    if (/^h[1-6]$/.test(tag) || role === "heading") return "heading";
    if (tag === "a" || role === "link") return "link";
    if (tag === "button" || role === "button") return "button";
    if (["input", "textarea"].includes(tag)) return "input";
    if (tag === "select") return "select";
    if (tag === "option") return "option";
    if (["img", "canvas", "svg"].includes(tag) || role === "img" || role === "graphics-document") return "image";
    if (["ul", "ol"].includes(tag)) return "list";
    if (tag === "li") return "listitem";
    if (tag === "article" || role === "article") return "article";
    if (tag === "table" || ["table", "grid", "treegrid"].includes(role)) return "table";
    if (tag === "tr" || role === "row") return "row";
    if (["td", "th"].includes(tag) || ["cell", "gridcell", "columnheader", "rowheader"].includes(role)) return "cell";
    if (tag === "dialog" || role === "dialog" || role === "alertdialog") return "dialog";
    if (role === "menu") return "menu";
    if (role === "menuitem") return "menuitem";
    if (role === "tab") return "tab";
    if (role === "tabpanel") return "tabpanel";
    if (["main", "nav", "aside", "header", "footer", "section"].includes(tag)) return "landmark";
    return "other";
  }

  function implicitRole(element) {
    const kind = elementKind(element);
    return kind === "other" ? "" : kind;
  }

  function accessibleName(element, fallback) {
    if (elementKind(element) === "image") return meaningfulImageName(element);

    if (element.tagName === "TIME") return fallback;
    const name = elementAccessibleName(element, fallback);
    if (elementKind(element) !== "link" || normalizedText(fallback)
      || ((element.hasAttribute("aria-label") || element.hasAttribute("aria-labelledby")) && normalizedText(name))) return name;

    const images = [...element.querySelectorAll("img, [role=img]")].filter(isVisible);
    if (!images.length) return name;
    const imageNames = images.map(meaningfulImageName).filter(Boolean).join(" ");
    if (imageNames) return imageNames;
    const figure = element.closest("figure");
    const caption = figure?.querySelector("figcaption");
    return caption && isVisible(caption) ? normalizedText(readText(caption)) : name;
  }

  function elementAccessibleName(element, fallback) {
    const labelIds = element.getAttribute("aria-labelledby")?.trim().split(/\s+/).slice(0, 12) ?? [];
    const root = typeof element.getRootNode === "function" ? element.getRootNode() : document;
    const labelled = labelIds.map(id => normalizedText(readText(root.getElementById?.(id)))).filter(Boolean).join(" ");
    if (labelled) return labelled;
    return element.getAttribute("aria-label")
      ?? element.getAttribute("alt")
      ?? element.getAttribute("title")
      ?? (element.labels?.[0] ? readText(element.labels[0]) : undefined)
      ?? (element.matches("input, textarea") ? element.getAttribute("placeholder") : null)
      ?? (element.matches("input:is([type=submit i], [type=reset i], [type=button i])") && !protectedField(element) ? element.getAttribute("value") : null)
      ?? fallback;
  }

  // HTML raw-text/inert elements are source, never rendered page prose. In
  // particular, noscript's textContent may be literal tracking-image markup.
  function isPageContentElement(element) {
    return !element.matches("script, style, template, noscript");
  }

  function meaningfulImageName(element) {
    if (isUnpictured(element)) return "";
    const role = element.getAttribute("role");
    if (role === "presentation" || role === "none") return "";
    const rect = boundingRect(element);
    if (rect.width <= 1 && rect.height <= 1) return "";
    if (element.tagName === "IMG" && ((element.naturalWidth === 1 && element.naturalHeight === 1)
      || (element.getAttribute("width") === "1" && element.getAttribute("height") === "1"))) return "";

    const ariaNamed = element.hasAttribute("aria-label") || element.hasAttribute("aria-labelledby");
    if (!ariaNamed && element.hasAttribute("alt") && !element.getAttribute("alt")) return "";

    if (element.tagName === "IMG" && element.complete && element.naturalWidth === 0) return "";
    const authored = normalizedText(elementAccessibleName(element, ""));
    if (authored) return authored;
    const figure = element.closest("figure");
    const caption = figure?.querySelector("figcaption");
    const captionName = caption && isVisible(caption) ? bounded(normalizedText(snapshotText(caption)), 500) : "";
    if (captionName) return captionName;
    const nearby = [element.previousElementSibling, element.nextElementSibling]
      .find(sibling => sibling && isVisible(sibling) && !protectedField(sibling) && sibling.matches("figcaption, h1, h2, h3, h4, p, [role=heading]"));
    const nearbyName = nearby ? bounded(normalizedText(snapshotText(nearby)), 500) : "";
    if (nearbyName) return nearbyName;
    return ["canvas", "svg"].includes(element.localName) ? "Unlabelled chart/graphic" : "Unlabelled image";
  }

  function headingBefore(walk, first, admitted) {
    const before = [...walk.passed, ...walk.elements.slice(0, walk.elements.indexOf(first))];
    return before.findLast(element => admitted(element) && isPageContentElement(element) && isVisible(element) && sectionHeading(element)) ?? null;
  }

  function sectionHeading(element) {
    const kind = elementKind(element);
    if (kind === "heading") return normalizedText(accessibleName(element, snapshotText(element)));
    return "";
  }

  function readingStructure(element) {
    const structure = {};
    if (isPreformatted(element)) structure.preformatted = true;
    if (element.tagName === "TIME") structure.time = true;
    if (elementKind(element) === "link") {
      const name = normalizedText(accessibleName(element, snapshotText(element)));
      const heading = element.querySelector("h1,h2,h3,h4,h5,h6,[role=heading]");
      structure.childTextName = name === normalizedText(visibleControlText(element))
        || (!!heading && name === normalizedText(accessibleName(heading, snapshotText(heading))));
      let previous = element.previousSibling, gap = "";
      while (previous && (previous.nodeType === 8 || (previous.nodeType === 3 && !normalizedText(previous.textContent ?? "")))) {
        if (previous.nodeType === 3) gap = previous.textContent + gap;
        previous = previous.previousSibling;
      }
      if (previous?.nodeType === 1 && elementKind(previous) === "link" && linkURL(element)
        && linkURL(previous) === linkURL(element)) {
        structure.adjacentLinkPath = stableElementPath(previous);
        structure.adjacentLinkGap = normalizedText(gap) || (gap ? " " : "");
      }
    }
    const parent = composedParent(element);
    if (parent) for (const [part, owner] of Object.entries(settled(parent, "structure", structureBelow))) structure[part] = stableElementPath(owner);
    if (elementKind(element) === "cell") {
      structure.tableCellPath = stableElementPath(element);

      // Use HTML's bounded positive span domain for both native and ARIA
      // cells. Page-authored fractions, infinities and unsafe integers cannot
      // become host-side counts; absent/invalid spans occupy one cell.
      const span = (value, maximum) => Number.isSafeInteger(value) && value > 0
        ? Math.min(value, maximum) : 1;
      structure.columnSpan = span(element.colSpan ?? Number(element.getAttribute("aria-colspan")), 1000);
      structure.rowSpan = span(element.rowSpan ?? Number(element.getAttribute("aria-rowspan")), 65534);
    }
    if (elementKind(element) === "row") structure.tableRowPath = stableElementPath(element);
    const heading = settled(element, "controlHeading", (current, above) => current === document.body ? null : headingBeside(current) ?? above ?? null);
    if (heading) structure.sectionControlHeadingPath = stableElementPath(heading);
    return structure;
  }

  function structureBelow(element, above = {}) {
    const kind = elementKind(element), starts = {};
    if (isPreformatted(element) || element.tagName === "TIME" || ["button", "tab", "menuitem"].includes(kind)) starts.textOwnerPath = element;
    if (kind === "link" && normalizedText(accessibleName(element, snapshotText(element))) === normalizedText(visibleControlText(element))) starts.contentLinkPath = element;
    if (kind === "cell") starts.tableCellPath = element;
    if (kind === "row") starts.tableRowPath = element;
    return Object.keys(starts).length ? { ...above, ...starts } : above;
  }

  function headingBeside(element) {
    const previous = element.previousElementSibling;
    const headings = previous ? (elementKind(previous) === "heading" ? [previous]
      : [...previous.children].filter(child => elementKind(child) === "heading")) : [];
    if (headings.length !== 1) return null;
    const heading = headings[0], a = boundingRect(heading), b = boundingRect(element);
    if (Math.min(a.bottom, b.bottom) <= Math.max(a.top, b.top)) return null;
    if (!page.isClickable(element, element.getAttribute("role") ?? implicitRole(element))
      && !element.querySelector("a,button,[role=link],[role=button]")) return null;
    return hasUncontrolledWords(element) ? null : heading;
  }

  function isPreformatted(element) {
    return element.tagName === "PRE" || (element.tagName === "CODE"
      && !["inline", "inline-block", "inline-flex", "contents"].includes(computedStyle(element).display));
  }

  function readingBlock(element) {
    for (let current = element; current; current = composedParent(current)) {
      if (!["inline", "inline-block", "inline-flex", "inline-grid", "contents"].includes(computedStyle(current).display)) return current;
    }
    return element;
  }

  function isRedundantLayoutWrapper(element, kind) {
    if (kind !== "other" || element.getAttribute("role")
      || element.getAttribute("aria-label") || element.getAttribute("aria-labelledby")
      || page.isEditable(element) || page.isKeypressable(element, "") || page.isScrollable(element)
      || element.draggable === true
      || !(element.children?.length > 0)) return false;

    return !Array.from(element.childNodes ?? []).some((node) =>
      node.nodeType === 3 && normalizedText(node.textContent ?? ""));
  }

  function safeValue(element) {
    if (!("value" in element)) return null;
    if (protectedField(element)) return null;
    return bounded(String(element.value ?? ""), 500);
  }

  function linkURL(element) {
    const raw = element.href;
    if (typeof raw !== "string") return null;
    try {
      const parsed = new URL(raw, location.href);
      return parsed.protocol === "http:" || parsed.protocol === "https:" ? parsed.href : null;
    } catch { return null; }
  }

  function safeURL(element) {
    const url = linkURL(element);
    return url && bounded(url, 2_048);
  }

  function readingAnchorKey(element) {
    return contentKey(snapshotText(element) + "\n" + (safeURL(element) ?? ""));
  }

  function readingAnchor(element) {
    if (!elementIdentities.has(element)) elementIdentities.set(element, crypto.randomUUID());
    return { identity: elementIdentities.get(element), key: readingAnchorKey(element) };
  }

  function readableElementFragment(element, sectionName, documentLinkTargets) {
    const slug = value => normalizedText(value).normalize("NFKC")
      .replace(/[^\p{L}\p{N}]+/gu, "-").replace(/^-+|-+$/g, "").slice(0, 96).replace(/-+$/g, "");
    const heading = sectionHeading(element);

    const id = element.id || element.getAttribute("name") || "";
    const semanticID = heading && id && (slug(id).toLocaleLowerCase() === slug(heading).toLocaleLowerCase()
      || isDocumentLinkTarget(element, id, documentLinkTargets));

    const root = element.getRootNode();
    if (semanticID && root.getElementById?.(id) === element) {
      allocatedFragments.add(id);
      elementFragments.set(element, { base: id, fragment: id });
      return id;
    }
    const anchor = semanticID ? id : heading || sectionName || document.title;
    const base = ((semanticID ? anchor : slug(anchor)) || "page")
      .slice(0, 96).replace(/-+$/g, "");
    const retained = elementFragments.get(element);
    if (retained?.base === base) return retained.fragment;
    let ordinal = (fragmentCounts.get(base) ?? 0) + 1;
    let fragment = ordinal === 1 ? base : `${base}-${ordinal}`;
    while (allocatedFragments.has(fragment) || (root.getElementById?.(fragment) && root.getElementById(fragment) !== element)) {
      ordinal++; fragment = `${base}-${ordinal}`;
    }
    fragmentCounts.set(base, ordinal);
    allocatedFragments.add(fragment);
    elementFragments.set(element, { base, fragment });
    return fragment;
  }

  function isDocumentLinkTarget(element, id, documentLinkTargets) {
    const root = element.getRootNode();
    if (!documentLinkTargets.has(root)) {
      const targets = new Set(), current = new URL(location.href);
      for (const link of root.querySelectorAll?.("a[href]") ?? []) {
        try {
          const target = new URL(link.getAttribute("href"), location.href);
          if (target.origin === current.origin && target.pathname === current.pathname && target.search === current.search
            && target.hash) targets.add(decodeURIComponent(target.hash.slice(1)));
        } catch {}
      }
      documentLinkTargets.set(root, targets);
    }
    return documentLinkTargets.get(root).has(id);
  }

  function headingLevel(element) {
    const tag = element.tagName.toLowerCase();
    if (/^h[1-6]$/.test(tag)) return Number(tag[1]);
    const value = Number(element.getAttribute("aria-level"));
    return Number.isInteger(value) && value >= 1 && value <= 9 ? value : null;
  }

  function continuedAnchor({ cursor }, elements) {
    return cursor?.anchor && elements.find(element => elementIdentities.get(element) === cursor.anchor.identity
      && readingAnchorKey(element) === cursor.anchor.key);
  }

  function rowReader(elements, representedLinks) {
    const glyphCount = fragmentedTextGlyphCounts(elements), collapsedText = new Set();
    return (element, textOffset) => {
      let moved = false;
      if (collapsedText.has(element)) {
        for (const child of element.children) collapsedText.add(child);
        return null;
      }
      if (!isPageContentElement(element) || !isVisible(element)) return null;
      const protectedBy = protectedField(element);
      const kind = elementKind(element);
      if (protectedBy && kind === "option") return null;
      if (kind === "image" && !meaningfulImageName(element)) return null;
      if (kind === "link" && representedLinks.has(stableElementPath(element))) return null;
      const fragmented = element.children.length > 0 && glyphCount(element) >= 2 && !element.closest("pre, code");
      const linksByPath = new Map();
      const runs = fragmented ? [] : inlineText(element, linksByPath);
      const fullText = protectedBy ? "" : fragmented ? normalizedText(visibleFragmentedText(element)) : snapshotText(element, runs);
      if (textOffset > fullText.length) { moved = true; textOffset = 0; }
      let text = fullText.slice(textOffset);
      let name = bounded(accessibleName(element, text), 500);
      if (kind === "image") {
        const box = boundingRect(element);
        const visual = ["canvas", "svg"].includes(element.localName) ? "chart/graphic" : "image";
        name = `${name} (${visual}, ${Math.round(box.width)} × ${Math.round(box.height)} CSS px)`;
      }

      if (!fragmented && !text && isRedundantLayoutWrapper(element, kind)) return null;
      if (fragmented) for (const child of element.children) collapsedText.add(child);
      if (fragmented && !text) return null;
      if (!name && !text && kind === "other") return null;
      return { name, text, textOffset, moved, runs, linksByPath, protectedBy, fullText, fragmented };
    };
  }

  return { snapshotText, inlineText, inlineTextWindow, elementKind, implicitRole, accessibleName, isPageContentElement,
    headingBefore, sectionHeading, readingStructure, readingBlock, safeValue, linkURL, safeURL, readingAnchor,
    continuedAnchor, readableElementFragment, headingLevel, rowReader };
};
