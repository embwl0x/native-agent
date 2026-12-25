// Blueprint: | `page-agent+survey.js` | What each element of a page is, settled once per read from its parent's facts and its own style |

globalThis.__nativeAgentSurvey = (page, fields) => {
  const { composedParent, elementShadowRoot, isPageContentElement, isClickable, implicitRole, normalizedText, snapshotText } = page;
  const CONTROLS = "button, input, select, textarea, option, label, summary, menu, img, canvas, svg";
  const CONTROL_ROLES = new Set(["button", "checkbox", "combobox", "listbox", "menu", "menubar", "menuitem", "menuitemcheckbox", "menuitemradio",
    "option", "radio", "scrollbar", "searchbox", "slider", "spinbutton", "switch", "tab", "textbox", "treeitem", "img", "graphics-document"]);
  const CLIPPING = ["auto", "scroll", "hidden", "clip"];
  // The facts of the read in progress. They hold for one uninterrupted stretch of reading; an act asks with none and gets the page as it is.
  let held = null;

  function during(facts, work) {
    const outer = held;
    held = facts;
    try { return work(); } finally { held = outer; }
  }

  function reading(work) { return held ? work() : during(new Map(), work); }

  const asked = answer => (...given) => held ? answer(...given) : during(new Map(), () => answer(...given));

  function factsOf(element) {
    let facts = held.get(element);
    if (!facts) held.set(element, facts = {});
    return facts;
  }

  // What an element inherits is settled from the nearest ancestor already settled, downward, without recursion: pages nest deeper than a stack.
  function settled(element, name, settle, parentOf = composedParent) {
    const waiting = [];
    let above;
    for (let current = element; current; current = parentOf(current)) {
      const known = factsOf(current)[name];
      if (known !== undefined) { above = known; break; }
      waiting.push(current);
    }
    while (waiting.length) {
      const current = waiting.pop();
      above = factsOf(current)[name] = settle(current, above);
    }
    return above;
  }

  function once(element, name, make) {
    if (!held) return make();
    const facts = factsOf(element);
    return facts[name] === undefined ? facts[name] = make() : facts[name];
  }

  function computedStyle(element) { return held ? factsOf(element).style ??= getComputedStyle(element) : getComputedStyle(element); }

  function boundingRect(element) { return held ? factsOf(element).rect ??= element.getBoundingClientRect() : element.getBoundingClientRect(); }

  // Opacity 0 held by an unfinished fade (ESPN fades its whole page in) is content appearing, not hidden: Chrome does not run
  // a hidden tab's animations, so the fade never ends there.
  function transparent(element, style = computedStyle(element)) {
    if (Number(style.opacity) !== 0) return false;
    return !element.getAnimations().some(animation => animation.playState !== "finished"
      && animation.effect?.getKeyframes().some(frame => "opacity" in frame));
  }

  function isTextClipped(element, style = computedStyle(element)) {
    const rectangle = style.clip?.match(/^rect\((.*)\)$/);
    if (rectangle) {
      const values = rectangle[1].split(/[\s,]+/).map(Number.parseFloat);
      if (values.length === 4 && (values[2] <= values[0] || values[1] <= values[3])) return true;
    }
    const inset = style.clipPath?.match(/^inset\(([^()]*)\)$/);
    if (!inset) return false;
    const parts = inset[1].split(/\s+round\s+/)[0].trim().split(/\s+/);
    if (parts.length < 1 || parts.length > 4 || parts.some(part => !/^\d+(?:\.\d+)?(?:px|%)?$/.test(part))) return false;
    const [top, right = top, bottom = top, left = right] = parts;
    const box = boundingRect(element);
    const amount = (part, length) => Number.parseFloat(part) * (part.endsWith("%") ? length / 100 : 1);
    return amount(top, box.height) + amount(bottom, box.height) >= box.height
      || amount(left, box.width) + amount(right, box.width) >= box.width;
  }

  function gone(element) {
    return settled(element, "gone", (current, above) => above === true || transparent(current) || isTextClipped(current));
  }

  // Visibility is the element's own: a child of a hidden parent may turn it back on.
  const isVisible = asked(element => once(element, "visible", () => {
    const style = computedStyle(element);
    if (style.display === "none" || style.visibility === "hidden") return false;
    const rect = boundingRect(element);
    return rect.width > 0 && rect.height > 0 && !gone(element);
  }));

  const isUnpictured = asked(element => settled(element, "unpictured", (current, above) => {
    if (above === true || !isPageContentElement(current) || current.hidden || current.getAttribute("aria-hidden") === "true") return true;
    const style = computedStyle(current);
    return style.display === "none" || style.visibility === "hidden" || transparent(current, style);
  }));

  const intersectsViewport = asked(element => {
    const rect = boundingRect(element), parent = composedParent(element);
    const clip = parent ? settled(parent, "clip", clipBelow) : windowClip();
    return Math.min(clip.right, rect.x + rect.width) > Math.max(clip.left, rect.x)
      && Math.min(clip.bottom, rect.y + rect.height) > Math.max(clip.top, rect.y);
  });

  function windowClip() { return { left: 0, top: 0, right: window.innerWidth, bottom: window.innerHeight }; }

  function clipBelow(element, above = windowClip()) {
    // The root and the element that scrolls the viewport clip at the window; their boxes move with the document scroll, so applying
    // them again empties the region after one viewport. A body that scrolls as its own container is a real clipping ancestor and stays.
    if (element === document.documentElement || element === document.scrollingElement) return above;
    const style = computedStyle(element), across = CLIPPING.includes(style.overflowX), down = CLIPPING.includes(style.overflowY);
    if (!across && !down) return above;
    const box = boundingRect(element), left = box.x + element.clientLeft, top = box.y + element.clientTop;
    return { left: across ? Math.max(above.left, left) : above.left, right: across ? Math.min(above.right, left + element.clientWidth) : above.right,
      top: down ? Math.max(above.top, top) : above.top, bottom: down ? Math.min(above.bottom, top + element.clientHeight) : above.bottom };
  }

  const insideNavigation = asked(element => settled(element, "navigation", (current, above) => above === true || startsNavigation(current)));

  function startsNavigation(element) {
    const tag = element.localName, role = element.getAttribute("role");
    if (["nav", "aside"].includes(tag) || ["navigation", "complementary"].includes(role)) return true;
    if ((["ul", "ol"].includes(tag) || role === "list") && isLanguageNavigation(element)) return true;
    const controlled = element.getAttribute("aria-controls")?.trim().split(/\s+/) ?? [];
    if (controlled.some(id => isLanguageNavigation(element.getRootNode().getElementById?.(id)))) return true;
    if (tag !== "a" || !element.hasAttribute("hreflang")) return false;
    const parent = composedParent(element);
    return Boolean(parent) && once(parent, "languagesBeside", () => {
      const peers = [...parent.children];
      return peers.every(peer => peer.matches("a[hreflang]")) && new Set(peers.map(peer => peer.hreflang)).size > 1;
    });
  }

  function isLanguageNavigation(element) {
    return Boolean(element) && once(element, "languages", () => {
      if (!element.querySelector("a[hreflang]")) return false;
      const links = [...element.querySelectorAll("a[href]")];
      return links.length > 0 && links.every(link => link.hasAttribute("hreflang"))
        && new Set(links.map(link => link.hreflang)).size > 1 && !hasUncontrolledWords(element);
    });
  }

  const hasUncontrolledWords = asked(element => {
    if (isClickable(element, element.getAttribute("role") ?? implicitRole(element))) return false;
    return [...element.childNodes].some(child => child.nodeType === 3 ? /[\p{L}\p{N}]/u.test(child.textContent ?? "")
      : child.nodeType === 1 && isPageContentElement(child) && isVisible(child) && hasUncontrolledWords(child));
  });

  const inPageChrome = asked(element => settled(element, "chrome", (current, above) => {
    const role = current.getAttribute("role");
    if (["header", "footer"].includes(current.localName) || ["banner", "contentinfo"].includes(role)) return true;
    return current.localName === "main" || role === "main" ? false : above === true;
  }));

  // Text is drawn where its slot stands: a control's nested label is still control text through slots and shadow hosts.
  function renderedParent(element) { return element.assignedSlot ?? composedParent(element); }

  // Article links outside navigation remain prose, including headings nested inside those links.
  const isReadinessControlText = asked((node, { includeComplementary = true } = {}) => {
    const holder = node.assignedSlot ?? node.parentElement;
    return Boolean(holder) && settled(holder, includeComplementary ? "controlText" : "controlTextAlone", (current, above) => above === true
      || current.matches(CONTROLS) || current.isContentEditable
      || (current.getAttribute("role") ?? "").trim().split(/\s+/).some(role => CONTROL_ROLES.has(role))
      || (includeComplementary ? insideNavigation(current) : current.matches("nav, [role=navigation]"))
      || inPageChrome(current), renderedParent);
  });

  // A page's title or section headings render before its content (x.com shows "Home" over an empty timeline): they are not content.
  const isHeadingText = asked(node => {
    const holder = node.assignedSlot ?? node.parentElement;
    return Boolean(holder) && settled(holder, "headingText", (current, above) => above === true
      || /^h[1-6]$/.test(current.localName) || current.getAttribute("role") === "heading", renderedParent);
  });

  const overlayOf = asked(element => settled(element, "overlay", (current, above) => above || (startsOverlay(current) ? current : null)));

  function startsOverlay(element) {
    const role = element.getAttribute("role");
    if (element.localName === "dialog" || ["dialog", "alertdialog"].includes(role)) return isVisible(element);
    // Scroll-locking a body's layout does not turn the whole article into
    // the dialog covering it. The embedding frame can still be an overlay.
    if (element === document.body || element === document.documentElement || computedStyle(element).position !== "fixed") return false;
    const box = boundingRect(element);
    const width = Math.max(0, Math.min(innerWidth, box.right) - Math.max(0, box.left));
    const height = Math.max(0, Math.min(innerHeight, box.bottom) - Math.max(0, box.top));
    return width > 0 && height > 0 && (width * height >= innerWidth * innerHeight * 0.15
      || (width >= innerWidth * 0.5 && height >= 24) || (height >= innerHeight * 0.5 && width >= 80))
      && isVisible(element) && coversPageContent(element);
  }

  function coversPageContent(element) {
    const box = boundingRect(element);
    const left = Math.max(0, box.left), right = Math.min(innerWidth, box.right);
    const top = Math.max(0, box.top), bottom = Math.min(innerHeight, box.bottom);
    const root = element.getRootNode();
    // A fixed feed can be the page's layout. It is a cover only when the
    // browser's actual stack exposes other page content underneath it.
    return [0.25, 0.5, 0.75].some(fraction => {
      const x = left + (right - left) * fraction, y = top + (bottom - top) * fraction;
      const stack = root.elementsFromPoint(x, y);
      const cover = stack.findIndex(candidate => withinElement(candidate, element));
      return cover >= 0 && stack.slice(cover + 1).some(candidate => candidate !== document.body
        && candidate !== document.documentElement && !withinElement(candidate, element) && !withinElement(element, candidate)
        && !insideNavigation(candidate) && !inPageChrome(candidate) && isVisible(candidate)
        && (elementShadowRoot(candidate) || normalizedText(snapshotText(candidate))));
    });
  }

  function withinElement(element, ancestor) {
    for (let node = element; node; node = composedParent(node)) if (node === ancestor) return true;
    return false;
  }

  // Whether an element stands in any of these, asked of a whole page at one step each.
  function standsIn(elements) {
    const chosen = new Set(elements), name = Symbol("stands in");
    return element => settled(element, name, (current, above) => above === true || chosen.has(current));
  }

  // Each root is searched once per read; what it finds joins every field remembered from earlier reads, so a field that was
  // protected once stays protected when the page stops marking it.
  function protectedField(element) {
    if (!held) return fields.protectedField(element);
    return settled(element, "protected", (current, above) => {
      if (!current.parentElement) fields.rememberProtected(current.getRootNode());
      return fields.isProtected(current) ? current : above ?? null;
    });
  }

  function secretKind(element) { return once(element, "secret", () => fields.secretKind(element)); }

  function readText(element) {
    if (!held || !element) return fields.readText(element);
    if (protectedField(element)) return "";
    return fields.holdsProtected(element) ? fields.readText(element) : element.innerText ?? element.textContent ?? "";
  }

  // A structural address is independent of snapshot budgets and row numbers.
  // Include shadow boundaries and same-tag sibling positions so repeated
  // captures can focus the same place without granting action authority.
  const stableElementPath = asked(element => settled(element, "path", (current, above) => {
    const space = current.namespaceURI === "http://www.w3.org/1999/xhtml" ? "" : `${encodeURIComponent(current.namespaceURI ?? "")}:`;
    const part = `${space}${encodeURIComponent(current.localName)}[${ordinalOf(current)}]`;
    return above === undefined ? part : current.parentElement ? `${above}/${part}` : `${above}/shadow/${part}`;
  }));

  function ordinalOf(element) {
    const facts = factsOf(element);
    if (facts.ordinal === undefined) {
      const counts = new Map();
      for (const sibling of element.parentNode?.children ?? [element]) {
        const key = `${sibling.namespaceURI} ${sibling.localName}`, ordinal = (counts.get(key) ?? 0) + 1;
        counts.set(key, ordinal);
        factsOf(sibling).ordinal = ordinal;
      }
    }
    return facts.ordinal;
  }

  return { reading, during, settled: asked(settled), once, computedStyle, boundingRect, transparent, isTextClipped, isVisible, isUnpictured, intersectsViewport,
    insideNavigation, hasUncontrolledWords, inPageChrome, isReadinessControlText, isHeadingText, overlayOf, withinElement, standsIn,
    protectedField, secretKind, readText, stableElementPath };
};
