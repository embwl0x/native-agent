// Blueprint: | `face-kit.js` | Facts over fresh reads, localized face components, typography and drawing primitives |
(function faceKit(locale, question, combine) {
    const row = fields => Object.fromEntries(Object.entries(fields).filter(([, value]) => value !== null && value !== undefined));
    const segmenter = new Intl.Segmenter("en", {granularity: "grapheme"});
    const graphemes = text => Array.from(segmenter.segment(text), s => s.segment);
    function plain(raw) {
        return raw.trim().replace(/\[([^\]]*)\]\([^)]*\)/g, "$1").split(/\r\n|[\n\r\v\f\u0085\u2028\u2029]/).map(rawLine => {
            let line = rawLine.trim(), heading = false;
            while (/^[#>]/.test(line)) { heading = heading || line[0] === "#"; line = line.slice(1).trim(); }
            if (heading && line && !/[.!?:]$/.test(line)) line += ".";
            for (const bullet of ["- ", "* ", "+ "]) if (line.startsWith(bullet)) line = line.slice(bullet.length);
            return line.replace(/[*\x60\\]/g, "").trim();
        }).filter(Boolean).join(" ").trim();
    }
    function bounded(text, limit) {
        const chars = graphemes(text);
        if (chars.length <= limit) return text;
        const window = chars.slice(0, limit);
        let stop = -1;
        window.forEach((c, i) => { if (c === "." || c === "!" || c === "?") stop = i; });
        if (stop >= Math.floor(limit / 2)) return window.slice(0, stop + 1).join("");
        const space = window.lastIndexOf(" "), head = space >= 0 ? window.slice(0, space).join("").trim() : "";
        return (head || window.join("")) + "…";
    }
    const r2 = n => Math.round(n * 100) / 100;
    const clamp = (value, low = 0, high = 1) => {
        const n = Number(value);
        return Number.isFinite(n) ? Math.min(high, Math.max(low, n)) : low;
    };
    const scale = (domain, range) => {
        const [d0, d1] = domain, [r0, r1] = range, span = d1 - d0 || 1;
        return value => r0 + (Number(value) - d0) / span * (r1 - r0);
    };
    const digits = (value, places, options) => new Intl.NumberFormat(locale,
        {minimumFractionDigits: places, maximumFractionDigits: places, ...options}).format(value);
    const short = (value, options) => new Intl.NumberFormat(locale, {notation: "compact", minimumFractionDigits: 0,
        maximumFractionDigits: 1, maximumSignificantDigits: 3, roundingPriority: "lessPrecision", ...options}).format(value);
    const places = n => Math.abs(n) < 10 && !Number.isInteger(n) ? 1 : 0;
    const minus = "−";
    const sign = (n, write) => {
        const words = write(Math.abs(n));
        return (words === write(0) ? "" : n > 0 ? "+" : minus) + words;
    };
    const signed = words => /^[+−]/.test(words);
    const fmt = Object.freeze({
        number: (value, given) => {
            const n = Number(value) || 0;
            return digits(n, given ?? places(n));
        },
        percent: (fraction, given = 0) => digits(Number(fraction) || 0, given, {style: "percent"}),
        bytes: value => {
            const units = ["B", "KB", "MB", "GB", "TB", "PB"];
            let n = Math.abs(Number(value) || 0), unit = 0;
            while (n >= 1000 && unit < units.length - 1) { n /= 1000; unit++; }
            return (value < 0 ? "-" : "") + digits(n, unit && n < 10 ? 1 : 0) + " " + units[unit];
        },
        duration: seconds => {
            const s = Math.max(0, Math.round(Number(seconds) || 0));
            if (s < 60) return s + "s";
            const m = Math.floor(s / 60);
            if (m < 60) return m + "m" + (s % 60 ? " " + (s % 60) + "s" : "");
            const h = Math.floor(m / 60);
            if (h < 24) return h + "h" + (m % 60 ? " " + String(m % 60).padStart(2, "0") + "m" : "");
            return Math.floor(h / 24) + "d" + (h % 24 ? " " + (h % 24) + "h" : "");
        },
        compact: value => {
            const n = Number(value) || 0, a = Math.abs(n), head = n < 0 ? minus : "";
            return head + (a < 999.5 ? fmt.number(a) : short(a));
        },
        currency: (value, options = {}) => {
            const n = Number(value) || 0, a = Math.abs(n), head = n < 0 ? minus : "";
            const money = {style: "currency", currency: String(options.code ?? "USD").toUpperCase()};
            if (options.compact) return head + (a < 999.5 ? digits(a, places(a), money) : short(a, money));
            return head + digits(a, Number.isInteger(n) ? 0 : 2, money);
        },
        signed: (value, options = {}) => {
            const n = Number(value) || 0;
            return sign(n, options.percent ? v => fmt.percent(v, options.digits ?? 1) : v => digits(v, options.digits ?? places(n)));
        },
        delta: (now, before, options = {}) => {
            const a = Number(now), b = Number(before);
            if (!Number.isFinite(a) || !Number.isFinite(b)) return {text: "–", tone: "secondary"};
            const change = a - b;
            const text = b ? fmt.signed(change / Math.abs(b), {percent: true, digits: options.digits})
                : fmt.signed(change, {digits: options.digits});
            const moved = signed(text) ? change : 0;
            return {text, tone: !moved ? "secondary" : (moved > 0) === (options.better !== "down") ? "good" : "bad"};
        }
    });
    const tone = (value, limits = {}) => {
        const {warn, bad} = limits, n = Number(value);
        const falling = limits.falling ?? (warn !== undefined && bad !== undefined && bad < warn);
        const past = edge => edge !== undefined && (falling ? n <= edge : n >= edge);
        return past(bad) ? "bad" : past(warn) ? "warn" : "primary";
    };
    const clock = (when, long) => new Intl.DateTimeFormat(locale, long
        ? {month: "short", day: "numeric", hour: "numeric", minute: "2-digit"} : {hour: "numeric", minute: "2-digit"}).format(when);
    const ageOf = read => {
        const given = Number(read.age);
        return read.age !== undefined && Number.isFinite(given) ? given : (Date.now() - Date.parse(read.at)) / 1000;
    };
    const fresh = (read, absolute = false) => {
        if (!read || typeof read !== "object") return {text: "", stale: false, failed: false};
        const failed = read.error !== undefined && read.error !== null, held = read.value !== undefined;
        const stale = read.stale === true, age = ageOf(read);
        if (!Number.isFinite(age)) return {text: "", stale, failed};
        const when = new Date(Date.now() - age * 1000), said = clock(when, age >= 72000), recent = !absolute && age < 60;
        if (failed && !held) return {text: recent ? "failed just now" : "failed at " + said, stale, failed};
        return {text: recent && !stale ? "just now" : "as of " + said, stale, failed};
    };
    function fact(reads, name, test) {
        const read = Object.hasOwn(reads, name) ? reads[name] : null;
        const answer = !read || read.stale || read.partial || read.error != null || read.value == null ? null : test(read.value, read);
        const [is, words] = Array.isArray(answer) ? answer : [answer];
        if (is == null) return question({}, [[name]]);
        if (typeof is !== "boolean" || (words != null && typeof words !== "string"))
            throw new Error("A fact is true, false, null for pending, or [Boolean, short words].");
        return question({[name]: row({is, words})}, is ? [[]] : []);
    }
    const type = Object.freeze({large: 26, title: 17, headline: 13, body: 13, callout: 12, caption: 11, footnote: 10});
    const space = Object.freeze({xs: 4, s: 8, m: 12, l: 16, xl: 24, xxl: 32});
    const fit = (n, low, high) => r2(Math.min(high, Math.max(low, n)));
    const named = (id, part) => id === undefined || id === null ? undefined : String(id) + ":" + part;
    const amount = (value, max, text) => String(text ?? (Number(max) === 100 ? fmt.percent(Number(value) / 100, places(Number(value) || 0)) : fmt.number(value)));
    const missing = value => value === undefined || value === null;
    const room = n => Math.max(1, r2(Math.min(4000, n)));
    const said = (words, limit) => bounded(plain(String(words ?? "")), limit) || "–";
    const breathe = {kind: "pulse", period: 2.4, low: 0.45};
    const failure = (id, read, x, y, width, middle = false) => {
        const left = middle ? r2(x - width / 2) : x;
        return [row({kind: "symbol", id: named(id, "flag"), x: r2(left + 6), y, size: 11, name: "exclamationmark.triangle.fill",
                color: "warn", label: "could not read: " + said(read.error, 100)}),
            row({kind: "text", id: named(id, "failed"), x: r2(left + 16), y, text: said(read.error, 180), size: 11, color: "secondary",
                width: room(width - 16)})];
    };
    const caption = (id, state, x, y, width, middle = false) => {
        if (!state || !state.text) return [];
        const across = Math.min(width - 10, state.text.length * 5.8), items = [];
        const left = middle ? r2(x + 5 - across / 2 - 10) : x;
        if (state.stale) items.push(row({kind: "ellipse", id: named(id, "stale"), x: left, y: r2(y - 3), w: 6, h: 6, fill: "warn",
            label: state.failed ? "stale: the last read failed" : "stale"}));
        items.push(row({kind: "text", id: named(id, "fresh"), x: middle ? r2(x + (state.stale ? 5 : 0)) : r2(left + (state.stale ? 10 : 0)), y,
            text: state.text, size: type.caption, color: "secondary", anchor: middle ? "middle" : "start",
            width: room(width - (state.stale ? 10 : 0))}));
        return items;
    };
    const stepMarks = Object.freeze({pending: "to do", running: "running", done: "done", failed: "failed", dropped: "dropped",
        unconfirmed: "unconfirmed"});
    const stepMark = (id, state, live, mid, declared) => {
        const at = r2(mid), label = declared && state === "done" ? "marked done" : stepMarks[state] ?? stepMarks.pending;
        const part = named(id, state);
        if (state === "running") return row({kind: "ellipse", id: part, label, x: 2, y: r2(at - 4), w: 8, h: 8, fill: "primary",
            glow: {radius: 4}, motion: live ? breathe : undefined});
        if (state === "done" && declared) return row({kind: "ellipse", id: part, label, x: 3, y: r2(at - 3), w: 6, h: 6,
            fill: "secondary"});
        if (state === "done") return row({kind: "symbol", id: part, label, x: 6, y: at, size: 11, name: "checkmark", color: "secondary"});
        if (state === "failed") return row({kind: "symbol", id: part, label, x: 6, y: at, size: 11, name: "xmark", color: "bad"});
        if (state === "unconfirmed") return row({kind: "symbol", id: part, label, x: 6, y: at, size: 11, name: "questionmark",
            color: "warn"});
        if (state === "dropped") return row({kind: "rect", id: part, label, x: 1, y: r2(at - 0.75), w: 10, h: 1.5, r: 0.75,
            fill: "secondary"});
        return row({kind: "ellipse", id: named(id, "pending"), label: stepMarks.pending, x: 1.5, y: r2(at - 4.5), w: 9, h: 9,
            stroke: "secondary", line: 1.5});
    };
    const stepsMoving = 24;
    const stepName = item => {
        const titled = typeof item.title === "string" && item.title.trim() ? item.title : null;
        let words = said(titled ?? item.text, 160);
        if (!titled) words = words.replace(/^(Completed|Running|Failed|Completion not confirmed):\s+/, "");
        if (/^[a-z0-9]+(?:-[a-z0-9]+)+$/.test(words)) {
            const spaced = words.replace(/-/g, " ");
            words = spaced[0].toUpperCase() + spaced.slice(1);
        }
        return words;
    };
    const steps = options => {
        const given = options && typeof options === "object" ? options : {};
        const {id = "steps", rows, read, ended, width = 320, limit = 12, key} = given;
        const state = read === undefined || read === null ? null : fresh(read);
        const answer = read && read.value && typeof read.value === "object" ? read.value : null;
        const record = answer && answer.result && typeof answer.result === "object" && Array.isArray(answer.result.steps)
            ? answer.result : answer;
        const authored = Array.isArray(rows);
        const source = authored ? rows : record ? record.steps : null;
        const over = ended ?? (record ? record.state === "ended" : false);
        const pitch = space.xl, lead = space.m + space.s + 2, tail = 56;
        const text = r2(Math.max(1, width - lead - tail));
        const items = [];
        let y = 0;
        const finish = () => {
            const block = draw.canvas(width, r2(Math.max(1, y)), items, key ?? String(id));
            if (width - tail > 0) block.canvas.stretch = r2(width - tail);
            return block;
        };
        const line = (part, words, size, color = "secondary") => {
            const high = size === type.caption ? space.l : pitch;
            items.push(row({kind: "text", id: named(id, part), x: lead, y: r2(y + high / 2), text: words, size, color,
                width: r2(Math.max(1, width - lead - (part === "summary" ? tail : 0)))}));
            y += high;
        };
        if (authored) line("declared", "Declared progress, not receipts", type.caption);
        if (!Array.isArray(source)) {
            if (state && state.failed) {
                items.push(...failure(id, read, 0, r2(y + pitch / 2), width));
                y += pitch;
            } else line("none", over || !state ? "No steps" : "Not read yet", type.body);
            return finish();
        }
        const cap = Math.max(1, Math.min(40, Math.round(Number(limit) || 12)));
        const usable = list => list.map(item => typeof item === "string" ? {text: item, state: "pending"} : item)
            .filter(item => item && typeof item === "object");
        const counted = !authored && record ? Math.max(0, Number(record.earlier_steps) || 0) : 0;
        const taken = usable(source), total = taken.length + counted;
        if (total > 1) {
            const spent = record && typeof record.elapsed === "number" && Number.isFinite(record.elapsed) && record.elapsed >= 0
                ? " · " + fmt.duration(record.elapsed) : "";
            const failed = taken.filter(item => item.state === "failed").length;
            if (failed) items.push(row({kind: "rect", id: named(id, "failedwell"), x: r2(width - tail + space.xs), y: r2(y + 1),
                w: tail - space.xs, h: space.l - 2, r: 4, fill: "#000000B8"}),
                row({kind: "text", id: named(id, "failedcount"), x: r2(width - space.xs), y: r2(y + space.l / 2),
                text: failed + " failed", size: type.caption, anchor: "end", color: "bad", width: tail - space.s - space.xs}));
            line("summary", total + " steps" + spent, type.caption);
            y += space.xs;
        }
        let moving = 0;
        const listed = list => {
            const shown = list.slice(Math.max(0, list.length - cap));
            const earlier = list.length - shown.length + counted;
            if (earlier > 0) line("earlier", (counted > 0 ? "At least " : "") + earlier + " earlier",
                type.caption);
            if (!shown.length) line("none", over ? "No steps" : "No steps yet", type.body);
            shown.forEach((item, index) => {
                const n = Number.isFinite(Number(item.n)) ? Number(item.n) : list.length - shown.length + index + 1;
                const part = "r" + n, mid = y + pitch / 2;
                const status = Object.prototype.hasOwnProperty.call(stepMarks, item.state) ? item.state : "unconfirmed";
                const live = status === "running" && !over && !(state && state.stale) && moving < stepsMoving;
                if (live) moving += 1;
                const seconds = item.elapsed;
                const time = status !== "pending" && status !== "dropped" && status !== "running" && typeof seconds === "number"
                    && Number.isFinite(seconds) && seconds >= 0 ? fmt.duration(seconds) : null;
                items.push(stepMark(named(id, part), status, live, mid, authored));
                items.push(row({kind: "text", id: named(id, part + ":t"), x: lead, y: r2(mid), text: stepName(item), size: type.body,
                    weight: status === "running" ? "medium" : undefined, color: status === "running" ? "primary" : "secondary",
                    width: text, lines: 2}));
                if (time) items.push(row({kind: "text", id: named(id, part + ":e"), x: r2(width), y: r2(mid), text: time,
                    size: type.caption, mono: true, anchor: "end", color: "tertiary", width: tail - space.xs}));
                y += pitch;
            });
        };
        listed(taken);
        if (state && state.failed) {
            items.push(...failure(id, read, 0, r2(y + 9), width));
            y += 18;
        } else if (state && state.stale) {
            items.push(...caption(id, state, 0, r2(y + 9), width));
            y += 18;
        }
        return finish();
    };
    const change = (delta, better) => {
        const given = typeof delta === "object" ? Number(delta.value) : delta;
        const n = typeof given === "number" ? given
            : parseFloat(String(given).replace(/−/g, "-").replace(/[^0-9.+-]/g, "")) || 0;
        const words = typeof delta === "object" ? fmt.signed(n, {percent: delta.percent === true, digits: delta.digits})
            : typeof delta === "number" ? fmt.signed(delta) : String(delta);
        const moved = (typeof given === "number" ? signed(words) : /[1-9]/.test(words)) ? n : 0;
        return {words, moved, shade: !moved ? "secondary" : (moved > 0) === (better !== "down") ? "good" : "bad"};
    };
    const changed = (id, delta, better, x, y, size, width) => {
        const {words, moved, shade} = change(delta, better), shift = moved ? size + 3 : 0, items = [];
        if (moved) items.push(row({kind: "symbol", id: named(id, "arrow"), x: r2(x + 5), y, size: size - 1, color: shade,
            name: moved > 0 ? "arrow.up.right" : "arrow.down.right"}));
        items.push(row({kind: "text", id: named(id, "delta"), x: r2(x + shift), y, text: words, size, weight: "medium", mono: true,
            color: shade, width: room(width - shift)}));
        return items;
    };
    const object = options => options && typeof options === "object" ? options : {};
    const sheet = (width, height, items, key, stretch) => {
        const made = draw.canvas(room(width), room(height), items, key);
        if (stretch !== undefined) made.canvas.stretch = r2(stretch);
        return made;
    };
    const absent = (id, read, y, width) => {
        const state = read === undefined || read === null ? null : fresh(read);
        if (state && state.failed) return failure(id, read, 0, r2(y + space.l / 2), width);
        return [draw.skeleton({id: named(id, "wait"), width, height: 3 * space.xl, lines: 3, y})];
    };
    const aboutFrom = (items, from, about) => {
        if (!missing(about)) for (let at = from; at < items.length; at += 1) items[at] = {...items[at], about: String(about)};
    };
    const list = options => {
        const {id = "list", rows, width = 320, key, read} = object(options);
        const state = read === undefined || read === null ? null : fresh(read), dim = state && state.stale ? 0.5 : undefined;
        const taken = Array.isArray(rows) ? rows.filter(item => item && typeof item === "object").slice(0, 40) : null;
        if (!taken) return sheet(width, 3 * space.xl, absent(id, read, 0, width), key ?? String(id));
        const lead = taken.some(item => !missing(item.tone) || !missing(item.symbol)) ? space.l + space.xs : 0, items = [];
        let y = 0;
        if (!taken.length) {
            items.push(row({kind: "text", id: named(id, "none"), x: 0, y: space.l, text: "Nothing yet", size: type.body, color: "secondary",
                width: room(width)}));
            y = 2 * space.l;
        }
        taken.forEach((item, index) => {
            const part = named(id, item.id ?? index), value = missing(item.value) ? "" : String(item.value);
            const from = items.length, pitch = item.detail ? 11 * space.xs : 2 * space.l, top = r2(y + (item.detail ? 15 : space.l));
            const valueRoom = value ? r2(Math.min(width / 2, graphemes(value).length * 8 + space.xs)) : 0;
            const words = room(width - lead - valueRoom - (value ? space.s : 0));
            if (index > 0) items.push(row({kind: "line", id: named(part, "rule"), x1: lead, y1: r2(y), x2: width, y2: r2(y),
                stroke: "primary", opacity: 0.08, line: 0.5}));
            if (!missing(item.symbol)) items.push(row({kind: "symbol", id: named(part, "mark"), x: 7, y: top, size: type.body,
                name: String(item.symbol), color: item.tone ?? "secondary", opacity: dim}));
            else if (!missing(item.tone)) items.push(row({kind: "ellipse", id: named(part, "mark"), x: 4, y: r2(top - 3), w: 6, h: 6,
                fill: item.tone, opacity: dim}));
            items.push(row({kind: "text", id: named(part, "label"), x: lead, y: top, text: said(item.label, 300), size: type.body,
                color: "primary", width: words}));
            if (item.detail) items.push(row({kind: "text", id: named(part, "detail"), x: lead, y: r2(top + 17), text: said(item.detail, 300),
                size: type.caption, color: "secondary", width: words}));
            if (value) items.push(row({kind: "text", id: named(part, "value"), x: width, y: top, text: value, size: type.body, mono: true,
                anchor: "end", color: "secondary", width: room(valueRoom), fit: "shrink"}));
            aboutFrom(items, from, item.about);
            y += pitch;
        });
        if (state && state.stale) { items.push(...caption(id, state, 0, r2(y + 9), width)); y += 18; }
        return sheet(width, y, items, key ?? String(id), width / 2);
    };
    const progress = options => {
        const {id = "progress", rows, width = 320, key, read} = object(options);
        const state = read === undefined || read === null ? null : fresh(read), dim = state && state.stale ? 0.5 : undefined;
        const taken = Array.isArray(rows) ? rows.filter(item => item && typeof item === "object").slice(0, 40) : null;
        if (!taken) return sheet(width, 3 * space.xl, absent(id, read, 0, width), key ?? String(id));
        const pitch = 10 * space.xs, items = [];
        let y = 0;
        if (!taken.length) items.push(row({kind: "text", id: named(id, "none"), x: 0, y: space.l, text: "Nothing yet", size: type.body,
            color: "secondary", width: room(width)}));
        taken.forEach((item, index) => {
            const from = items.length, part = named(id, item.id ?? index), max = item.max ?? 100, f = clamp(Number(item.value) / (Number(max) || 1));
            const value = missing(item.value) ? "–" : String(item.text ?? (Number(max) === 100 ? fmt.number(item.value) + "%"
                : fmt.number(item.value) + " of " + fmt.number(max)));
            const valueRoom = r2(Math.min(width * 0.4, graphemes(value).length * 7 + space.xs)), long = r2(Math.max(4, width * f));
            items.push(row({kind: "text", id: named(part, "label"), x: 0, y: r2(y + 10), text: said(item.label, 300), size: type.body,
                    color: "primary", width: room(width - valueRoom - space.s)}),
                row({kind: "text", id: named(part, "value"), x: width, y: r2(y + 10), text: value, size: type.caption, mono: true,
                    anchor: "end", color: "secondary", width: room(valueRoom), fit: "shrink"}),
                row({kind: "rect", id: named(part, "track"), x: 0, y: r2(y + 24), w: width, h: 4, r: 2, fill: "primary", opacity: 0.1}),
                row({kind: "rect", id: named(part, "fill"), x: 0, y: r2(y + 24), w: long, h: 4, r: 2, fill: item.tone ?? "accent",
                    opacity: missing(item.value) || f <= 0 ? 0 : dim ?? 1}));
            aboutFrom(items, from, item.about);
            y += pitch;
        });
        y = taken.length ? y - space.m : 2 * space.l;
        if (state && state.stale) { items.push(...caption(id, state, 0, r2(y + 13), width)); y += 22; }
        return sheet(width, y, items, key ?? String(id));
    };
    const tiles = options => {
        const {id = "tiles", tiles: given, columns = 2, width = 320, key, read} = object(options);
        const taken = Array.isArray(given) ? given.filter(item => item && typeof item === "object").slice(0, 12) : null;
        if (!taken) return sheet(width, 3 * space.xl, absent(id, read, 0, width), key ?? String(id));
        const foot = named(id, "foot"), whole = read && typeof read === "object" ? read : null;
        if (!taken.length) {
            const failed = !!whole && fresh(whole).failed && missing(whole.value);
            const shown = failed ? failure(foot, whole, 0, space.l, width)
                : [row({kind: "text", id: named(foot, "none"), x: 0, y: space.l, text: "Nothing yet", size: type.body, color: "secondary",
                    width: room(width)})].concat(whole ? caption(foot, fresh(whole, true), 0, r2(space.l + 22), width) : []);
            return sheet(width, 2 * space.l + (!failed && whole ? 22 : 0), shown, key ?? String(id));
        }
        const across = Math.max(1, Math.min(4, Math.round(Number(columns) || 2))), gap = space.s;
        const w = r2((width - gap * (across - 1)) / across), pad = space.m, inner = room(w - 2 * pad);
        const hasDelta = taken.some(item => !missing(item.delta)), hasTrace = taken.some(item => "points" in item);
        const body = hasDelta ? 19 * space.xs : 15 * space.xs, traceTop = body + space.xs;
        const h = (hasTrace ? traceTop + 7 * space.xs : body) + pad, items = [];
        taken.forEach((tile, index) => {
            const part = named(named(id, "tile"), tile.id ?? index), x = r2((index % across) * (w + gap)), y = r2(Math.floor(index / across) * (h + gap));
            const state = tile.read === undefined || tile.read === null ? null : fresh(tile.read);
            const failed = missing(tile.value) && !!state && state.failed;
            const face = [row({kind: "rect", id: named(part, "ground"), x: 0, y: 0, w, h, r: space.m, fill: "primary", opacity: 0.05}),
                row({kind: "text", id: named(part, "label"), x: pad, y: 20, text: said(tile.label, 120), size: type.caption, weight: "medium",
                    color: "secondary", width: room(inner - (state && state.stale ? space.m : 0))})];
            if (state && state.stale) face.push(row({kind: "ellipse", id: named(part, "stale"), x: r2(w - pad - 6), y: 17, w: 6, h: 6,
                fill: "warn", label: state.failed ? "stale: the last read failed" : "stale, " + state.text}));
            if (failed) face.push(...failure(part, tile.read, pad, 44, inner));
            else if (missing(tile.value)) face.push(row({kind: "rect", id: named(part, "wait"), x: pad, y: 35, w: r2(inner * 0.6), h: 18,
                r: 6, fill: "primary", opacity: 0.1, label: "loading", motion: breathe}));
            else face.push(row({kind: "text", id: named(part, "value"), x: pad, y: 44, text: String(tile.value), size: 22,
                weight: "semibold", design: "rounded", mono: true, color: tile.tone ?? "primary", width: inner, fit: "shrink"}));
            if (!missing(tile.delta) && !missing(tile.value)) face.push(...changed(part, tile.delta, tile.better, pad, 68, type.caption, inner));
            if ("points" in tile) face.push(draw.spark({id: named(part, "trace"), points: tile.points, width: inner, height: 7 * space.xs,
                tone: tile.trace ?? "accent", x: pad, y: traceTop}));
            items.push(row({kind: "group", id: part, x, y, items: face, label: said(tile.label, 120), about: tile.about}));
        });
        const rows = Math.ceil(taken.length / across), tall = rows * h + (rows - 1) * gap;
        const held = taken.map(tile => tile.read).filter(entry => entry && typeof entry === "object");
        const footed = whole ?? (held.length ? held.reduce((oldest, entry) => ageOf(entry) > ageOf(oldest) ? entry : oldest) : null);
        const footer = footed ? caption(foot, fresh(footed, true), 0, r2(tall + 13), width) : [];
        return sheet(width, tall + (footer.length ? 22 : 0), items.concat(footer), key ?? String(id));
    };
    const hero = options => {
        const {id = "hero", value, label, delta, better = "up", points, tone: ink = "primary", trace = "accent", read, width = 320,
            size = type.large, key} = object(options);
        const state = read === undefined || read === null ? null : fresh(read);
        const failed = missing(value) && !!state && state.failed, items = [];
        let y = 0;
        if (label) { items.push(row({kind: "text", id: named(id, "label"), x: 0, y: 8, text: said(label, 200), size: type.caption,
            weight: "medium", color: "secondary", width: room(width)})); y = space.l + space.xs; }
        const line = Math.max(space.xl, Math.round(size * 1.25 / space.xs) * space.xs), mid = r2(y + line / 2);
        if (failed) items.push(...failure(id, read, 0, mid, width));
        else if (missing(value)) items.push(row({kind: "rect", id: named(id, "wait"), x: 0, y: r2(mid - size * 0.35), w: r2(Math.min(width, size * 4)),
            h: r2(size * 0.7), r: 6, fill: "primary", opacity: 0.1, label: "loading", motion: breathe}));
        else items.push(row({kind: "text", id: named(id, "value"), x: 0, y: mid, text: String(value), size: fit(size, 8, 96), weight: "semibold",
            design: "rounded", mono: true, color: ink, width: room(width), fit: "shrink"}));
        y += line;
        if (!missing(delta) && !missing(value)) { items.push(...changed(id, delta, better, 0, r2(y + 10), type.body, width)); y += space.l + space.s; }
        if (points !== undefined) {
            y += space.s;
            items.push(draw.spark({id: named(id, "trace"), points, width, height: 14 * space.xs, tone: trace, y}));
            y += 14 * space.xs;
        }
        if (state && !failed) { items.push(...caption(id, state, 0, r2(y + 13), width)); y += 22; }
        return sheet(width, y, items, key ?? String(id));
    };
    const draw = Object.freeze({
        canvas: (width, height, items, key = "canvas") => ({kind: "canvas", key, canvas: {width, height, items}}),
        skeleton({id, width = 120, height = 12, lines, x = 0, y = 0}) {
            const n = missing(lines) ? 0 : Math.max(1, Math.min(12, Math.round(Number(lines) || 1))), bars = [];
            if (!n) bars.push(row({kind: "rect", id: named(id, "bar0"), x: 0, y: 0, w: width, h: height, r: r2(Math.min(8, height / 2)),
                fill: "primary", opacity: 0.1}));
            const pitch = n ? height / n : 0, h = r2(Math.max(4, Math.min(10, pitch * 0.6)));
            for (let i = 0; i < n; i++) bars.push(row({kind: "rect", id: named(id, "bar" + i), x: 0, y: r2(i * pitch + (pitch - h) / 2),
                w: r2(width * (n > 1 && i === n - 1 ? 0.6 : i % 2 ? 0.86 : 1)), h, r: r2(h / 2), fill: "primary", opacity: 0.1}));
            return row({kind: "group", id, x, y, items: bars, label: "loading", motion: breathe});
        },
        ring({id, value, max = 100, label, sub, text, tone: ink = "accent", size = 160, line, read, x = 0, y = 0}) {
            const state = read === undefined ? null : fresh(read), failed = missing(value) && !!state && state.failed;
            const f = clamp(Number(value) / (Number(max) || 1)), c = size / 2, sweep = r2(360 * f);
            const w = r2(line ?? Math.max(4, size * 0.085)), r = r2(Math.max(0, c - w / 2 - Math.max(2, w * 0.35)));
            const inner = Math.max(1, 2 * (r - w / 2)), lift = label || sub ? size * 0.045 : 0, under = r2(c + size * 0.14);
            const dim = state && state.stale ? 0.5 : undefined, waiting = missing(value) && !failed;
            const items = [row({kind: "arc", id: named(id, "track"), cx: c, cy: c, r, from: 0, to: 360, stroke: "primary", line: w, opacity: 0.1,
                motion: waiting ? breathe : undefined})];
            if (waiting) {
                const bw = r2(inner * 0.42), bh = r2(fit(size * 0.11, 6, 40));
                items.push(row({kind: "rect", id: named(id, "wait"), x: r2(c - bw / 2), y: r2(c - lift - bh / 2), w: bw, h: bh, r: r2(bh / 2),
                    fill: "primary", opacity: 0.1, label: "loading", motion: breathe}));
            } else if (failed) {
                items.push(...failure(id, read, c, r2(c - lift), r2(inner * 0.8), true));
            } else {
                items.push(row({kind: "arc", id: named(id, "arc"), cx: c, cy: c, r, from: 0, to: sweep, line: w, round: true, opacity: dim,
                        glow: {radius: fit(w * 0.45, 0, 60)},
                        stroke: {angular: [ink, ink], opacities: [0.5, 1], from: -12, stops: [0, Math.min(1, r2((sweep + 12) / 360))]}}),
                    row({kind: "text", id: named(id, "value"), x: c, y: r2(c - lift), text: amount(value, max, text), size: fit(size * 0.19, 8, 96),
                        weight: "semibold", design: "rounded", mono: true, anchor: "middle", color: "primary",
                        width: room(inner * 0.82), fit: "shrink"}));
            }
            const big = size >= 200 ? type.body : type.caption;
            if (label) items.push(row({kind: "text", id: named(id, "label"), x: c, y: under, text: String(label),
                size: big, weight: "medium", anchor: "middle", color: "secondary", width: room(inner * 0.75)}));
            if (sub) items.push(row({kind: "text", id: named(id, "sub"), x: c, y: r2(under + Math.max(space.l, big + 3)), text: String(sub),
                size: type.caption, anchor: "middle", color: "secondary", opacity: 0.8, width: room(inner * 0.66)}));
            if (state && !failed) items.push(...caption(id, state, c, r2(size + 9), size, true));
            return row({kind: "group", id, x, y, items});
        },
        bar({id, value, max = 100, label, text, tone: ink = "accent", width = 200, height = 6, read, x = 0, y = 0}) {
            const state = read === undefined ? null : fresh(read), failed = missing(value) && !!state && state.failed;
            const f = clamp(Number(value) / (Number(max) || 1)), top = label || text !== null ? space.xl - space.xs : 0;
            const long = r2(Math.max(height, width * f)), dim = state && state.stale ? 0.5 : undefined;
            const items = [row({kind: "rect", id: named(id, "track"), x: 0, y: top, w: width, h: height, r: height / 2, fill: "primary",
                opacity: 0.1, motion: missing(value) && !failed ? breathe : undefined})];
            if (!missing(value)) items.push(row({kind: "rect", id: named(id, "fill"), x: 0, y: top, w: long, h: height, r: height / 2,
                opacity: f > 0 ? dim ?? 1 : 0,
                fill: {linear: [ink, ink], opacities: [0.7, 1], from: [0, top], to: [long, top]}}));
            if (label) items.push(row({kind: "text", id: named(id, "label"), x: 0, y: 8, text: String(label), size: type.caption, weight: "medium",
                color: "secondary", width: room(width * 0.62)}));
            if (!missing(value) && text !== null) items.push(row({kind: "text", id: named(id, "value"), x: width, y: 8,
                text: amount(value, max, text), size: type.caption, weight: "semibold", mono: true, anchor: "end", color: "primary",
                width: room(width * 0.36), fit: "shrink"}));
            if (failed) items.push(...failure(id, read, 0, r2(top + height + 9), width));
            else if (state) items.push(...caption(id, state, 0, r2(top + height + 9), width));
            return row({kind: "group", id, x, y, items});
        },
        spark({id, points, width = 200, height = 48, tone: ink = "accent", min, max, area = true, dot = true, label = "trend", x = 0, y = 0}) {
            if (missing(points)) return draw.skeleton({id, width, height: r2(height * 0.6), x, y: r2(y + height * 0.4)});
            let pairs = points.map((p, i) => Array.isArray(p) ? [Number(p[0]), Number(p[1])] : [i, Number(p)]).filter(p => p.every(Number.isFinite));
            if (pairs.length > 240) pairs = Array.from({length: 240}, (_, i) => pairs[Math.round(i * (pairs.length - 1) / 239)]);
            if (pairs.length < 2) return row({kind: "group", id, x, y, items: [{kind: "path", points: [[0, height - 1], [width, height - 1]],
                stroke: "tertiary", line: 1}]});
            const xs = pairs.map(p => p[0]), ys = pairs.map(p => p[1]), pad = 3;
            const low = min ?? Math.min(...ys), high = max ?? Math.max(...ys);
            const sx = scale([Math.min(...xs), Math.max(...xs)], [pad, width - pad]);
            const sy = scale(low === high ? [low - 1, high + 1] : [low, high], [height - pad, pad]);
            const line = pairs.map(([px, py]) => [r2(sx(px)), r2(clamp(sy(py), 0, height))]);
            const end = line[line.length - 1], start = line[0][0], items = [];
            if (area) items.push(row({kind: "group", id: named(id, "under"), clip: {kind: "rect", x: 0, y: 0, w: width, h: height,
                    fade: {from: [r2(start + (end[0] - start) * 0.92), 0], to: [r2(end[0] + 0.5), 0]}},
                items: [row({kind: "path", id: named(id, "area"), points: [...line, end, [end[0], height], [start, height]], smooth: true,
                    fill: {linear: [ink, ink], opacities: [0.28, 0], from: [0, 0], to: [0, height]}})]}));
            items.push(row({kind: "path", id: named(id, "line"), label, points: line, smooth: true, stroke: ink, line: 2, round: true}));
            if (dot) items.push(row({kind: "ellipse", id: named(id, "dot"), x: r2(end[0] - 3), y: r2(end[1] - 3), w: 6, h: 6, fill: ink,
                glow: {radius: 5}}));
            return row({kind: "group", id, x, y, items});
        },
        stat({id, value, label, delta, better = "up", size = 26, tone: ink = "primary", width = 160, read, x = 0, y = 0}) {
            const state = read === undefined ? null : fresh(read), failed = missing(value) && !!state && state.failed;
            const items = [], mid = r2(size * 0.6);
            let at = r2(size * 1.2 + 7);
            if (failed) items.push(...failure(id, read, 0, mid, width));
            else if (missing(value)) {
                const h = r2(size * 0.7);
                items.push(row({kind: "rect", id: named(id, "wait"), x: 0, y: r2(mid - h / 2), w: r2(Math.min(width, size * 3.2)), h, r: 6,
                    fill: "primary", opacity: 0.1, label: "loading", motion: breathe}));
            } else items.push(row({kind: "text", id: named(id, "value"), x: 0, y: mid, text: String(value), size: fit(size, 8, 96),
                weight: "semibold", design: "rounded", mono: true, color: ink, width: room(width), fit: "shrink"}));
            if (label) {
                items.push(row({kind: "text", id: named(id, "label"), x: 0, y: at, text: String(label), size: type.caption, weight: "medium",
                    color: "secondary", width: room(width)}));
                at = r2(at + 16);
            }
            if (!missing(delta) && !missing(value)) {
                items.push(...changed(id, delta, better, 0, at, type.caption, width));
                at = r2(at + 16);
            }
            if (state && !failed) items.push(...caption(id, state, 0, at, width));
            return row({kind: "group", id, x, y, items});
        },
        dot: ({id, tone: ink = "good", pulse = false, size = 8, label, x = 0, y = 0}) => row({kind: "ellipse", id, label,
            x: r2(x - size / 2), y: r2(y - size / 2), w: size, h: size, fill: ink, glow: {radius: fit(size * 0.75, 0, 60)},
            motion: pulse ? {kind: "pulse", period: 2, low: 0.45} : undefined}),
        ticks({id, cx, cy, r, count = 12, from = 0, to = 360, length = 6, major = 0, line = 1, color = "tertiary"}) {
            const n = Math.max(1, Math.min(120, Math.round(count))), full = Math.abs(to - from) >= 360, items = [];
            for (let i = 0; i < n; i++) {
                const rad = (from + (to - from) * i / (full ? n : Math.max(1, n - 1)) - 90) * Math.PI / 180;
                const big = major > 0 && i % major === 0, inner = r - (big ? length * 1.6 : length);
                items.push({kind: "path", points: [[r2(cx + Math.cos(rad) * inner), r2(cy + Math.sin(rad) * inner)],
                    [r2(cx + Math.cos(rad) * r), r2(cy + Math.sin(rad) * r)]], stroke: big ? "secondary" : color, line: big ? line * 1.5 : line,
                    round: true});
            }
            return row({kind: "group", id, items});
        },
        steps,
        list,
        progress,
        tiles,
        hero
    });
    const composed = kind => (fields = {}) => {
        const {key, ...given} = fields;
        return {kind, key: String(key ?? kind), [kind]: row(given)};
    };
    return Object.freeze({fact, all: (...terms) => combine(true, terms), any: (...terms) => combine(false, terms),
        row, graphemes, plain, bounded, clamp, scale, fmt, tone, fresh, type, space, draw,
        stat: composed("stat"), gauge: composed("gauge"), table: composed("table"), timeline: composed("timeline"), view: composed("view")});
})
