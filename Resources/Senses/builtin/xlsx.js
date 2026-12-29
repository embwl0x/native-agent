// Blueprint: | `xlsx.js` | Excel worksheet reader |
var read = (() => {
    const K = NativeKit, X = SenseXML;
    function coordinate(ref) {
        const match = /^([A-Z]{1,3})([1-9]\d{0,6})$/.exec(ref || "");
        if (!match) return;
        const col = [...match[1]].reduce((n, c) => n * 26 + c.charCodeAt(0) - 64, 0), row = Number(match[2]);
        if (col <= 16384 && row <= 1048576) return { col, row };
    }
    function sheetCells(sheet) {
        const cells = [], masters = new Map(), columns = [];
        let orderedColumns = true;
        for (const group of X.children(sheet, "cols")) for (const col of X.children(group, "col")) {
            const min = Number(X.attr(col, "min")), max = Number(X.attr(col, "max"));
            if (!Number.isInteger(min) || !Number.isInteger(max) || min < 1 || max < min || max > 16384
                || (columns.length && min <= columns[columns.length - 1].max)) orderedColumns = false;
            columns.push({ min, max, style: X.attr(col, "style") });
        }
        let lastRow = 0;
        for (const data of X.children(sheet, "sheetData")) for (const row of X.children(data, "row")) {
            const children = X.children(row, "c"), r = X.attr(row, "r");
            const explicit = r === undefined && children.find(c => X.attr(c, "r") !== undefined);
            const first = explicit && coordinate(X.attr(explicit, "r"));
            const rowNumber = r === undefined ? (first ? first.row : lastRow + 1) : Number(r);
            if ((r !== undefined && !/^[1-9]\d*$/.test(r)) || rowNumber <= lastRow || rowNumber > 1048576) K.fail("Invalid XLSX row coordinate");
            lastRow = rowNumber;
            const rowStyle = ["true", "1"].includes(X.attr(row, "customFormat")) ? X.attr(row, "s") : undefined;
            let lastCol = 0;
            for (const cell of children) {
                if (cells.length % 2048 === 0) sense.progress();
                const ref = X.attr(cell, "r") ?? K.column(lastCol) + rowNumber, pos = coordinate(ref);
                if (!pos || pos.row !== rowNumber || pos.col <= lastCol) K.fail("Invalid or conflicting XLSX coordinate: " + ref);
                lastCol = pos.col;
                let style = X.attr(cell, "s") ?? rowStyle;
                if (style === undefined && !orderedColumns) style = null;
                if (style === undefined && orderedColumns && columns.length) {
                    let lo = 0, hi = columns.length;
                    while (lo < hi) {
                        const mid = (lo + hi) >>> 1;
                        if (columns[mid].max < pos.col) lo = mid + 1; else hi = mid;
                    }
                    if (lo < columns.length && columns[lo].min <= pos.col) style = columns[lo].style;
                }
                const formula = X.children(cell, "f")[0], expression = formula && X.text(formula);
                const shared = formula && X.attr(formula, "t") === "shared", si = shared && X.attr(formula, "si");
                const index = /^\d+$/.test(si) && Number(si) <= 0xffffffff ? Number(si) : undefined;
                const follower = shared && !expression.trim();
                if (shared && !follower && index !== undefined) {
                    const range = (X.attr(formula, "ref") || "").split(":"), from = coordinate(range[0]), to = coordinate(range[1] ?? range[0]);
                    const valid = range.length <= 2 && from && to && from.col <= pos.col && pos.col <= to.col && from.row <= pos.row && pos.row <= to.row;
                    masters.set(index, !masters.has(index) && valid ? { ref, from, to } : null);
                }
                cells.push({ cell, ref, pos, style, formula, expression, follower, index });
            }
        }
        return { cells, masters };
    }
    const builtinFormats = { 14: "m/d/yy", 15: "d-mmm-yy", 16: "d-mmm", 17: "mmm-yy", 18: "h:mm AM/PM", 19: "h:mm:ss AM/PM",
        20: "h:mm", 21: "h:mm:ss", 22: "m/d/yy h:mm", 45: "mm:ss", 46: "[h]:mm:ss", 47: "mm:ss.0" };
    function numberFormats(zip, rels) {
        const rel = [...rels.values()].find(r => r.type.endsWith("/styles"));
        if (!rel) return [];
        const sheet = X.children(X.parse(zip.text(rel.path)), "styleSheet")[0];
        if (!sheet) K.fail("XLSX styles part has no styleSheet");
        const declared = X.children(sheet, "numFmts").flatMap(n => X.children(n, "numFmt"));
        const formats = new Map(declared.map(n => [X.attr(n, "numFmtId"), X.attr(n, "formatCode")]));
        const xfs = name => X.children(sheet, name).flatMap(n => X.children(n, "xf"));
        const parents = xfs("cellStyleXfs");
        return xfs("cellXfs").map(xf => {
            const parentID = X.attr(xf, "xfId"), parent = /^\d+$/.test(parentID) && parents[Number(parentID)];
            const inherited = parent ? X.attr(parent, "numFmtId") : undefined;
            const id = ["0", "false"].includes(X.attr(xf, "applyNumberFormat")) ? inherited : X.attr(xf, "numFmtId") ?? inherited;
            if (/^\d+$/.test(id)) return formats.get(id) ?? builtinFormats[Number(id)];
        });
    }
    function temporalFormat(code, number) {
        if (!code || code.length > 512) return;
        const sections = [""];
        for (const token of code.match(/"[^"]*"|\\[\s\S]|\[[^\]]*\]|[_*][\s\S]|[\s\S]/g)) {
            if (token === ";") sections.push("");
            else if ((token[0] === '"' && token.length > 1) || (token.length === 2 && "\\_*".includes(token[0]))) sections[sections.length - 1] += " ";
            else if (/^\[(black|blue|cyan|green|magenta|red|white|yellow|color\d+)\]$/i.test(token)) continue;
            else sections[sections.length - 1] += token.toLowerCase();
        }
        if (sections.length > 4) return;
        let selected = sections[number < 0 && sections.length >= 2 ? 1 : number === 0 && sections.length >= 3 ? 2 : 0];
        if (sections.slice(0, 3).some(s => /\[[<>=]/.test(s))) {
            selected = undefined;
            const numeric = sections.slice(0, 3);
            for (const [i, section] of numeric.entries()) {
                const condition = /^\[(<=|>=|<>|<|>|=)([+-]?(?:\d+(?:\.\d*)?|\.\d+)(?:e[+-]?\d+)?)\]/.exec(section);
                if (!condition) {
                    if (!numeric.slice(i).some(s => /\[[<>=]/.test(s))) selected = section;
                    break;
                }
                const [, op, raw] = condition, bound = Number(raw);
                if (!Number.isFinite(bound)) return;
                const matches = { "<": number < bound, "<=": number <= bound, "=": number === bound,
                    ">": number > bound, ">=": number >= bound, "<>": number !== bound };
                if (matches[op]) { selected = section.slice(condition[0].length); break; }
            }
            if (selected === undefined) return;
        }
        const tokens = selected.match(/am\/pm|\[(?:h{1,2}|m{1,2}|s{1,2})\]|y{2,4}|m{1,5}|d{1,4}|h{1,2}|s{1,2}|\.0{1,3}|[\s/:.,()-]+|./g) || [];
        let date = false, time = false, elapsed = false;
        const fields = tokens.filter(t => !/^[\s/:.,()-]+$/.test(t));
        for (const [i, field] of fields.entries()) {
            if (/^\[/.test(field) && field.endsWith("]")) { elapsed = true; time = true; }
            else if (/^[yd]+$/.test(field)) date = true;
            else if (/^(h+|s+|am\/pm)$/.test(field)) time = true;
            else if (/^m+$/.test(field)) {
                if (field.length <= 2 && (/^\[?h/.test(fields[i - 1] || "") || /^s/.test(fields[i + 1] || ""))) time = true; else date = true;
            } else if (!/^\.0+$/.test(field) || !/^s+$/.test(fields[i - 1] || "")) return;
        }
        if ((date || time) && !(date && elapsed)) return { date, time, elapsed };
    }
    function displayNumber(raw, code, date1904) {
        const n = Number(raw), form = Number.isFinite(n) && temporalFormat(code, n);
        const stored = raw + " (stored number; display format not applied)";
        if (!form || n < 0 || !/^[+-]?(?:\d+(?:\.\d*)?|\.\d+)(?:e[+-]?\d+)?$/i.test(raw)) return stored;
        const day = Math.floor(n), withinDay = Math.min(86399999, Math.round((n - day) * 86400000));
        const ms = day * 86400000 + withinDay;
        if (!Number.isSafeInteger(ms)) return stored;
        const pad = v => String(v).padStart(2, "0");
        const hours = Math.floor(ms / 3600000), fraction = ms % 1000;
        const clock = pad(form.elapsed ? hours : hours % 24) + ":" + pad(Math.floor(ms / 60000) % 60) + ":" + pad(Math.floor(ms / 1000) % 60)
            + (fraction ? "." + String(fraction).padStart(3, "0") : "");
        let label = "";
        if (form.date) {
            if (day > (date1904 ? 2957003 : 2958465) || date1904 === undefined || (!date1904 && day === 0)) return stored;
            const epoch = date1904 ? Date.UTC(1904, 0, 1) : Date.UTC(1899, 11, 31);
            label = !date1904 && day === 60 ? "1900-02-29" : new Date(epoch + (day - (!date1904 && day > 60 ? 1 : 0)) * 86400000).toISOString().slice(0, 10);
        }
        if (form.time) label += (form.date ? " " : "") + (form.elapsed ? "elapsed " : "") + clock;
        return raw + " (" + label + ")";
    }
    function xlsx(zip, base) {
        const part = "xl/workbook.xml", workbook = X.parse(zip.text(part)), rels = X.relationships(zip, part);
        const strings = zip.has("xl/sharedStrings.xml") ? X.all(X.parse(zip.text("xl/sharedStrings.xml")), "si").map(n => X.all(n, "t").map(X.text).join("")) : [];
        const rows = [];
        const formats = numberFormats(zip, rels), properties = X.all(workbook, "workbookPr")[0];
        const system = properties && X.attr(properties, "date1904");
        const date1904 = system === undefined || ["0", "false"].includes(system) ? false : ["1", "true"].includes(system) ? true : undefined;
        for (const sheet of X.all(workbook, "sheet")) {
            const name = X.attr(sheet, "name"), id = X.attr(sheet, "sheetId"), relationship = rels.get(X.attr(sheet, "r:id"));
            if (!relationship) K.fail("XLSX sheet relationship is missing: " + name);
            const at = K.address(base, "sheet", id), state = X.attr(sheet, "state");
            if (relationship.type.endsWith("/chartsheet")) {
                if (!zip.has(relationship.path)) K.fail("Missing XLSX chartsheet: " + name);
                rows.push(K.thing(name, "chartsheet", at, "Chartsheet · " + (state ?? "visible")));
                continue;
            }
            if (!relationship.type.endsWith("/worksheet")) K.fail("Unsupported XLSX sheet kind: " + relationship.type);
            const worksheet = X.children(X.parse(zip.text(relationship.path)), "worksheet")[0];
            if (!worksheet) K.fail("XLSX worksheet part has no worksheet");
            const { cells, masters } = sheetCells(worksheet);
            rows.push(K.thing(name, "sheet", at, cells.length + " stored cells" + (state ? " · " + state : "")));
            for (const { cell, ref, pos, style, formula, expression, follower, index } of cells) {
                const type = X.attr(cell, "t") || "n", v = X.children(cell, "v")[0];
                let value = v ? X.text(v) : "";
                const cached = v !== undefined && (value !== "" || type === "str");
                if (!["n", "str", "e", "d", "b", "s", "inlineStr"].includes(type)) K.fail("Unsupported XLSX cell type: " + type);
                if (type === "s" && (!formula || cached)) {
                    if (!/^\d+$/.test(value) || strings[Number(value)] === undefined) K.fail("XLSX shared string index is missing");
                    value = strings[Number(value)];
                } else if (type === "inlineStr") value = X.all(cell, "t").map(X.text).join("");
                else if (type === "b" && (!formula || cached)) {
                    if (!/^[01]$/.test(value)) K.fail("Invalid XLSX boolean");
                    value = value === "1" ? "true" : "false";
                }
                if (type === "n" && value) {
                    const format = style === undefined ? formats[0] : /^\d+$/.test(style) ? formats[Number(style)] : undefined;
                    value = displayNumber(value, format, date1904);
                }
                if (formula) {
                    if (follower) {
                        const m = masters.get(index);
                        const inside = m && m.from.col <= pos.col && pos.col <= m.to.col && m.from.row <= pos.row && pos.row <= m.to.row;
                        value += inside ? "\nShared formula from " + m.ref : "\nShared formula master unavailable.";
                    } else value += "\nFormula: " + expression;
                    value += cached ? "\nValue is cached; not recalculated." : "\nNo cached value is present; formula is not recalculated.";
                }
                rows.push(K.thing(ref, "cell", K.address(at, "cell", ref), value));
            }
            const sheetRels = X.relationships(zip, relationship.path);
            for (const rel of sheetRels.values()) {
                if (!rel.type.endsWith("/table")) continue;
                const table = X.all(X.parse(zip.text(rel.path)), "table")[0];
                if (!table) K.fail("XLSX table part has no table");
                rows.push(K.thing(X.attr(table, "displayName") || X.attr(table, "name"), "table", K.address(at, "table", X.attr(table, "id")), "Range: " + X.attr(table, "ref")));
            }
        }
        return rows;
    }
    return request => SenseDocuments.readFormat("xlsx", request, xlsx);
})();
function watch() { sense.source.watch(); }
function changed(material) { NativeKit.changed(material); }
