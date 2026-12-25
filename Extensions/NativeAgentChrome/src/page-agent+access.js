// Blueprint: | `page-agent+access.js` | Whether a page is a sign-in, a one-time code, a challenge or a consent wall instead of what was asked for |

globalThis.__nativeAgentAccess = page => {
  const { isVisible, composedParent, elementShadowRoot, withinElement, normalizedText, bounded, accessibleName, secretKind } = page;
  const TEXTS = "input:not([type]), input[type=text i], input[type=email i], input[type=tel i], input[type=password i], input[type=number i], textarea";
  const SHIELD = ["challenges.cloudflare.com", "hcaptcha.com", "captcha-delivery.com", "arkoselabs.com", "funcaptcha.com"];
  const CHALLENGE = "#challenge-form, #challenge-running, #challenge-stage, #px-captcha, #cf-challenge-running";
  const CONSENT_FRAMES = 'iframe[name="__tcfapiLocator"], iframe[name="__gppLocator"]';
  const PASSED_BY = "script, style, template, noscript, nav, header, footer, aside, [role=navigation], [role=banner], [role=contentinfo]";
  const LITTLE = 600;

  function challenges(element) {
    if (element.matches(CHALLENGE)) return true;
    if (element.localName !== "iframe") return false;
    let source;
    try { source = new URL(element.src, location.href); } catch { return false; }
    if (source.pathname.includes("/recaptcha/")) return !/[?&]size=invisible\b/.test(source.search);
    return SHIELD.some(host => source.hostname === host || source.hostname.endsWith("." + host));
  }

  function hasMoreThanA(gate) {
    const stack = [document.body];
    let read = 0;
    while (stack.length) {
      const element = stack.pop();
      if (element === gate || element.matches(PASSED_BY)) continue;
      for (const node of element.childNodes) if (node.nodeType === 3) {
        const length = normalizedText(node.textContent ?? "").length;
        if (length && isVisible(element)) read += length;
      }
      if (read >= LITTLE) return true;
      for (const child of element.children) stack.push(child);
      for (const child of elementShadowRoot(element)?.children ?? []) stack.push(child);
    }
    return false;
  }

  function gateAround(element) {
    if (element.form instanceof HTMLFormElement) return element.form;
    let gate = element;
    for (let parent = composedParent(gate); parent && parent !== document.body; parent = composedParent(parent)) {
      if (parent.matches("form, dialog, [role=dialog], main, [role=main]")) return parent;
      if (parent.querySelector("button, input[type=submit], [role=button]")) return parent;
      gate = parent;
    }
    return gate;
  }

  function signIn(fields) {
    const inputs = fields.filter(isVisible);
    const asked = inputs.find(element => secretKind(element) !== null) ?? inputs.find(element => element.matches('[autocomplete~="username" i]'));
    if (!asked) return { inputs };
    const gate = gateAround(asked), beside = inputs.filter(element => withinElement(element, gate));
    if (beside.some(element => element.matches('[autocomplete~="new-password" i]'))) return { inputs };
    const secret = secretKind(asked), others = beside.filter(element => secretKind(element) === null);
    if (others.length > 2 || beside.filter(element => secretKind(element) === "password").length > 1) return { inputs };
    return { inputs, gate, kind: secret === "code" ? "one_time_code" : "sign_in" };
  }

  function access(roots, modals) {
    if (!document.body) return null;
    const found = selector => roots.flatMap(root => [...root.querySelectorAll(selector)]);
    const asked = signIn(found(TEXTS));
    const said = (kind, gate) => hasMoreThanA(gate) ? null : { kind, site: location.hostname, name: bounded(document.title || normalizedText(accessibleName(gate, "")), 160) };
    if (asked.kind) return said(asked.kind, asked.gate);
    const challenge = asked.inputs.length ? null : found(`iframe, ${CHALLENGE}`).find(element => challenges(element) && isVisible(element));
    if (challenge) return said("challenge", challenge);
    const consent = location.hostname.startsWith("consent.") ? document.body
      : document.querySelector(CONSENT_FRAMES) ? modals.at(0) : null;
    if (!consent) return null;
    return consent === document.body ? { kind: "consent", site: location.hostname, name: bounded(document.title, 160) } : said("consent", consent);
  }

  return { access };
};
