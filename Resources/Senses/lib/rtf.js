// Blueprint: | `rtf.js` | RTF controls, text and tables |
var SenseRTF = (() => {
    const K = NativeKit;
    const cp1252 = "€\u0081‚ƒ„…†‡ˆ‰Š‹Œ\u008dŽ\u008f\u0090‘’“”•–—˜™š›œ\u009džŸ";
    const macRoman = "ÄÅÇÉÑÖÜáàâäãåçéèêëíìîïñóòôöõúùûü"
        + "†°¢£§•¶ß®©™´¨≠ÆØ∞±≤≥¥µ∂∑∏π∫ªºΩæø"
        + "¿¡¬√ƒ≈∆«»…\u00a0ÀÃÕŒœ–—“”‘’÷◊ÿŸ⁄€‹›ﬁﬂ"
        + "‡·‚„‰ÂÊÁËÈÍÎÏÌÓÔ\uf8ffÒÚÛÙıˆ˜¯˘˙˚¸˝˛ˇ";
    function extract(bytes, structured = false) {
        const chunk = [];
        let raw = "";
        for (const byte of bytes) {
            chunk.push(byte);
            if (chunk.length === 8192) {
                raw += String.fromCharCode(...chunk);
                chunk.length = 0;
            }
        }
        if (chunk.length) raw += String.fromCharCode(...chunk);
        if (!/^\{\\rtf1\b/.test(raw)) K.fail("Not an RTF version 1 document");
        const stack = [], blocks = [], controlWord = /([a-z]+)(-?\d+)? ?/iy;
        let state = { skip: false, uc: 1, page: 1252, ignorable: false, intbl: false, implicitRow: null };
        let output = "", fallback = 0, paragraph = "", table = [], cells = null, cellText = "";
        function flushParagraph() { if (paragraph) blocks.push({ text: paragraph }); paragraph = ""; }
        function flushTable() { if (table.length) blocks.push({ table }); table = []; }
        function beginRow() { if (cells === null) { flushParagraph(); cells = []; } }
        function tableParagraph() { return state.intbl || (cells !== null && state.implicitRow === cells); }
        function emit(text) {
            output += text;
            if (tableParagraph()) { beginRow(); cellText += text; }
            else { flushTable(); paragraph += text; }
        }
        function lineBreak() {
            if (tableParagraph()) emit("\n");
            else { output += "\n"; flushParagraph(); }
        }
        const destinations = new Set(["fonttbl", "colortbl", "stylesheet", "info", "pict", "object", "objdata", "filetbl", "listtable",
            "listoverridetable", "revtbl", "rsidtbl", "generator", "fldinst", "datastore", "themedata", "colorschememapping", "xmlnstbl"]);
        function consumeFallback() {
            if (!fallback) return false;
            fallback--;
            return true;
        }
        const utf8 = new Uint8Array(1 + 4096 + 3);
        utf8[0] = 32;
        let used = 1;
        function flushBytes() {
            if (used === 1) return;
            emit(K.utf8(utf8.subarray(0, used)).slice(1));
            used = 1;
        }
        function byte(code) {
            if (consumeFallback() || state.skip) return;
            if (state.page === 65001) {
                if (used === utf8.length || (used >= utf8.length - 3 && (code & 0xc0) !== 0x80)) flushBytes();
                utf8[used++] = code;
            } else if (state.page === 10000 && code >= 128) emit(macRoman[code - 128]);
            else if (code >= 128 && code < 160) emit(cp1252[code - 128]);
            else emit(String.fromCharCode(code));
        }
        for (let p = 0; p < raw.length;) {
            const ch = raw[p++];
            if (ch === "{" || ch === "}") {
                flushBytes(); fallback = 0;
                if (ch === "{") {
                    if (stack.length >= 128) K.fail("RTF group depth exceeds 128");
                    stack.push(state); state = { ...state };
                } else {
                    if (!stack.length) K.fail("Unbalanced RTF group");
                    state = stack.pop();
                }
                continue;
            }
            if (ch === "\n" || ch === "\r") continue;
            if (ch !== "\\") { byte(ch.charCodeAt(0)); continue; }
            if (p >= raw.length) K.fail("Truncated RTF escape");
            const next = raw[p];
            if (next === "'") {
                const hex = raw.slice(p + 1, p + 3);
                if (!/^[a-f\d]{2}$/i.test(hex)) K.fail("Malformed RTF hex escape");
                byte(parseInt(hex, 16)); p += 3; continue;
            }
            flushBytes();
            if (!/[a-z]/i.test(next)) {
                p++;
                if (next === "\r" && raw[p] === "\n") p++;
                if (consumeFallback() || state.skip) continue;
                if (next === "*") state.ignorable = true;
                else if (next === "\n" || next === "\r") lineBreak();
                else if (next === "~") emit("\u00a0");
                else if (next === "_") emit("\u2011");
                else if (next === "-") emit("\u00ad");
                else if ("{}\\".includes(next)) emit(next);
                continue;
            }
            controlWord.lastIndex = p;
            const token = controlWord.exec(raw);
            if (!token) K.fail("Malformed RTF control word");
            p = controlWord.lastIndex;
            const word = token[1], arg = token[2] === undefined ? undefined : Number(token[2]);
            if (word === "bin") {
                if (!Number.isSafeInteger(arg) || arg < 0 || arg > raw.length - p) K.fail("Invalid RTF binary length");
                p += arg;
            }
            if (consumeFallback()) continue;
            if (state.ignorable || destinations.has(word)) { state.skip = true; state.ignorable = false; }
            if (word === "ansicpg") {
                if (![1252, 10000, 65001].includes(arg)) K.fail("Unsupported RTF code page: " + arg);
                state.page = arg;
            } else if (word === "mac") state.page = 10000;
            else if (word === "ansi") state.page = 1252;
            else if (word === "pc" || word === "pca") K.fail("Unsupported RTF character set: " + word);
            else if (word === "uc") { if (!Number.isInteger(arg) || arg < 0 || arg > 16) K.fail("Invalid RTF Unicode fallback length"); state.uc = arg; }
            else if (word === "u") {
                if (!Number.isInteger(arg) || arg < -32768 || arg > 65535) K.fail("Invalid RTF Unicode value");
                if (!state.skip) { emit(String.fromCharCode(arg)); fallback = state.uc; }
            } else if (state.skip) continue;
            else if (word === "trowd") {
                beginRow();
                state.implicitRow = cells;
            } else if (word === "intbl" || word === "pard") {
                state.intbl = word === "intbl" && arg !== 0;
                state.implicitRow = null;
            } else if (word === "cell") {
                if (tableParagraph()) beginRow();
                if (cells === null) K.fail("RTF table cell has no row");
                output += "\t"; cells.push(cellText); cellText = "";
            } else if (word === "row") {
                if (cells === null) K.fail("RTF table row has no start");
                if (cellText || !cells.length) cells.push(cellText);
                output += "\n"; table.push(cells); cells = null; cellText = "";
            } else if (word === "nestcell" || word === "nestrow" || word === "itap" && arg > 1) K.fail("Nested RTF tables are unsupported");
            else if (word === "par" || word === "line") lineBreak();
            else if (word === "tab") emit("\t");
            else if (word === "emdash") emit("—");
            else if (word === "endash") emit("–");
            else if (word === "bullet") emit("•");
            else if (word === "lquote") emit("‘");
            else if (word === "rquote") emit("’");
            else if (word === "ldblquote") emit("“");
            else if (word === "rdblquote") emit("”");
        }
        flushBytes();
        if (stack.length) K.fail("Truncated RTF group");
        if (cells !== null) K.fail("Truncated RTF table row");
        flushParagraph(); flushTable();
        return structured ? blocks : output;
    }
    function readFormat(format, request) {
        const material = sense.source.read(), base = K.root(material, "file:" + format);
        let data = K.bytes(material), attachments = [];
        if (format === "rtfd") {
            const zip = SenseZip.open(data), parts = zip.names.filter(n => /(^|\/)TXT\.rtf$/i.test(n));
            if (parts.length !== 1) K.fail("RTFD needs exactly one TXT.rtf package member");
            data = zip.get(parts[0]);
            attachments = zip.names.filter(n => !n.endsWith("/") && n !== parts[0]).map(n => K.thing(n, "attachment", K.address(base, "attachment", n), "Attachment bytes are not rendered."));
        }
        const rows = []; let paragraph = 0, table = 0;
        for (const block of extract(data, true)) {
            if (!block.table) {
                rows.push(K.thing("Paragraph " + (++paragraph), "paragraph", K.address(base, "paragraph", paragraph), block.text));
                continue;
            }
            const at = K.address(base, "table", ++table);
            const cells = block.table.map(row => row.map(text => ({ text })));
            SenseDocuments.addTable(rows, "Table " + table, at, cells, true);
        }
        K.publish("file:" + format, base, material.path.split("/").pop(), rows.concat(attachments), request);
    }
    return { extract, readFormat };
})();
