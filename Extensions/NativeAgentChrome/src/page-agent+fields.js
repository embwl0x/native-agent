// Blueprint: | `page-agent+fields.js` | Injected first: which text of a page is protected or never typed, and what a field kept of the text it was sent |

globalThis.__nativeAgentFields = () => {
  const CODE = ':is(:is(input, textarea)[autocomplete~="one-time-code" i], input:is([name^="otp" i], [name^="totp" i], [name$="otp" i], [name*="one-time-code" i], [name*="one_time_code" i], '
    + '[name*="onetimecode" i], [id^="otp" i], [id^="totp" i], [id$="otp" i], [id*="one-time-code" i], [id*="one_time_code" i], [id*="onetimecode" i])'
    + ':not([type="checkbox" i], [type="radio" i], [type="hidden" i], [type="submit" i], [type="button" i], [type="reset" i], [type="image" i], '
    + '[type="email" i], [type="search" i], [type="url" i], [type="file" i]))';
  const CODES = `${CODE}, form:has(${CODE}) input[maxlength="1"], :has(> ${CODE}) > input[maxlength="1"], :has(> * > ${CODE}) > * > input[maxlength="1"]`;
  const SECRET = `input[type="password" i], [autocomplete~="current-password" i], ${CODES}`;
  const PROTECTED = `${SECRET}, [autocomplete*="password" i], [autocomplete*="cc-" i]`;
  const DATES = { date: "2026-12-31", "datetime-local": "2026-12-31T14:30", month: "2026-12", time: "14:30", week: "2026-W52" };
  const EMBEDDED = "iframe, frame, object, embed, fencedframe";
  const remembered = globalThis.__nativeAgentProtected ??= new Map();
  const LANDINGS = {
    landed: { outcome: "succeeded", verification: "verified" },
    reformatted: { outcome: "succeeded", verification: "verified" },
    not_landed: { outcome: "refused", verification: "not_verified", reason: "The field still holds what it held before; the text did not arrive." },
    kept_in_part: { outcome: "value_mismatch", verification: "not_verified", reason: "The field kept only the beginning of the text." },
    changed_by_page: { outcome: "value_mismatch", verification: "not_verified", reason: "The page changed the text: the field now holds something else." },
  };

  function remember(field) {
    const kind = field.matches(SECRET) ? (field.matches(CODES) && field.type !== "password" ? "code" : "password") : "private";
    if (kind !== "private" || !remembered.has(field)) remembered.set(field, kind);
  }

  function guardOf(element, guards) {
    for (let scope = element; scope; scope = scope.getRootNode().host) {
      for (let current = scope; current; current = current.parentElement) {
        if (current.matches(PROTECTED)) remember(current);
        if (remembered.has(current) && guards(remembered.get(current))) return current;
      }
    }
    return null;
  }

  function protectedField(element) { return guardOf(element, () => true); }

  function rememberProtected(root) {
    if (root.nodeType === 1 && root.matches(PROTECTED)) remember(root);
    for (const field of root.querySelectorAll(PROTECTED)) remember(field);
  }

  function isProtected(element) { return remembered.has(element); }

  function holdsProtected(element) { return [...remembered.keys()].some(field => element.contains(field)); }

  function withholds(element) {
    rememberProtected(element);
    return protectedField(element) !== null || holdsProtected(element);
  }

  function protectedAreas() {
    const { width, height, offsetLeft, offsetTop, scale } = window.visualViewport;
    const view = { x: offsetLeft, y: offsetTop, width, height,
      window: { width: window.innerWidth / scale, height: window.innerHeight / scale } };
    if (!/html|xml/.test(document.contentType)) return { view, areas: [], embeds: null };
    const roots = [document], covered = new Set(), areas = [], embeds = [];
    const shadowOf = element => element instanceof HTMLElement
      ? globalThis.chrome?.dom ? chrome.dom.openOrClosedShadowRoot(element) : element.shadowRoot : null;
    const place = (list, element) => {
      const { left, top, right, bottom, width, height } = element.getBoundingClientRect();
      if (width > 0 && height > 0 && right > 0 && bottom > 0 && left < window.innerWidth && top < window.innerHeight) {
        list.push({ x: left, y: top, width, height });
      }
    };
    for (const root of roots) {
      rememberProtected(root);
      for (const element of root.querySelectorAll("*")) {
        const shadow = shadowOf(element);
        if (shadow) roots.push(shadow);
        if (element.matches(EMBEDDED)) place(/^chrome-extension:/.test(element.src ?? "") ? areas : embeds, element);
      }
    }
    const waiting = [...remembered.keys()].filter(field => field.isConnected);
    while (waiting.length) {
      const element = waiting.pop();
      if (covered.has(element)) continue;
      covered.add(element);
      place(areas, element);
      for (const child of element.children) waiting.push(child);
      for (const child of shadowOf(element)?.children ?? []) waiting.push(child);
    }
    return { view, areas, embeds };
  }

  function secretKind(element) {
    if (!["input", "textarea"].includes(element.localName)) return null;
    const guard = guardOf(element, kind => kind !== "private");
    return guard && remembered.get(guard);
  }

  function readText(element) {
    if (!element || protectedField(element)) return "";
    if (!element.querySelector(PROTECTED) && !holdsProtected(element)) {
      return element.innerText ?? element.textContent ?? "";
    }
    return Array.from(element.childNodes, child => {
      if (child.nodeType === 3) return child.textContent;
      if (child.nodeType !== 1 || child.matches("script, style, template, noscript")) return "";
      if (child.localName === "br") return "\n";
      const style = getComputedStyle(child);
      if (style.display === "none" || style.visibility === "hidden") return "";
      return style.display.startsWith("inline") || style.display === "contents" ? readText(child) : "\n" + readText(child) + "\n";
    }).join("");
  }

  function editedLines(host) {
    const lines = [];
    let open = false;
    const line = text => {
      if (!open) lines.push("");
      open = true;
      lines[lines.length - 1] += text;
    };
    const walk = parent => {
      const kept = /^(pre|break-spaces)/.test(getComputedStyle(parent).whiteSpace);
      for (const child of parent.childNodes) {
        if (child.nodeType === 3) {
          const text = child.data.replace(/[\u200b\ufeff]/g, "");
          (kept ? text.replace(/ /g, "\u00a0").split("\n") : [text.replace(/[ \t\r\n]+/g, " ")]).forEach((part, index) => {
            if (index) { line(""); open = false; }
            if (part && (open || part !== " ")) line(part);
          });
        } else if (child.localName === "br") { line(""); open = false; }
        else if (child.nodeType === 1) {
          const { display, visibility } = getComputedStyle(child);
          if (display === "none" || visibility === "hidden") continue;
          const block = !display.startsWith("inline") && display !== "contents";
          if (block) open = false;
          walk(child);
          if (block) open = false;
        }
      }
    };
    walk(host);
    return lines.map(text => text.replace(/^ +| +$/g, "").replace(/ +/g, " ").replace(/\u00a0/g, " "));
  }

  function readField(element) {
    if (element.isContentEditable) return editedLines(element).join("\n");
    return String(element.value ?? "");
  }

  function discloseField(target, after) {
    const { host, before } = target;
    if (target.withheld ||= withholds(host)) return { valueWithheld: true };
    return { valueBefore: before.slice(0, 2000), valueAfter: after.slice(0, 2000),
      valueTruncated: before.length > 2000 || after.length > 2000 };
  }

  function number(text) {
    const parts = /^(-?)(\d+|\d{1,3}(?:[,']\d{2,3})*[,']\d{3})(?:\.(\d*))?$/.exec(text);
    return parts && { whole: parts[1] + parts[2].replace(/[,']/g, ""), fraction: (parts[3] ?? "").replace(/0+$/, ""), pointed: parts[3] !== undefined };
  }

  function sameNumber(kept, sent) {
    const read = text => number(text) ?? number(text.replace(/[.,]/g, mark => mark === "." ? "," : "."));
    const held = read(kept), asked = read(sent);
    return Boolean(held && asked) && held.whole === asked.whole && held.fraction === asked.fraction && (asked.pointed || !held.pointed);
  }

  function bareDigits(text) {
    const bare = text.replace(/(?!^)[-\u2010-\u2015]|[()/]/g, "");
    return bare.split(".").length > 2 ? bare.replace(/\./g, "") : bare;
  }

  function sameDigits(kept, sent) {
    const held = kept.replace(/\s/g, ""), asked = sent.replace(/\s/g, "");
    if (/\p{L}/u.test(held + asked) || !/\d/.test(asked)) return false;
    if (held === asked || sameNumber(held, asked)) return true;
    return (/^[+-]?\d+$/.test(asked) || asked.replace(/\D/g, "").length >= 7) && bareDigits(held) === bareDigits(asked);
  }

  function sameByKind(host, kept, sent) {
    if (!sent || !kept) return false;
    if (host.isContentEditable) return kept === sent.replace(/\u00a0/g, " ");
    if (host.localName !== "input") return false;
    const told = String(host.getAttribute("autocomplete") ?? "").toLowerCase().split(/\s+/);
    if (host.type === "tel" || told.some(token => ["tel", "tel-national", "tel-local", "cc-number", "cc-exp"].includes(token))) return sameDigits(kept, sent);
    if (host.type === "number" || ["numeric", "decimal"].includes(host.inputMode)) return kept === sent || sameNumber(kept.trim(), sent.trim());
    if (told.includes("postal-code")) return kept.replace(/\s/g, "").toLowerCase() === sent.replace(/\s/g, "").toLowerCase();
    if (host.type === "color") return kept === sent.toLowerCase();
    if (Object.hasOwn(DATES, host.type)) return kept.replace(/\D/g, "") === sent.replace(/\D/g, "");
    const lines = [sent.replace(/\n/g, ""), sent.replace(/\n/g, " ")];
    if (host.type === "email") return lines.some(line => line.trim().toLowerCase() === kept.toLowerCase());
    return lines.includes(kept) || (host.type === "url" && lines.some(line => line.trim() === kept));
  }

  function landing({ host, before, action }, sentText, after) {
    const sent = sentText.replace(/\r\n?/g, "\n"), base = action === "type" ? before : "";
    const expected = base + sent;
    const landed = after === expected ? "landed" : sameByKind(host, after, expected) ? "reformatted"
      : after === before ? "not_landed"
      : after.length > base.length && expected.startsWith(after) ? "kept_in_part" : "changed_by_page";
    return { landed, ...LANDINGS[landed] };
  }

  function holds(host, value) {
    const kept = readField(host), asked = value.replace(/\r\n?/g, "\n");
    return kept === asked || sameByKind(host, kept, asked);
  }

  function unfit(host, value) {
    if (host.type === "file") {
      return value === "" ? null : { code: "file_value_prohibited", message: "This is a file field: it can be cleared, not filled. The user chooses the file in Chrome." };
    }
    const example = host.type === "color" ? "#336699" : DATES[host.type];
    if (host.localName !== "input" || !example || value === "") return null;
    const probe = document.createElement("input");
    probe.type = host.type;
    probe.value = value;
    return probe.value && (host.type !== "color" || probe.value === value.toLowerCase()) ? null
      : { code: "value_not_taken", message: `A ${host.type} field does not take "${value.slice(0, 80)}"; it takes the form ${example}.` };
  }

  function refusal(target, sentText, after, landed) {
    return { landed, vetoed: true, outcome: "refused", verification: "not_verified",
      alreadyHeld: landing(target, sentText, after).landed === "landed",
      reason: "The page refused the change before it reached the field." };
  }

  function caretPlace(host) {
    if (!host.isContentEditable) {
      if (typeof host.selectionStart !== "number") return null;
      return { ahead: host.value.slice(0, host.selectionStart), behind: host.value.slice(host.selectionEnd), collapsed: host.selectionStart === host.selectionEnd };
    }
    if (host.getRootNode() instanceof ShadowRoot) return null;
    const selection = window.getSelection();
    if (!selection?.rangeCount) return { outside: true };
    const range = selection.getRangeAt(0);
    if (!host.contains(range.startContainer) || !host.contains(range.endContainer)) return { outside: true };
    const ahead = document.createRange(), behind = document.createRange();
    ahead.selectNodeContents(host); ahead.setEnd(range.startContainer, range.startOffset);
    behind.selectNodeContents(host); behind.setStart(range.endContainer, range.endOffset);
    const words = part => part.toString().replace(/[\n\u200b\ufeff]/g, "");
    return { ahead: words(ahead), behind: words(behind), collapsed: range.collapsed };
  }

  function unexpectedPlace(target, sentText) {
    const { host, action } = target, place = caretPlace(host), value = readField(host);
    const moved = { code: "caret_moved", message: "The caret left the place this text belongs; no further text was sent." };
    if (!sentText) {
      target.before = value;
      if (!place) return null;
      return !place.outside && !place.behind && (action === "fill" ? !place.ahead : place.collapsed) ? null : moved;
    }
    if (host.type === "number") return null;
    if (place?.outside) return moved;
    const completed = place && !place.collapsed && !place.behind && !host.isContentEditable;
    if (landing(target, sentText, completed ? place.ahead : value).outcome !== "succeeded") {
      return { code: "field_text_changed", message: "The field no longer holds the text sent so far; no further text was sent." };
    }
    return place && (place.behind || !(place.collapsed || completed)) ? moved : null;
  }

  return { protectedField, rememberProtected, isProtected, holdsProtected, withholds, protectedAreas, secretKind, readText, readField, discloseField, landing, holds, unfit, refusal, unexpectedPlace };
};
