// Blueprint: | `part-kit.js` | Script call tracking, part controls, questions over reads and turn bindings |
(function install(roots, call, settings, faceKit) {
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
        const ways = new WeakMap();
        function question(facts, alternatives) {
            const least = [];
            for (const path of alternatives) {
                if (least.some(other => other.every(name => path.includes(name)))) continue;
                for (let i = least.length - 1; i >= 0; i--)
                    if (path.every(name => least[i].includes(name))) least.splice(i, 1);
                least.push(path);
            }
            const unknown = [...new Set(least.flat())].sort();
            const result = {answer: unknown.length ? "unknown" : least.length ? "yes" : "no", facts, unknown};
            ways.set(result, least);
            return result;
        }
        function combine(all, terms) {
            if (!terms.length || terms.some(term => !ways.has(term))) throw new Error("Use kit.fact in kit.all or kit.any.");
            const settled = terms.find(term => term.answer === (all ? "no" : "yes"));
            if (settled) return settled;
            const facts = Object.create(null);
            let result = question(facts, all ? [[]] : []);
            for (const term of terms) {
                for (const [name, fact] of Object.entries(term.facts)) {
                    if (facts[name] && facts[name].is !== fact.is) throw new Error("Give one test per read: " + name);
                    facts[name] = fact;
                }
                const a = ways.get(result), b = ways.get(term);
                result = question(facts, all ? a.flatMap(x => b.map(y => [...new Set([...x, ...y])])) : [...a, ...b]);
            }
            return result;
        }
        globalThis.kit = faceKit(locale, question, combine);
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
          if (input.chooseHour) {
            if (typeof chooseHour !== "function") return {grown: false};
            var care = chooseHour(input.chooseHour, input.notebook);
            if (care !== null && typeof care !== "string") throw new Error("chooseHour must return a care ID or null.");
            return {care: care};
          }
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
