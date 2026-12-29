// Blueprint: | `xml.js` | XML parsing and entity decoding |
// Small namespace-aware-enough reader for OOXML / EPUB, not a browser DOM.
var SenseXML = (() => {
    const fail = NativeKit.fail;
    const named = { amp: "&", lt: "<", gt: ">", quot: '"', apos: "'", nbsp: "\u00a0", ndash: "–", mdash: "—",
        lsquo: "‘", rsquo: "’", ldquo: "“", rdquo: "”", hellip: "…", copy: "©", reg: "®" };
    const xhtml = { ...named,
        AElig: "\u00c6", Aacute: "\u00c1", Acirc: "\u00c2", Agrave: "\u00c0", Alpha: "\u0391", Aring: "\u00c5", Atilde: "\u00c3", Auml: "\u00c4",
        Beta: "\u0392", Ccedil: "\u00c7", Chi: "\u03a7", Dagger: "\u2021", Delta: "\u0394", ETH: "\u00d0", Eacute: "\u00c9", Ecirc: "\u00ca",
        Egrave: "\u00c8", Epsilon: "\u0395", Eta: "\u0397", Euml: "\u00cb", Gamma: "\u0393", Iacute: "\u00cd", Icirc: "\u00ce", Igrave: "\u00cc",
        Iota: "\u0399", Iuml: "\u00cf", Kappa: "\u039a", Lambda: "\u039b", Mu: "\u039c", Ntilde: "\u00d1", Nu: "\u039d", OElig: "\u0152",
        Oacute: "\u00d3", Ocirc: "\u00d4", Ograve: "\u00d2", Omega: "\u03a9", Omicron: "\u039f", Oslash: "\u00d8", Otilde: "\u00d5", Ouml: "\u00d6",
        Phi: "\u03a6", Pi: "\u03a0", Prime: "\u2033", Psi: "\u03a8", Rho: "\u03a1", Scaron: "\u0160", Sigma: "\u03a3", THORN: "\u00de",
        Tau: "\u03a4", Theta: "\u0398", Uacute: "\u00da", Ucirc: "\u00db", Ugrave: "\u00d9", Upsilon: "\u03a5", Uuml: "\u00dc", Xi: "\u039e",
        Yacute: "\u00dd", Yuml: "\u0178", Zeta: "\u0396", aacute: "\u00e1", acirc: "\u00e2", acute: "\u00b4", aelig: "\u00e6", agrave: "\u00e0",
        alefsym: "\u2135", alpha: "\u03b1", and: "\u2227", ang: "\u2220", aring: "\u00e5", asymp: "\u2248", atilde: "\u00e3", auml: "\u00e4",
        bdquo: "\u201e", beta: "\u03b2", brvbar: "\u00a6", bull: "\u2022", cap: "\u2229", ccedil: "\u00e7", cedil: "\u00b8", cent: "\u00a2",
        chi: "\u03c7", circ: "\u02c6", clubs: "\u2663", cong: "\u2245", crarr: "\u21b5", cup: "\u222a", curren: "\u00a4", dArr: "\u21d3",
        dagger: "\u2020", darr: "\u2193", deg: "\u00b0", delta: "\u03b4", diams: "\u2666", divide: "\u00f7", eacute: "\u00e9", ecirc: "\u00ea",
        egrave: "\u00e8", empty: "\u2205", emsp: "\u2003", ensp: "\u2002", epsilon: "\u03b5", equiv: "\u2261", eta: "\u03b7", eth: "\u00f0",
        euml: "\u00eb", euro: "\u20ac", exist: "\u2203", fnof: "\u0192", forall: "\u2200", frac12: "\u00bd", frac14: "\u00bc", frac34: "\u00be",
        frasl: "\u2044", gamma: "\u03b3", ge: "\u2265", hArr: "\u21d4", harr: "\u2194", hearts: "\u2665", iacute: "\u00ed", icirc: "\u00ee",
        iexcl: "\u00a1", igrave: "\u00ec", image: "\u2111", infin: "\u221e", int: "\u222b", iota: "\u03b9", iquest: "\u00bf", isin: "\u2208",
        iuml: "\u00ef", kappa: "\u03ba", lArr: "\u21d0", lambda: "\u03bb", lang: "\u2329", laquo: "\u00ab", larr: "\u2190", lceil: "\u2308",
        le: "\u2264", lfloor: "\u230a", lowast: "\u2217", loz: "\u25ca", lrm: "\u200e", lsaquo: "\u2039", macr: "\u00af", micro: "\u00b5",
        middot: "\u00b7", minus: "\u2212", mu: "\u03bc", nabla: "\u2207", ne: "\u2260", ni: "\u220b", not: "\u00ac", notin: "\u2209",
        nsub: "\u2284", ntilde: "\u00f1", nu: "\u03bd", oacute: "\u00f3", ocirc: "\u00f4", oelig: "\u0153", ograve: "\u00f2", oline: "\u203e",
        omega: "\u03c9", omicron: "\u03bf", oplus: "\u2295", or: "\u2228", ordf: "\u00aa", ordm: "\u00ba", oslash: "\u00f8", otilde: "\u00f5",
        otimes: "\u2297", ouml: "\u00f6", para: "\u00b6", part: "\u2202", permil: "\u2030", perp: "\u22a5", phi: "\u03c6", pi: "\u03c0",
        piv: "\u03d6", plusmn: "\u00b1", pound: "\u00a3", prime: "\u2032", prod: "\u220f", prop: "\u221d", psi: "\u03c8", rArr: "\u21d2",
        radic: "\u221a", rang: "\u232a", raquo: "\u00bb", rarr: "\u2192", rceil: "\u2309", real: "\u211c", rfloor: "\u230b", rho: "\u03c1",
        rlm: "\u200f", rsaquo: "\u203a", sbquo: "\u201a", scaron: "\u0161", sdot: "\u22c5", sect: "\u00a7", shy: "\u00ad", sigma: "\u03c3",
        sigmaf: "\u03c2", sim: "\u223c", spades: "\u2660", sub: "\u2282", sube: "\u2286", sum: "\u2211", sup: "\u2283", sup1: "\u00b9",
        sup2: "\u00b2", sup3: "\u00b3", supe: "\u2287", szlig: "\u00df", tau: "\u03c4", there4: "\u2234", theta: "\u03b8", thetasym: "\u03d1",
        thinsp: "\u2009", thorn: "\u00fe", tilde: "\u02dc", times: "\u00d7", trade: "\u2122", uArr: "\u21d1", uacute: "\u00fa", uarr: "\u2191",
        ucirc: "\u00fb", ugrave: "\u00f9", uml: "\u00a8", upsih: "\u03d2", upsilon: "\u03c5", uuml: "\u00fc", weierp: "\u2118", xi: "\u03be",
        yacute: "\u00fd", yen: "\u00a5", yuml: "\u00ff", zeta: "\u03b6", zwj: "\u200d", zwnj: "\u200c",
    };
    function decodeEntities(text, named) {
        return text.replace(/&([^;\s]+);/g, (_, name) => {
            if (name[0] === "#") {
                const hex = name[1] === "x", digits = name.slice(hex ? 2 : 1);
                if (!(hex ? /^[a-f\d]+$/i : /^\d+$/).test(digits)) fail("Invalid XML character reference");
                const code = parseInt(digits, hex ? 16 : 10);
                if (!code || code > 0x10ffff || code >= 0xd800 && code <= 0xdfff) fail("Invalid XML scalar");
                return String.fromCodePoint(code);
            }
            if (!Object.prototype.hasOwnProperty.call(named, name)) fail("Unsupported XML entity: " + name);
            return named[name];
        });
    }
    function parse(text, mode, beforeSelection) {
        const entities = value => decodeEntities(value, mode === "xhtml" ? xhtml : named);
        const root = { name: "", attrs: {}, children: [] }, stack = [root];
        const token = /<!--[\s\S]*?-->|<!\[CDATA\[[\s\S]*?\]\]>|<\?[\s\S]*?\?>|<!DOCTYPE\s[^>]*>|<\/?[A-Za-z_](?:"[^"]*"|'[^']*'|[^'">])*>|[^<]+/g;
        let match, end = 0, nodes = 0;
        let alternates = false;
        while ((match = token.exec(text))) {
            if (match.index !== end) fail("Malformed XML"); end = token.lastIndex;
            const s = match[0], parent = stack[stack.length - 1];
            if (s.startsWith("<!--") || s.startsWith("<?")) continue;
            if (s.startsWith("<!DOCTYPE")) { if (s.includes("[")) fail("XML entity declarations are unsupported"); continue; }
            if (s.startsWith("<![CDATA[")) { parent.children.push(s.slice(9, -3)); continue; }
            if (s.startsWith("</")) {
                if (stack.length === 1 || s.slice(2, -1).trim() !== parent.qualified) fail("Unbalanced XML element");
                stack.pop(); continue;
            }
            if (s[0] !== "<") { parent.children.push(entities(s)); continue; }
            if (++nodes > 500000 || stack.length > 128) fail("XML structure exceeds reader limits");
            if (nodes % 2048 === 0) sense.progress();
            const name = /^<([^\s/>]+)/.exec(s)[1], attrs = {};
            const tail = s.slice(1 + name.length, s.endsWith("/>") ? -2 : -1);
            const attr = /\s+([^\s=]+)\s*=\s*(?:"([^"]*)"|'([^']*)')/g; let a, consumed = 0;
            while ((a = attr.exec(tail))) {
                if (a.index !== consumed || Object.prototype.hasOwnProperty.call(attrs, a[1])) fail("Malformed XML attributes");
                attrs[a[1]] = entities(a[2] === undefined ? a[3] : a[2]); consumed = attr.lastIndex;
            }
            if (tail.slice(consumed).trim()) fail("Malformed XML attributes");
            const node = { name: name.split(":").pop(), qualified: name, attrs, children: [] };
            if (node.name === "AlternateContent") alternates = true;
            parent.children.push(node);
            if (!s.endsWith("/>")) stack.push(node);
        }
        if (end !== text.length || stack.length !== 1) fail("Truncated XML");
        if (alternates && (mode === "word" || mode === "presentation")) {
            if (beforeSelection) beforeSelection(root);
            selectAlternates(root, mode);
        }
        return root;
    }
    function selectAlternates(root, mode) {
        const mc = "http://schemas.openxmlformats.org/markup-compatibility/2006";
        const families = mode === "word" ? ["wordprocessingml"] : ["presentationml", "drawingml"];
        const supported = new Set(families.flatMap(f => ["http://schemas.openxmlformats.org/" + f + "/2006/main",
            "http://purl.oclc.org/ooxml/" + f + "/main"]));
        function bindings(node, parent) {
            let scope = parent;
            for (const key of Object.keys(node.attrs)) {
                if (key !== "xmlns" && !key.startsWith("xmlns:")) continue;
                if (scope === parent) scope = Object.create(parent);
                scope[key === "xmlns" ? "" : key.slice(6)] = node.attrs[key];
            }
            return scope;
        }
        function namespace(node, scope) {
            const colon = node.qualified.indexOf(":");
            return scope[colon < 0 ? "" : node.qualified.slice(0, colon)];
        }
        let visited = 0;
        function select(node, scope) {
            const kept = [];
            for (const child of node.children) {
                if (typeof child === "string") { kept.push(child); continue; }
                if (++visited % 2048 === 0) sense.progress();
                const local = bindings(child, scope);
                if (child.name !== "AlternateContent" || namespace(child, local) !== mc) {
                    select(child, local); kept.push(child); continue;
                }
                let chosen, chosenScope;
                for (const branch of children(child)) {
                    const branchScope = bindings(branch, local);
                    if (namespace(branch, branchScope) !== mc) continue;
                    if (branch.name === "Fallback" && !chosen) { chosen = branch; chosenScope = branchScope; }
                    const requires = branch.attrs.Requires?.trim();
                    if (branch.name === "Choice" && requires && requires.split(/\s+/).every(prefix => supported.has(branchScope[prefix]))) {
                        chosen = branch; chosenScope = branchScope; break;
                    }
                }
                if (chosen) {
                    select(chosen, chosenScope);
                    for (const item of chosen.children) kept.push(item);
                }
            }
            node.children = kept;
        }
        select(root, Object.create(null));
    }
    function children(node, name) { return node.children.filter(c => typeof c !== "string" && (!name || c.name === name)); }
    function all(node, name) {
        const out = []; let visited = 0;
        function walk(n) {
            if (typeof n === "string") return;
            if (++visited % 2048 === 0) sense.progress();
            if (n.name === name) out.push(n); n.children.forEach(walk);
        }
        walk(node); return out;
    }
    function attr(node, name) {
        if (node.attrs[name] !== undefined) return node.attrs[name];
        const key = Object.keys(node.attrs).find(k => k.split(":").pop() === name);
        return key === undefined ? undefined : node.attrs[key];
    }
    let textNodes = 0;
    function text(node) {
        if (typeof node === "string") return node;
        if (++textNodes % 2048 === 0) sense.progress();
        if (["script", "style", "del", "delText"].includes(node.name)) return "";
        if (["tab", "br", "cr"].includes(node.name)) return node.name === "tab" ? "\t" : "\n";
        return node.children.map(text).join("");
    }
    function resolve(base, target) {
        if (!target || /^[a-z][a-z\d+.-]*:/i.test(target) || target.startsWith("//")) fail("External or invalid package relationship");
        const parts = target.startsWith("/") ? [] : base.split("/").slice(0, -1);
        for (const part of decodeURIComponent(target.split("#")[0]).split("/")) {
            if (part === "..") { if (!parts.length) fail("Relationship escapes package"); parts.pop(); }
            else if (part && part !== ".") parts.push(part);
        }
        return parts.join("/");
    }
    function relationships(zip, part) {
        const pieces = part.split("/"), filename = pieces.pop();
        const rel = (pieces.length ? pieces.join("/") + "/" : "") + "_rels/" + filename + ".rels";
        const out = new Map();
        if (!zip.has(rel)) return out;
        for (const r of all(parse(zip.text(rel)), "Relationship")) {
            if (attr(r, "TargetMode") === "External") continue;
            out.set(attr(r, "Id"), { path: resolve(part, attr(r, "Target")), type: attr(r, "Type") });
        }
        return out;
    }
    return { parse, children, all, attr, text, resolve, relationships };
})();
