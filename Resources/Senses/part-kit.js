(function install(roots, call, settings) {
    const {optionKeys, requestKeys, files, workspace, dataRoot, home, measurementSystem, locale} = settings;
    const followed = new WeakMap(), proxies = new WeakMap(), given = new WeakSet(), missed = [], read = [];
    const quiet = ["form", "more", "again", "then", "toJSON"];
    let blank = false, touched, turned;
    const plain = value => followed.get(value) ?? value;
    const holds = value => value !== null && typeof value === "object";
    function follow(value, source, path) {
        if (!holds(value) || followed.has(value) || given.has(value)) return value;
        if (proxies.has(value)) return proxies.get(value);
        const list = Array.isArray(value);
        const proxy = new Proxy(value, {
            get(target, key, receiver) {
                const held = Reflect.get(target, key, receiver);
                if (typeof key !== "string") return held;
                const own = Reflect.getOwnPropertyDescriptor(target, key), row = list && /^\d+$/.test(key);
                if (own && !list && !holds(held) || !own && (row || !(key in target) && !quiet.includes(key))) touched = {source, path, key, held};
                if (own) return holds(held) && (own.configurable || own.writable) ? follow(held, source, [...path, list ? null : key]) : held;
                if (key === "toString") turned = {source, path};
                if (key in target || quiet.includes(key) || row || missed.length === 64) return held;
                const spot = JSON.stringify([path, key]);
                if (!source.spots.has(spot)) {
                    source.spots.add(spot);
                    missed.push({source, path, key});
                }
                return held;
            },
            defineProperty(target, key, property) {
                if (holds(property.value) && !followed.has(property.value)) given.add(property.value);
                return Reflect.defineProperty(target, key, property);
            }
        });
        followed.set(proxy, value);
        proxies.set(value, proxy);
        return proxy;
    }
    const filled = value => value !== null && value !== undefined && value !== "" && (!holds(value) || Object.keys(value).length > 0);
    const placed = path => path.reduce((at, step) => step === null ? at + "[]" : typeof step === "number" ? at + "[" + step + "]"
        : at ? at + "." + step : step, "");
    const begins = before => !before.trim() || /(?:\n\s*(?:[-*+>#\u2022]+|\d+[.)])?\s*|[.!?:\u2026]["'\u201D\u2019)\]]*\s+|[\u3002\uFF01\uFF1F]["'\u201D\u2019)\]\u300D]*\s*)$/.test(before.slice(-200));
    const ends = (text, after) => !after.trim() || /^[^\S\n]*\n|^["'\u201D\u2019)\]\u300D]*[.!?\u2026\u3002\uFF01\uFF1F]/.test(after.slice(0, 200))
        || /[.!?\u2026]["'\u201D\u2019)\]]*$/.test(text) && /^["'\u201D\u2019)\]]*\s/.test(after.slice(0, 200))
        || /[\u3002\uFF01\uFF1F]["'\u201D\u2019)\]\u300D]*$/.test(text);
    function whole(box, room, more) {
        const queue = [{holder: box, key: "returned", path: ["returned"]}], pieces = [], texts = new Set(), seen = new Set();
        for (const {holder, key, path} of queue) {
            if (pieces.length === 64) break;
            const held = holder[key];
            if (typeof held === "string") {
                const bare = held.replace(/^\s*(?:\u2026|\.{3})?\s*/, "").replace(/\s*(?:\u2026|\.{3})?\s*$/, "");
                if (bare.length >= 40 && /\s/.test(bare)) pieces.push({holder, key, path, bare});
            } else if (holds(held) && queue.length < 20000) {
                for (const name of Object.keys(held)) {
                    const step = Array.isArray(held) ? Number(name) : name;
                    if (holder !== box || name !== "say") queue.push({holder: held, key: step, path: [...path, step]});
                }
            }
        }
        const kept = {room, completed: false};
        const unread = pieces.length ? read.map(source => source.value) : [];
        for (let size = 0; unread.length && size < 8000000;) {
            const held = unread.pop();
            if (typeof held === "string" && held.length >= 40) { texts.add(held.trim()); size += held.length; }
            else if (holds(held) && !seen.has(held)) { seen.add(held); for (const name of Object.keys(held)) unread.push(held[name]); }
        }
        if (unread.length) return kept;
        const cut = [];
        for (const piece of pieces) {
            if (texts.has(piece.bare)) continue;
            let from;
            for (const text of texts) if (text.includes(piece.bare)) {
                if (from !== undefined) { from = undefined; break; }
                from = text;
            }
            if (from === undefined) continue;
            const start = from.indexOf(piece.bare), end = start + piece.bare.length;
            if (from.indexOf(piece.bare, start + 1) >= 0 || begins(from.slice(0, start)) && ends(piece.bare, from.slice(end))) continue;
            cut.push({...piece, from, start});
        }
        const given = new Set();
        for (const {holder, key, path, bare, from, start} of cut.sort((one, other) => one.from.length - other.from.length)) {
            if (given.has(from)) continue;
            given.add(from);
            const fits = from.length - bare.length <= room;
            const text = fits ? from : from.slice(start, start + bare.length + room).toWellFormed();
            room -= Math.max(0, text.length - bare.length);
            holder[key] = text;
            kept.completed = true;
            if (!fits) more.push({at: placed(path), shown: text.length, of: from.length});
        }
        kept.room = room;
        return kept;
    }
    function standing(source, path) {
        let rows = [source.value];
        for (const step of path) {
            rows = rows.flatMap(row => !holds(row) ? [] : step === null ? (Array.isArray(row) ? row : []) : Object.hasOwn(row, step) ? [row[step]] : []);
        }
        return rows.filter(holds);
    }
    const kind = value => value === null ? "null" : Array.isArray(value) ? "list of " + value.length : typeof value;
    function nearest(key, names) {
        const bare = name => name.replace(/_/g, "").toLowerCase(), asked = bare(key);
        const words = name => name.replace(/([a-z0-9])([A-Z])/g, "$1_$2").toLowerCase().split("_").filter(word => word.length > 3);
        const apart = name => Math.min(between(bare(name)), ...words(name).map(word => between(word) + 0.05));
        const between = other => {
            if (asked === other) return 0;
            if (Math.min(asked.length, other.length) > 2 && (asked.includes(other) || other.includes(asked))) return 0.1;
            let past, row = Array.from({length: other.length + 1}, (_, i) => i);
            for (let i = 1; i <= asked.length; i++) {
                const next = [i];
                for (let j = 1; j <= other.length; j++) {
                    const swapped = i > 1 && j > 1 && asked[i - 1] === other[j - 2] && asked[i - 2] === other[j - 1];
                    next.push(Math.min(next[j - 1] + 1, row[j] + 1, row[j - 1] + (asked[i - 1] === other[j - 1] ? 0 : 1), swapped ? past[j - 2] + 1 : Infinity));
                }
                [past, row] = [row, next];
            }
            return row[other.length] / Math.max(asked.length, other.length, 1);
        };
        return names.map(name => ({name, far: apart(name)})).filter(({far}) => far <= 0.4).sort((one, other) => one.far - other.far)[0]?.name;
    }
    function fault(error) {
        if (!(error instanceof Error)) return;
        const text = String(error.message);
        if (error instanceof SyntaxError && turned && /identifier "object"/.test(text)) {
            return {read: turned.source.name, field: placed(turned.path) || "the answer", is: "object, not text"};
        }
        if (!(error instanceof TypeError) || !/is not (a function|an object|iterable|a constructor)|null or undefined|\((evaluating|near) /i.test(text)) return;
        const said = new Set(text.match(/[\w$]+/g)), method = /([\w$]+) is not a function/.exec(text)?.[1];
        const lacks = touched && (touched.held === null || touched.held === undefined || method && typeof touched.held[method] !== "function");
        const spot = missed.findLast(({key}) => said.has(key)) ?? (lacks ? touched : missed.at(-1));
        if (!spot) return;
        const {source, path, key, held} = spot, rows = standing(source, path), lists = rows.filter(Array.isArray), row = lists.length && /^\d+$/.test(key);
        const field = row ? placed([...path, Number(key)]) : placed([...path, key]);
        if (row) return {read: source.name, field, is: "missing", on: lists.length > 1 ? "one of " + lists.length + " lists" : kind(lists[0])};
        if (held !== undefined && held !== null) return {read: source.name, field, is: kind(held)};
        const fields = new Map();
        for (const each of (lists.length ? lists.flat() : rows).slice(0, 200)) {
            if (!holds(each) || Array.isArray(each)) continue;
            for (const name of Object.keys(each)) if (/^\w{1,32}$/.test(name) && !fields.get(name)) fields.set(name, each[name]);
        }
        const names = [...fields.keys()], listed = names.filter(name => Array.isArray(fields.get(name)));
        const near = lists.length ? fields.has(key) ? placed([...path, null, key]) : undefined
            : key in Array.prototype ? listed.length === 1 ? placed([...path, listed[0]]) : undefined
            : fields.has(key) ? undefined : nearest(key, names);
        const having = rows.filter(row => row[key] !== undefined && row[key] !== null).length;
        return {read: source.name, field, is: held === null ? "null" : "missing",
            ...(lists.length ? {on: kind(lists[0])} : having ? {on: having + " of " + rows.length + " rows have it"} : {}),
            fields: Object.fromEntries(names.slice(0, 24).map(name => [name, kind(fields.get(name))])),
            ...(near === undefined ? {} : {nearest: near})};
    }
    function elsewhere(source, path, key) {
        const rows = standing(source, path);
        if (!rows.length || rows.some(row => key in row)) return;
        for (const start of [{at: path, held: rows}, {at: [], held: [source.value]}]) {
            let level = [start], left = 20000;
            while (level.length && left > 0) {
                const next = new Map();
                for (const {at, held} of level) {
                    const values = held.filter(row => !Array.isArray(row) && Object.hasOwn(row, key)).map(row => row[key]).filter(filled);
                    if (values.length) return {at: placed([...at, key]), value: at.includes(null) ? values : values[0]};
                    for (const row of held) for (const name of Object.keys(row)) {
                        if (!holds(row[name]) || --left < 0) continue;
                        const under = [...at, Array.isArray(row) ? null : name], place = JSON.stringify(under);
                        if (!next.has(place)) next.set(place, {at: under, held: []});
                        next.get(place).held.push(row[name]);
                    }
                }
                level = [...next.values()];
            }
        }
    }
    function fitted(value, room) {
        const size = JSON.stringify(value).length;
        if (size <= room) return {value};
        if (typeof value === "string") return {value: value.slice(0, room).toWellFormed(), shown: room, of: value.length};
        if (!Array.isArray(value)) return {keys: Object.keys(value).slice(0, 32), of: size};
        const kept = [];
        for (const item of value) {
            if (JSON.stringify([...kept, item]).length > room) break;
            kept.push(item);
        }
        if (!kept.length && typeof value[0] === "string") kept.push(value[0].slice(0, room).toWellFormed());
        return {value: kept, shown: kept.length, of: value.length};
    }
    function view(text, error) {
        if (!read.length || holds(error) && plain(error).stopped === true) return;
        const failed = typeof text !== "string", box = {returned: failed ? null : JSON.parse(text)}, more = [], found = [], told = new Set();
        let {room, completed} = whole(box, 4000, more);
        if (failed || blank) for (const {source, path, key} of failed ? missed.slice().reverse() : missed.slice()) {
            if (found.length === 3 || room < 40) break;
            const there = elsewhere(source, path, key), place = there && source.name + "\n" + there.at;
            if (!there || told.has(place)) continue;
            told.add(place);
            const shown = fitted(there.value, room);
            room -= JSON.stringify(shown).length;
            found.push({read: source.name, field: placed([...path, key]), at: there.at, ...shown});
        }
        return JSON.stringify({...(completed ? {returned: box.returned} : {}), ...(more.length ? {more: more.length > 8
            ? [...more.slice(0, 8), {others: more.length - 8}] : more} : {}), ...(found.length ? {found} : {}), holding: failed ? fault(plain(error)) : undefined});
    }
    function written(key, value) {
        if (!filled(value) && !followed.has(this) && !(holds(value) && followed.has(value))) blank = true;
        return typeof value === "string" ? value.toWellFormed() : value;
    }
    function invoke(kind, id, args) {
        const sent = JSON.stringify(args);
        const out = call("app_call", kind, id, sent);
        if (!out.ok) throw appError(id, out);
        const value = out.value;
        const name = kind === "action" ? id : kind === "read" && typeof args[0] === "string" ? "read " + args[0] : kind;
        const source = {name, value, spots: new Set()};
        if (settings.follows && holds(value)) read.push(source);
        const answered = settings.follows ? follow(value, source, []) : value;
        if (out.form && value !== null && typeof value === "object") {
            const form = out.form;
            const answer = out.form_value_in_result ? answered.result : answered;
            form.value = form.covers === null ? answer : answer[form.covers];
            Object.defineProperty(value, "form", {value: form});
            if (form.next !== null) {
                const action = out.more_action;
                const given = JSON.parse(sent);
                const options = given.length === 2 && given[0] !== null && typeof given[0] === "object" && !Array.isArray(given[0])
                    ? given[1] : {};
                const continuation = JSON.stringify([form.next, options]);
                Object.defineProperty(value, "more", {value: () => invoke("action", action, JSON.parse(continuation))});
            }
        }
        if (out.again && value !== null && typeof value === "object") {
            const held = Array.isArray(value.calls) ? value : value.result;
            for (const made of held && Array.isArray(held.calls) ? held.calls : []) {
                if (made === null || typeof made !== "object" || typeof made.action !== "string") continue;
                Object.defineProperty(made, "again", {value: changes => invoke("action", made.action, [Object.assign({}, made.args, changes)])});
            }
        }
        return answered;
    }
    function appError(id, out) {
        const e = new Error(out.detail);
        return Object.assign(e, {name: "AppError", reason: out.reason, code: out.failure_code || out.reason,
            action: id, stopped: out.stopped, scriptLine: out.line, callNumber: out.n, receipt: out.receipt,
            try_instead: out.try_instead, effects: out.effects === undefined ? "none" : out.effects, call: out.call || id},
            out.answer === undefined ? {} : {answer: out.answer});
    }
    function door(id, args = {}) {
        if (id.startsWith("files.") && args.root !== undefined) {
            const root = args.root === "app_data" ? dataRoot : args.root === "workspace" ? workspace : null;
            if (!root) throw new Error("File root must be app_data or workspace.");
            if (typeof args.path !== "string" || /^(\/|~)/.test(args.path) || args.path.split("/").includes(".."))
                throw new Error("File path must be relative to its root.");
            args = Object.assign({}, args, {path: root + "/" + args.path});
            delete args.root;
        }
        return invoke("action", id, [args]);
    }
    function primitive(id, args) {
        if (id.indexOf("files.") === 0 && !files.includes(id)) return door(id, args);
        return invoke("primitive", id, args === undefined ? [] : [args]);
    }
    const state = Object.freeze(Object.fromEntries(["get", "set", "delete", "list", "cas"]
        .map(operation => [operation, (...args) => invoke("state", operation, args)])));
    const methods = (prefix, verbs) => Object.freeze(Object.fromEntries(verbs.map(verb => [verb, args => primitive(prefix + "." + verb, args)])));
    const fetch = Object.freeze(Object.assign(args => primitive("fetch", args), {sse: methods("fetch.sse", ["open", "next", "close"])}));
    const host = settings.part ? {call: primitive, state, measurementSystem, locale,
        paths: Object.freeze({home, workspace}), fetch,
        app: Object.freeze({openURL: args => primitive("app.openURL", args)}),
        ax: Object.freeze({query: args => primitive("ax.query", args)})} : {state};
    const request = request => {
        request = plain(request);
        if (!request || typeof request !== "object" || Array.isArray(request))
          throw new TypeError("Use app({action:'desk.read',args:{handle:'desk.1'}}) or app.desk.read({handle:'desk.1'}).");
        var batch = null;
        function action(request) {
          if (typeof request.action !== "string" || !request.action.trim())
            throw new TypeError("An app action needs {action:'space.verb',args:{}}; batches use app({actions:[{action:'space.verb',args:{}}]}).");
          var options = {};
          optionKeys.forEach(function (key) {
            if (Object.prototype.hasOwnProperty.call(request, key)) options[key] = request[key];
            else if (batch && Object.prototype.hasOwnProperty.call(batch, key)) options[key] = batch[key];
          });
          if (request.preview === true || (batch && batch.preview === true)) options.preview = true;
          var others = Object.keys(request).filter(function (key) {
            return requestKeys.indexOf(key) < 0;
          });
          var args = request.args;
          if (args === undefined || args === null) {
            args = {};
            others.forEach(function (key) { args[key] = request[key]; });
          } else if (others.length) {
            throw new TypeError("app({action, args}) takes " + others.join(", ") + " inside args, or beside action when there is no args.");
          }
          return invoke("action", request.action, [args, options]);
        }
        function one(request) {
          request = plain(request);
          if (!request || typeof request !== "object" || Array.isArray(request))
            throw new TypeError("Each app actions entry is one call object: {action, args}, {page, item} or {find}.");
          if (request.action !== undefined) return action(request);
          if ("actions" in request) {
            if (batch) throw new TypeError("An app actions entry is one call; a batch does not hold another batch.");
            var extra = Reflect.ownKeys(request).filter(key => key !== "actions" && optionKeys.indexOf(key) < 0).map(String).sort();
            if (extra.length) throw appError("actions", {reason: "invalid_actions", stopped: false, line: call("source_line", null), try_instead: null,
              detail: "app batch does not take " + extra.join(", ") + " beside actions."});
            if (!Array.isArray(request.actions)) throw new TypeError("app actions must be an array.");
            batch = request;
            return request.actions.map(function (entry) { return one(entry); });
          }
          if (request.find !== undefined) return verbs.find(request.find);
          return request.item === undefined ? verbs.read(request.page) : verbs.read(request.page, request.item);
        }
        return one(request);
    };
    const verbs = Object.assign(Object.create(null), {
        call: (id, ...given) => invoke("action", id, given),
        read: (...given) => invoke("read", "", given),
        find: words => invoke("find", "", [words]),
        past: (action, n) => {
            const answer = invoke("action", settings.pastAction, [{action: String(action), limit: n === undefined ? 1 : n}]);
            const held = "calls" in answer ? answer : "result" in answer ? answer.result : null;
            const calls = holds(held) && "calls" in held && Array.isArray(held.calls) ? held.calls : [];
            if (n !== undefined || calls.length) return n === undefined ? calls[0] : calls;
            throw appError(settings.pastAction, {reason: "none_kept", stopped: false, effects: "none", line: call("source_line", null),
                detail: ("No landed call of " + String(action) + " is kept as a value. " + (holds(held) && "why" in held && held.why || "")).trim()});
        },
        log: (...parts) => call("script_log", parts.map(a => typeof a === "string" ? a : JSON.stringify(a)).join(" "))
    });
    if (settings.strict) Object.assign(verbs, {
        expect: (ok, what) => { invoke("expect", "", [!!ok, String(what)]); },
        expect_fail: (code, act) => {
          invoke("expect_fail", "", [String(code)]);
          var caught = null, promised = false;
          try { var back = act(); promised = !!back && typeof back.then === "function"; } catch (e) { caught = e; }
          invoke("expect_fail_end", "", [promised]);
          if (caught && (caught.name !== "AppError" || caught.reason !== code || caught.stopped)) throw caught;
          return caught;
        },
        decide: (question, data) => invoke("decide", "", [String(question), data === undefined ? null : data]),
        step: (label, guidance, options) => {
          invoke("step", "", [String(label), guidance === undefined ? "" : String(guidance), options === undefined ? null : options]);
        }
    });
    function member(kind, id, children) {
        if (kind === "primitive") return args => primitive(id, args);
        if (kind === "door") return args => door(id, args);
        if (kind === "primitives") {
            const members = id === "network" ? {websocket: methods("network.websocket", ["open", "send", "receive", "close"])} : {};
            return Object.freeze(new Proxy(members, {get: (_, k) => typeof k === "string" ? members[k] ?? children["+" + k] : undefined}));
        }
        if (kind === "host" || kind === "doors") {
            const value = kind === "host" ? host : Object.create(null);
            for (const key of children["*"]) Object.defineProperty(value, key, {enumerable: true, get: () => children["=" + key]});
            return Object.freeze(value);
        }
        const value = kind === "root" ? request : verbs[id] || (kind === "action" ? (...args) => invoke("action", id, args)
            : () => { throw new TypeError("app." + id + " is a namespace. Use app." + id + ".<verb>(args) or app({action:'" + id + ".<verb>',args:{}})."); });
        function seal() {
            if (!Object.isExtensible(value)) return;
            for (const key of children["*"]) Object.defineProperty(value, key, {enumerable: true, configurable: true, get: () => children["=" + key]});
            Object.freeze(value);
        }
        return new Proxy(value, {
            get(target, key) {
                if (typeof key !== "string") return Reflect.get(target, key);
                const known = children["=" + key];
                if (known !== undefined) return known;
                if (key in target || kind === "action") return Reflect.get(target, key);
                return children["+" + key];
            },
            has: (t, k) => k in t || typeof k === "string" && children["?" + k],
            ownKeys() { seal(); return Reflect.ownKeys(value); },
            getOwnPropertyDescriptor(_, key) { seal(); return Reflect.getOwnPropertyDescriptor(value, key); },
            isExtensible() { seal(); return false; },
            preventExtensions() { seal(); return true; },
            defineProperty(_, k, d) { seal(); return Reflect.defineProperty(value, k, d); },
            setPrototypeOf(_, proto) { seal(); return Reflect.setPrototypeOf(value, proto); },
            deleteProperty(_, k) { seal(); return Reflect.deleteProperty(value, k); },
            set() { return false; }
        });
    }
    Object.defineProperty(request, "name", {value: ""});
    Object.defineProperty(globalThis, "app", {enumerable: true, configurable: true, get: () => roots.app,
        set(value) { Object.defineProperty(globalThis, "app", {value, writable: true, configurable: true, enumerable: true}); }});
    if (settings.follows) {
        const opened = new Map();
        Object.defineProperty(globalThis, "reads", {writable: true, configurable: true, value: new Proxy(Object.freeze({}), {
            get(_, handle) {
                if (typeof handle !== "string" || !/^(o[0-9a-f]{6}-\d+|(receipt-[0-9a-f-]{36}\.)?[0-9a-f]{64})$/.test(handle)) return undefined;
                if (!opened.has(handle)) {
                    const kept = invoke("action", "result.page", [{result_handle: handle}]);
                    opened.set(handle, kept.value === undefined ? kept : kept.value);
                }
                return opened.get(handle);
            },
            ownKeys() { throw new TypeError("reads opens one earlier read by its name, as reads['o1a2b3c-4']; the receipts name them."); }
        })});
    }
    const b64 = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
    Object.defineProperty(globalThis, "atob", {configurable: true, writable: true, value: function (text) {
        const clean = String(text).replace(/[\t\n\f\r ]/g, "").replace(/=+$/, "");
        if (/[^A-Za-z0-9+/]/.test(clean) || clean.length % 4 === 1) throw new Error("atob: the text is not base64.");
        const out = [];
        for (let i = 0, bits = 0, held = 0; i < clean.length; i++) {
            held = held << 6 | b64.indexOf(clean[i]); bits += 6;
            if (bits >= 8) { bits -= 8; out.push(String.fromCharCode(held >> bits & 255)); }
        }
        return out.join("");
    }});
    Object.defineProperty(globalThis, "btoa", {configurable: true, writable: true, value: function (text) {
        const bytes = String(text), out = [];
        for (let i = 0; i < bytes.length; i += 3) {
            const a = bytes.charCodeAt(i), b = bytes.charCodeAt(i + 1), c = bytes.charCodeAt(i + 2);
            if (a > 255 || b > 255 || c > 255) throw new Error("btoa: the text has a character above 255.");
            out.push(b64[a >> 2], b64[(a & 3) << 4 | (b || 0) >> 4], i + 1 < bytes.length ? b64[(b & 15) << 2 | (c || 0) >> 6] : "=",
                i + 2 < bytes.length ? b64[c & 63] : "=");
        }
        return out.join("");
    }});
    if (settings.part) {
        Object.defineProperty(globalThis, "part", {value: Object.freeze({
          call: function (id, input) {
            if (typeof id !== "string" || !/^[a-z][a-z0-9_-]{1,63}$/.test(id))
              return {ok: false, error: {code: "bad_input", message: "part.call requires an exact part id."}};
            if (!input || typeof input !== "object" || Array.isArray(input))
              return {ok: false, error: {code: "bad_input", message: "part.call input is a JSON object."}};
            try { return primitive("part.call", {id: id, input: input}); }
            catch (error) { return {ok: false, error: {code: error.reason || "failed", message: error.message}}; }
          }
        }), writable: true, configurable: true});
        Object.defineProperty(globalThis, "screen", {value: Object.freeze({
          watch: function (args) { return primitive("screen.watch", args); },
          next: function (timeout) {
            var f = primitive("screen.next", timeout === undefined ? {} : {timeout: timeout});
            if (!f || f.captured) return null;
            if (f.timedOut) return Object.freeze(f);
            f.read = function (queries) { return primitive("frame.read", {watch: f.watch, seq: f.seq, queries: queries}); };
            return Object.freeze(f);
          }}), writable: true, configurable: true});
        function point(verb) { return function (x, y, toX, toY) {
          return primitive("hand." + verb, verb === "drag" ? {x: x, y: y, to_x: toX, to_y: toY} : {x: x, y: y}); }; }
        function keys(verb) { return function (keys, seconds) {
          return primitive("hand." + verb, seconds === undefined ? {keys: keys} : {keys: keys, seconds: seconds}); }; }
        Object.defineProperty(globalThis, "hand", {value: Object.freeze({click: point("click"),
          double_click: point("double_click"), right_click: point("right_click"), move: point("move"), drag: point("drag"),
          key: keys("key"), hold: keys("hold"), down: keys("down"), up: keys("up")})});
        globalThis.kit = (() => {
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
            return Object.freeze({row, graphemes, plain, bounded, clamp, scale, fmt, tone, fresh, type, space, draw,
                stat: composed("stat"), gauge: composed("gauge"), table: composed("table"), timeline: composed("timeline"), view: composed("view")});
        })();
        Object.defineProperty(globalThis, "verbs", {value: undefined, writable: true, configurable: true});
    }
    if (settings.turn) {
        function roundDigest(calls) {
          var text = JSON.stringify(calls.map(function (call) { return [call.name, call.input]; }), function (_, value) {
            if (!value || typeof value !== "object" || Array.isArray(value)) return value;
            return Object.fromEntries(Object.keys(value).sort().map(function (key) { return [key, value[key]]; }));
          });
          var hash = 2166136261;
          for (var i = 0; i < text.length; i++) hash = Math.imul(hash ^ text.charCodeAt(i), 16777619);
          return (hash >>> 0).toString(16);
        }
        Object.defineProperty(globalThis, "turn", {value: Object.freeze(["persona", "pins", "recall", "context", "body", "notebook"]
          .reduce(function (t, name) { t[name] = function () { return invoke("turn", name, []); }; return t; }, {}))});
        Object.defineProperty(globalThis, "run", {value: function (input) {
          if (input.chooseHour) return typeof chooseHour === "function" ? {care: chooseHour(input.chooseHour, input.notebook)} : {grown: false};
          if (input.weigh) return typeof weigh === "function" ? {worth: weigh(input.weigh.happening, input.weigh.felt)} : {grown: false};
          if (input.hear) return typeof hear === "function" ? {heard: hear(input.hear.happening, input.hear.felt)} : {grown: false};
          var held = input.state && input.state.nerves ? JSON.parse(JSON.stringify(input.state.nerves)) : {};
          var active = typeof nerves === "object" && nerves;
          var holds = held.holds, words = input.roundHold;
          var digest = (active || words) && input.event.type === "model" && input.event.calls.length
            ? roundDigest(input.event.calls) : null;
          var out = step(input.state, input.event);
          if (!out || !out.state || !Array.isArray(out.do)) return out && typeof out === "object" ? Object.assign({}, out, {roundHold: undefined}) : out;
          if (!active && !holds && !words) return Object.assign({}, out, {roundHold: undefined});
          var seen = held.seen || {}, say = held.say || [], set = {}, before = [];
          Object.keys(active || {}).forEach(function (name) {
            if (typeof nerves[name] !== "function") return;
            var felt;
            try {
              felt = JSON.parse(JSON.stringify(nerves[name](seen[name] === undefined ? null : seen[name], input.event) || {}));
            } catch (fault) {
              throw new Error("Your nerve " + name + " threw on a " + input.event.type + " event: " + String(fault && fault.message || fault).slice(0, 300));
            }
            if (felt.seen !== undefined) seen[name] = felt.seen;
            if (felt.notebook && typeof felt.notebook === "object") Object.assign(set, felt.notebook);
            if (typeof felt.note === "string" && felt.note) say.push(felt.note);
            if (typeof felt.before === "string" && felt.before.trim()) before.push(felt.before);
          });
          var todo = out.do.slice();
          if (digest && (!holds || !holds.includes(digest))) {
            if (words === undefined && before.length) words = before.join("\n\n");
            if (words) holds = (holds || []).concat(digest).slice(-32);
          }
          var call = todo.findIndex(function (effect) { return effect && effect.effect === "model.call"; });
          if (say.length && call >= 0) {
            todo[call] = Object.assign({}, todo[call], {note: (todo[call].note ? [todo[call].note] : []).concat(say).join("\n\n")});
            say = [];
          }
          if (Object.keys(set).length) todo.unshift({effect: "notebook", set: set});
          var nerveState = {seen: seen, say: say};
          if (holds) nerveState.holds = holds;
          return Object.assign({}, out, {state: Object.assign({}, out.state, {nerves: nerveState}), do: todo, roundHold: words || undefined}); }});
    }
    let update;
    if (settings.input !== undefined) {
        function freeze(v) {
            if (v && typeof v === "object") { Object.values(v).forEach(freeze); Object.freeze(v); }
            return v;
        }
        let current;
        update = json => { current = freeze(JSON.parse(json)); };
        update(settings.input);
        for (const key of ["input", "args"]) Object.defineProperty(globalThis, key, {get: () => current, enumerable: true});
    }
    return {member, update, view, written, names: Object.keys(verbs)};
})
