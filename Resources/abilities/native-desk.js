/* NativeAgent ability
{
  "id": "native-desk", "kind": "ability", "version": 1,
  "reach": {"capabilities": [], "readPaths": [], "hosts": [], "apps": []},
  "face": {"projection":true},
  "record": {
    "description": "Draw the Desk from its packet: the selection, what I'm on now, what I made and the table, what is next, what is set aside, what is over by day, then timers, the night and my own upkeep.",
    "actions": [], "inputSchema": {"type": "object",
      "required": ["items","keys","deferPresets"]}
  }
}
*/
function face(input) {
    const keys = input.keys;
    const STATUS = {now:"Now",next:"Next",blocked:"Blocked",flag:"Needs attention",done:"Done",todo:"To do",watch:"Watching",canceled:"Cancelled"};
    const ACTIVITY = {working:"Working",queued:"Queued",watching:"Watching",deferred:"Deferred",blocked:"Blocked",
        stale:"Stale — activity unconfirmed",unknown:"Activity unknown",finished:"Finished",
        returned:"Work returned, not yet judged"};
    const terminal = item => item.status === "done" || item.status === "canceled";
    const trimmed = text => text === null ? "" : text.trim();
    // A row keeps only the fields it has; an empty action list stays, as the stem drew it.
    // "watch" is the status every item starts with, before anyone sets one. Only a watch is watching; anything else has no status to say yet.
    const said = (status, kind) => status === "watch" && kind !== "watch" ? null : STATUS[status];
    const {row, plain, bounded} = kit;
    const line = (text, limit) => bounded(plain(text), limit);
    const ones = ["zero","one","two","three","four","five","six","seven","eight","nine","ten","eleven","twelve","thirteen","fourteen",
        "fifteen","sixteen","seventeen","eighteen","nineteen"];
    const tens = ["","","twenty","thirty","forty","fifty","sixty","seventy","eighty","ninety"];
    function lower(n) {
        if (n < 20) return ones[n];
        if (n < 100) return n % 10 === 0 ? tens[Math.floor(n / 10)] : tens[Math.floor(n / 10)] + "-" + ones[n % 10];
        if (n < 1000) {
            const hundreds = Math.floor(n / 100), head = hundreds === 1 ? "a hundred" : ones[hundreds] + " hundred";
            return n % 100 === 0 ? head : head + " and " + lower(n % 100);
        }
        return String(n);
    }
    const spelled = n => n < 0 ? String(n) : lower(n);
    const byCodePoint = (a, b) => {
        const x = Array.from(a, c => c.codePointAt(0)), y = Array.from(b, c => c.codePointAt(0));
        for (let i = 0; i < Math.min(x.length, y.length); i++) if (x[i] !== y[i]) return x[i] - y[i];
        return x.length - y.length;
    };
    const descending = (a, b) => a === b ? 0 : (a > b ? -1 : 1);
    const ascending = (a, b) => a === b ? 0 : (a < b ? -1 : 1);
    const ACTION = {
        reply: item => item.requiresOwnerInput ? "Reply" : "Discuss",
        close: item => item.requiresOwnerInput ? "Already handled" : "Close",
        note: () => "Note", unpark: () => "Un-park", details: () => "Details"
    };
    const rank = a => a.id === "reply" ? {role: "primary"} : ["note", "unpark", "details"].includes(a.id) ? {aside: true} : {};
    // A step's column on its item's board, and the moves each column offers: a step not under way starts, an open one is done.
    const COLUMNS = [["now", "Now"], ["next", "Next"], ["waiting", "Waiting"], ["done", "Done"]];
    const MOVE = {start: "Start", close: "Done"};
    const MOVES = {now: ["close"], next: ["start", "close"], waiting: ["start", "close"], done: []};
    // A column is read at a glance and never passes a section's 256 rows: Done shows the latest few, the open columns their first 64.
    const COLUMN_ROWS = {now: 64, next: 64, waiting: 64, done: 8};
    // An item an open dependency holds, or a cycle of them, is waiting whatever status it was left in.
    function held(item) { return item.plan !== null && (item.plan.blockers.length > 0 || item.plan.cycle); }
    function column(step) {
        if (terminal(step)) return "done";
        if (step.requiresOwnerInput || step.status === "blocked" || step.status === "flag" || trimmed(step.waitingOn) || held(step)) {
            return "waiting";
        }
        if (step.activity === "working" || step.status === "now") return "now";
        return "next";
    }
    // Steps keep their plan's order: "3.2" before "3.10".
    const byAlias = (a, b) => {
        const x = a.split("."), y = b.split(".");
        for (let i = 0; i < Math.min(x.length, y.length); i++) {
            const m = Number(x[i]), n = Number(y[i]);
            const order = Number.isNaN(m) || Number.isNaN(n) ? byCodePoint(x[i], y[i]) : m - n;
            if (order) return order;
        }
        return x.length - y.length;
    };
    const keyActions = (id, label, rank) => ((keys[id] || {}).actions || []).map(a =>
        row({id: a.id, label: label(a.id), role: a.role, ...(rank ? rank(a) : {})}));
    const open = id => (keys[id] || {}).open;

    // A piece is something I made, laid on an item. A person reads its own title and what it is, and its row opens the piece itself:
    // in Make on the Mac, as its own page on the phone and at the agent's door.
    const PIECE_ACTION = {"copy-reference": "Copy reference"};
    const WHAT = {film: "a film", picture: "a picture", page: "a page", document: "a document", sheet: "a table", board: "a whiteboard", view: "a live view", file: "a file"};
    const pieceTitle = piece => piece.title === null ? "Something I made" : piece.title;
    const versionsLine = n => n === 1 ? "one version" : spelled(n) + " versions";
    function pieceLine(piece) {
        if (piece.state === "waiting") return "Waiting on Make.";
        if (piece.state === "missing") return "I can't find this in Make any more.";
        if (piece.state === "unavailable") return piece.reason;
        const what = WHAT[piece.what];
        return what[0].toUpperCase() + what.slice(1) + " · " + versionsLine(piece.versions);
    }
    // What a piece's drawing says in words, where no drawing can stand. A reader at the door gets its Make ref from the block itself.
    const counted = (n, one) => (n === 1 ? "one " + one : spelled(n) + " " + one + "s");
    function boardWords(piece) {
        if (piece.text === undefined || piece.textCut) return undefined;
        try {
            const said = JSON.parse(piece.text).elements.map(element => element.text).filter(text => typeof text === "string" && text.trim() !== "");
            return utf8Fit(said.join("\n"), 4096).text;
        } catch { return undefined; }
    }
    function pieceWords(piece) {
        const t = piece.what === "sheet" ? piece.table : undefined;
        const size = t === undefined ? "" : ", " + counted(t.rows, "row") + " by " + counted(t.columns, "column");
        const own = piece.what === "board" ? boardWords(piece) : t === undefined ? undefined : utf8Fit(t.first, 4096).text;
        return pieceTitle(piece) + ", " + WHAT[piece.what] + " I made" + size + ", " + versionsLine(piece.versions) + "."
            + (own ? "\n" + own : piece.reason ? " " + piece.reason : "");
    }
    const PIECE_RANK = {"copy-reference": {aside: true}};
    function lostLine(pieces) {
        const missing = pieces.filter(piece => piece.state === "missing").length, unread = pieces.filter(piece => piece.state === "unavailable").length;
        return [missing ? spelled(missing) + " I can't find in Make any more" : null, unread ? spelled(unread) + " I couldn't read" : null]
            .filter(part => part !== null).join(", ");
    }
    const pieceTone = piece => piece.state === "missing" || piece.state === "unavailable" ? "attention" : null;
    const thingsLine = n => (n === 1 ? "one thing" : spelled(n) + " things") + " on the table";
    // A page's inline words are at most 16 KiB of UTF-8; a cut falls between characters.
    function utf8Fit(text, limit) {
        let used = 0, end = 0;
        for (const c of text) {
            const point = c.codePointAt(0), size = point < 0x80 ? 1 : point < 0x800 ? 2 : point < 0x10000 ? 3 : 4;
            if (used + size > limit) return {text: text.slice(0, end), cut: true, used};
            used += size; end += c.length;
        }
        return {text, cut: false, used};
    }

    const items = input.items.slice().sort((a, b) =>
        descending(a.updatedAt, b.updatedAt) || descending(a.openedAt, b.openedAt) || ascending(a.handle, b.handle));
    const sections = [];

    function append(map, key, value) {
        if (!map.has(key)) map.set(key, []);
        map.get(key).push(value);
    }
    const byHandle = new Map(), children = new Map();
    for (const item of input.items) {
        if (!byHandle.has(item.handle)) byHandle.set(item.handle, item);
        if (item.parent !== null) append(children, item.parent, item);
    }

    const selected = input.selected;
    if (selected !== null && selected.kind === "execution" && selected.found) {
        const s = selected, answer = s.answer;
        const rows = [row({id: "execution-detail:" + s.id, title: line(s.asked, 600), detail: s.progress, value: s.state, at: s.at})];
        if (s.asking !== null) rows.push(row({id: "work-asking", title: "Asking: " + s.asking, tone: "attention", open: open("work-asking")}));
        if (s.value !== null) rows.push({id: "work-value", title: "Its answer: " + s.value});
        if (s.valueNote !== null) rows.push({id: "work-value-note", title: s.valueNote});
        s.uncertain.forEach((words, i) => rows.push({id: "work-uncertain:" + i, title: words, tone: "attention"}));
        if (s.checkOutput !== null && s.checkOutput !== "") rows.push({id: "work-check", title: "What its check said", detail: s.checkOutput});
        if (s.detail !== null) rows.push({id: "work-detail", title: s.detail});
        if (s.helperSince !== null) rows.push({id: "work-helper", title: s.helperSince});
        if (s.leftCount > 0) rows.push({id: "work-left", title: "Files it left in its folder", detail: s.left.slice(0, 20).join("\n"), value: String(s.leftCount)});
        for (const act of s.acts) {
            const id = "work-act:" + act.id;
            if (keys[id]) rows.push({id, title: act.means, actions: keyActions(id, () => act.label)});
        }
        sections.push({id: "selected-execution", title: s.title, style: "values", rows});
        if (answer !== null) {
            const read = input.read === undefined ? null : (input.read.result || input.read).report;
            const whole = read ? read.text + (read.truncated && read.detail ? "\n\n" + read.detail : "") : answer.text;
            sections.push({id: answer.key, title: answer.partial ? "What it had given, not a finished answer" : "What it answered",
                block: {kind: "document", key: answer.key, format: "markdown", copy: true, revision: answer.revision, ...(whole === null ? {} : {text: whole})}});
        }
    } else if (selected !== null && selected.kind === "execution") {
        sections.push({id: "selected-unavailable", title: "Work details", style: "values", rows: [{id: "selected-missing",
            title: selected.unavailable === null ? "This execution is not in the current reading. Refresh the Desk to read it again."
                : selected.unavailable, tone: "attention"}]});
    } else if (selected !== null && !selected.found) {
        sections.push({id: "selected-unavailable", title: "Item details", style: "values", rows: [{id: "selected-missing",
            title: selected.unavailable === null ? "This item is not in the current reading. Refresh the Desk to read it again."
                : selected.unavailable, tone: "attention"}]});
    } else if (selected !== null) {
        const s = selected, rows = [row({id: "item-detail:" + s.handle, title: s.title, value: said(s.status, s.itemKind),
            detail: [s.alias, s.itemKind, s.project,
                // "owner" is what every item is recorded as unless it is my own pursuit, so it says nothing about who added it.
                s.origin === "owner" ? null : "added by " + s.origin].filter(part => part !== null && part !== "").join(" · "), at: s.updatedAt})];
        if (s.summary !== null && s.summary !== "") rows.push({id: "summary", title: s.summary});
        if (s.chosen) rows.push({id: "chosen", title: s.chosen, open: open("chosen")});
        if (open("work-conversation")) rows.push({id: "work-conversation", title: "Open its conversation", open: open("work-conversation")});
        if (s.assignee !== null) rows.push({id: "assignee", title: "Assigned to", value: s.assignee});
        if (s.progress !== null) rows.push(row({id: "progress", title: "Progress", detail: s.progress.note,
            value: s.progress.done + " of " + s.progress.total}));
        if (s.blockedReason !== null && s.blockedReason !== "") rows.push({id: "blocked-reason", title: "Blocked: " + s.blockedReason, tone: "attention"});
        if (s.waitIssue) rows.push({id: "waiting-on", title: s.waitIssue, detail: s.waitingOn || s.assignee});
        else if (s.waitingOn !== null && s.waitingOn !== "") rows.push({id: "waiting-on", title: "Waiting on " + s.waitingOn, tone: "attention"});
        if (s.plan !== null) {
            if (s.plan.total > 0) rows.push({id: "rollup", title: "Steps closed", value: s.plan.done + "/" + s.plan.total});
            for (const b of s.plan.blockers) rows.push(row({id: "blocker:" + b.handle, title: "Waiting on " + (b.alias === null ? b.handle : b.alias),
                detail: b.title, tone: "attention", open: open("blocker:" + b.handle)}));
            if (s.plan.cycle) rows.push({id: "cycle", title: "These items block each other.", tone: "attention"});
            if (s.plan.deferred) rows.push(row({id: "deferred", title: "Deferred until", at: s.deferAt}));
            if (s.nextUp) rows.push({id: "next-up", title: "This is next up."});
        }
        const p = s.pursuit;
        if (p !== null && p.state === "unavailable") {
            rows.push({id: "pursuit-unavailable", title: "Project details unavailable",
                detail: "The saved project details need to be repaired before you can act on them.", tone: "attention"});
        } else if (p !== null) {
            rows.push({id: "pursuit-why", title: p.why});
            if (p.lastWorkedAt !== null) rows.push({id: "pursuit-last", title: "Last worked", at: p.lastWorkedAt});
        }
        if (s.aim) {
            rows.push({id: "aim-met", title: "Done when: " + s.aim.met});
            if (s.aim.against) rows.push({id: "aim-against", title: "Compared against: " + s.aim.against});
            if (s.aim.unless) rows.push({id: "aim-unless", title: "Let go when: " + s.aim.unless});
        }
        s.notes.forEach((note, i) => rows.push(row({id: "note:" + i, title: note.text, at: note.at,
            detail: note.author === null ? null : "By " + note.author})));
        const pieces = new Map(s.pieces.map(piece => [piece.id, piece]));
        for (const ref of s.refs.slice().sort((a, b) => a.priority - b.priority)) {
            const id = "ref:" + ref.id, piece = pieces.get(ref.id);
            rows.push(piece ? row({id, title: pieceTitle(piece), detail: pieceLine(piece), at: piece.newestAt, tone: pieceTone(piece),
                    open: open(id), actions: keyActions(id, a => PIECE_ACTION[a], a => PIECE_RANK[a.id] || {})})
                : open(id) ? {id, title: ref.label, open: open(id)}
                : {id, title: ref.label, detail: ref.text, actions: [{id: "copy-reference", label: "Copy reference", aside: true}]});
        }
        const work = "item-action:work", acts = [];
        for (const a of (keys[work] && keys[work].actions) || []) {
            const id = "item-action:" + a.id, words = ACTION[a.id] ? ACTION[a.id](s) : a.id;
            if (keys[id]) acts.push({id, title: words, actions: keyActions(id, () => words, a.id === "reply" ? () => ({role: "primary"}) : null)});
        }
        // The user's Veto rides this row; the stem draws its action.
        if (s.vetoable) rows.push({id: "item-action:veto", title: "Veto"});
        const DEFER = {tomorrow: "Defer to tomorrow", nextWeek: "Defer a week"};
        for (const preset of input.deferPresets) {
            const id = "item-action:defer:" + preset.id, words = DEFER[preset.id] || "Defer";
            if (keys[id]) acts.push({id, title: words, actions: keyActions(id, () => words)});
        }
        sections.push({id: "selected-item", style: "values", rows});
        if (acts.length) sections.push({id: "item-actions", style: "flow", rows: acts});
        // An item with steps under it is a board: one column per state its steps are in, side by side; the agent reads each column as a
        // section of steps, each with its handle and the moves its column offers.
        const steps = (children.get(s.handle) || []).slice().sort((a, b) => byAlias(a.alias, b.alias));
        for (const [id, title] of COLUMNS) {
            const members = steps.filter(step => column(step) === id);
            // Done shows what closed most recently; every column shows its own count at once and folds the rest under one row.
            const shown = id === "done" ? members.slice().sort((a, b) => descending(a.updatedAt, b.updatedAt) || ascending(a.handle, b.handle))
                : members;
            const cards = shown.slice(0, 255).map(step => row({id: "step:" + step.handle,
                title: line(step.title, 110) || step.handle, detail: itemDetail(step), value: step.alias, tone: tone(step),
                open: open("step:" + step.handle), actions: keyActions("step:" + step.handle, a => MOVE[a])
                    .filter(move => MOVES[id].includes(move.id))}));
            const rest = cards.splice(COLUMN_ROWS[id]);
            if (rest.length) cards.push({id: "steps-more:" + id, title: id === "done" ? "Earlier" : "The rest", value: String(rest.length), rows: rest});
            if (cards.length) sections.push({id: "steps:" + id, title, style: "list", rows: cards, beside: "steps"});
        }
        const addStep = Object.keys(keys).find(key => key.startsWith("add-step:"));
        if (addStep && (steps.length || ["plan", "project"].includes(s.itemKind))) {
            sections.push({id: "add-step", title: "Add a step", block: {kind: "form", key: addStep,
                fields: [{id: "title", label: "Step", kind: "line", required: true, placeholder: "What comes next"}],
                submit: [{id: "add", label: "Add"}]}});
        }
        // Each piece the item holds, drawn to be looked at in the order it was laid, newest version of each. Mockups, pages and pictures
        // stand side by side as one canvas; a table, a whiteboard and a document's own words keep the full width under them.
        // A face holds 64 sections, so an item draws its first 24 pieces; its rows above list and open every one.
        const ready = s.pieces.filter(piece => piece.state === "ready"), laid = ready.slice(0, 24);
        const wide = piece => piece.what === "document" || piece.what === "sheet" || piece.what === "board";
        for (const piece of laid.filter(piece => !wide(piece))) {
            const key = "piece:" + piece.id;
            sections.push({id: key, title: pieceTitle(piece), beside: "pieces", block: {kind: "leaf", key, leaf: piece.leaf, ref: piece.ref,
                revision: piece.version, alt: pieceWords(piece)}});
        }
        for (const piece of laid.filter(wide)) {
            const key = "piece:" + piece.id, title = pieceTitle(piece);
            if (piece.what === "sheet" || piece.what === "board") {
                sections.push({id: key, title, block: {kind: "leaf", key, leaf: piece.leaf, ref: piece.ref, revision: piece.version,
                    alt: pieceWords(piece)}});
            } else if (piece.text === undefined) {
                sections.push({id: key, title, style: "note", rows: [{id: "piece-words:" + piece.id, title: piece.reason, tone: "attention"}],
                    footer: "It is whole in Make."});
            } else {
                const words = utf8Fit(piece.text, 16 * 1024);
                sections.push({id: key, title, block: {kind: "document", key, text: words.text, format: piece.format, copy: true},
                    // Under a document a person reads only what is true for them; the agent has the Make ref on the piece's row and its
                    // own make.read and make.add.
                    footer: piece.textCut || words.cut ? "This is its beginning. The whole thing opens in Make." : undefined});
            }
        }
    }

    // What the Desk has open, for the ask bar and the agent's page read. A title is one line there, so its line breaks become spaces.
    const opened = selected === null || !selected.found ? null : selected.kind === "execution"
        ? {link: "page:desk/execution:" + selected.id, title: selected.title.replace(/\s+/g, " ").trim()}
        : {link: "page:desk/" + selected.handle, title: (selected.title + " · desk." + selected.alias).replace(/\s+/g, " ").trim()};
    const sectionLimit = 64;
    function addSlice(t) {
        if (t.slice && sections.length < sectionLimit) sections.splice(1, 0, {id: "selected-table-slice", title: "This item on the table",
            block: {kind: "leaf", key: "selected-table-slice", leaf: "table_slice", ref: t.ref, ids: t.slice.ids, alt: t.slice.reading}});
    }
    if (input.detail) {
        sections.length = Math.min(sections.length, sectionLimit);
        addSlice(input.table);
        return row({title: "Desk", opened, sections});
    }

    const gone = input.unavailable, families = new Set();
    if (gone.jobs === null) {
        const working = item => !item.requiresOwnerInput && item.activity === "working";
        for (const item of input.items) {
            const parent = trimmed(item.laneOf), owner = byHandle.get(parent);
            if (parent && parent !== item.handle && owner && (working(item) || working(owner))) families.add(parent);
        }
    }
    const isProject = item => gone.desk === null && !terminal(item) && item.parent === null && ["project", "plan"].includes(item.kind)
        && ["now", "next", "todo"].includes(item.status) && !item.requiresOwnerInput
        && (item.waitingOn === null || item.waitingOn === "")
        && !families.has(item.handle);
    function projectLine(item) {
        if (item.waitIssue) return item.waitIssue;
        const blockers = item.plan === null ? [] : item.plan.blockers;
        const named = blockers.map(h => byHandle.get(h)).filter(Boolean).map(i => i.title);
        if (named.length) {
            const more = named.length - 1;
            return "Held by " + line(named[0], 70) + (more > 0 ? " and " + spelled(more) + " more." : ".");
        }
        if (blockers.length) return stuckReason(item);
        const kids = children.get(item.handle) || [];
        for (const status of ["now", "next", "todo"]) {
            const next = kids.find(kid => kid.status === status && (kid.plan === null || kid.plan.ready));
            if (next) return "Next: " + line(next.title, 80) + ".";
        }
        if (trimmed(item.summary)) return line(item.summary, 96);
        return "No next step written down yet.";
    }
    function stuckReason(item) {
        if (trimmed(item.blockedReason)) return line(item.blockedReason, 96);
        if (trimmed(item.waitingOn)) return "Waiting on " + line(item.waitingOn, 60) + ".";
        // What still holds it, as sequencing judged it: a Desk item by its number, anything else by its own id.
        const holding = item.plan === null ? [] : item.plan.blockers.map(h => {
            const on = byHandle.get(h);
            return on ? "desk." + on.alias : h.replace(/^exp:/, "");
        });
        if (holding.length) return "Waiting on " + holding.join(", ") + ".";
        if (item.plan !== null && item.plan.cycle) return "These items block each other.";
        if (trimmed(item.lastNote)) return "Last note: " + line(item.lastNote, 96);
        return item.status === "blocked" ? "No reason written down." : "Blocked, with no reason written down.";
    }
    function itemDetail(item) {
        if (item.waitIssue) return item.waitIssue;
        if (item.status === "blocked" || held(item)) return stuckReason(item);
        if (trimmed(item.summary)) return line(item.summary, 96);
        if (item.status === "flag") return "Flagged for a second look.";
        return null;
    }
    function group(item) {
        if (terminal(item)) return "over";
        if (item.requiresOwnerInput || item.status === "blocked" || item.status === "flag" || held(item)) return "waiting";
        if (item.deferred || (isProject(item) && item.parked)) return "parked";
        if (item.activity === "working" || item.status === "now") return "now";
        if (item.kind === "watch") return "watching";
        return "queued";
    }
    function tone(item) {
        if (item.requiresOwnerInput || item.status === "flag") return "attention";
        return {working: "live", blocked: "attention", stale: "attention", finished: "done", queued: "plain", returned: "plain"}[item.activity] || "quiet";
    }
    function itemRow(item) {
        const shownActivity = item.status === "blocked" ? "blocked" : item.status === "watch" && item.kind === "watch" ? "watching"
            : terminal(item) ? "finished" : null;
        const activityNote = item.activity === shownActivity || (item.activity === "queued" && held(item)) ? null : ACTIVITY[item.activity];
        const detail = [item.alias, item.project, isProject(item) ? projectLine(item) : itemDetail(item), activityNote];
        if (item.plan !== null && item.plan.total > 0) detail.push(item.plan.done + " of " + item.plan.total + " closed");
        if (item.pieces.length) detail.push(thingsLine(item.pieces.length), lostLine(item.pieces));
        const meter = item.plan !== null && item.plan.total > 0 ? {value: item.plan.done, max: item.plan.total} : null;
        return row({id: item.handle, title: line(item.title, 110) || item.handle, detail: detail.filter(part => part !== null && part !== "").join(" · "),
            value: said(item.status, item.kind) ?? (meter ? "" : null),
            at: item.updatedAt, tone: tone(item), open: open(item.handle), actions: keyActions(item.handle, a => ACTION[a](item), rank), meter});
    }
    // My own upkeep stands apart from the work, at the end. An upkeep item the page marks for attention, or that is blocked, is work again
    // and stands with it.
    const gathered = item => item.upkeep && tone(item) !== "attention" && item.status !== "blocked";
    const dayName = new Intl.DateTimeFormat(host.locale, {weekday: "long", month: "long", day: "numeric", timeZone: "UTC"});
    const datedName = new Intl.DateTimeFormat(host.locale, {weekday: "long", month: "long", day: "numeric", year: "numeric", timeZone: "UTC"});
    const utcDay = stamp => { const [y, m, d] = stamp.split("-").map(Number); return Date.UTC(y, m - 1, d); };
    function dayTitle(day) {
        if (day === null) return "Closing day not recorded";
        if (day === input.day) return "Today";
        if (utcDay(input.day) - utcDay(day) === 86400000) return "Yesterday";
        return (day.slice(0, 4) === input.day.slice(0, 4) ? dayName : datedName).format(new Date(utcDay(day)));
    }
    // What is over reads by the day it ended, newest day first, whatever kind it was; a day says what on it did not end well.
    const itemEnd = item => ({day: item.closedDay, at: item.updatedAt, row: itemRow(item)});
    const ENDED = {failed: "failed", stopped: "stopped", unknown: "with no known outcome"};
    function endedLine(ends) {
        const words = Object.keys(ENDED).map(ending => [ends.filter(end => end.ending === ending).length, ENDED[ending]])
            .filter(([n]) => n > 0).map(([n, what]) => spelled(n) + " " + what).join(", ");
        return words ? words[0].toUpperCase() + words.slice(1) + "." : null;
    }
    function byDay(prefix, ends) {
        const days = new Map();
        for (const end of ends) append(days, end.day, end);
        return [...days.keys()].sort((a, b) => a === b ? 0 : a === null ? 1 : b === null ? -1 : descending(a, b)).map(day => {
            const list = days.get(day).sort((a, b) => descending(a.at, b.at) || ascending(a.row.id, b.row.id));
            return row({id: prefix + "day:" + (day === null ? "unrecorded" : day), title: dayTitle(day), detail: endedLine(list),
                value: String(list.length), rows: list.map(end => end.row)});
        });
    }
    const above = new Set(input.waiting.matters.flatMap(matter => matter.records));
    const board = {}, marks = [], closed = [];
    const titles = {now: "Now", waiting: "Waiting", queued: "Next", watching: "Watching", parked: "Parked"};
    for (const item of items) {
        if (gathered(item)) { marks.push(item); continue; }
        if (above.has(item.handle)) continue;
        const id = group(item);
        if (id === "over") { closed.push(itemEnd(item)); continue; }
        const parent = byHandle.get(item.parent);
        if (id === "queued" && parent && !terminal(parent)) continue;
        if (!board[id]) board[id] = {id, title: titles[id], style: "list", rows: []};
        board[id].rows.push(itemRow(item));
    }

    const jobRow = job => ({id: job.id, title: job.title, detail: job.summary, value: job.state, at: job.at,
        tone: job.terminal ? (job.ending === "failed" ? "failed" : job.ending === "done" ? "done" : "quiet") : job.needsYou ? "attention" : "plain",
        actions: keyActions(job.id, () => "Read details")});
    const jobs = input.jobs.slice().sort((a, b) => descending(a.at, b.at) || ascending(a.id, b.id));
    const lines = jobs.filter(job => !job.terminal).map(jobRow);
    const offBoard = input.overview === null ? [] : input.overview.recentlyDone.rows.filter(r => r.kind === "desk" && !byHandle.has(r.ref));
    const over = byDay("", closed
        .concat(jobs.filter(job => job.terminal).map(job => ({day: job.day, at: job.at, ending: job.ending, row: jobRow(job)})))
        .concat(offBoard.map(r => ({day: r.day, at: r.at, row: row({id: r.id, title: r.title, detail: r.summary, value: r.state, at: r.at,
            tone: "done", open: open(r.id)})}))));

    // The tools stay within reach at the top, under what asks the user, which the stem draws. Then what I'm on now, what I made, what is
    // next, what is set aside, what I couldn't read and what is over; the timers, the night and my own upkeep are the page's quiet end.
    sections.push({id: "desk-tools", style: "flow", tools: true, rows: [["new-task", "New task"], ["find-item", "Find item"], ["research", "Look something up"],
        ["made", "What I made"], ["refresh", "Refresh"]].map(([id, label]) =>
        ({id: "desk:" + id, title: label, actions: keyActions("desk:" + id, () => label, id === "new-task" ? () => ({role: "primary"})
            : id === "made" ? () => ({aside: true}) : null)}))});
    if (board.now) sections.push(board.now);
    if (lines.length) sections.push({id: "lines", title: "Working in the background", style: "timeline", rows: lines});
    const laidOn = new Map();
    for (const {item, piece} of items.filter(item => !terminal(item)).flatMap(item => item.pieces.map(piece => ({item, piece})))
        .filter(({piece}) => piece.state === "ready")
        .sort((a, b) => descending(a.piece.newestAt || "", b.piece.newestAt || "") || ascending(a.piece.id, b.piece.id))) {
        const on = laidOn.get(piece.ref) || {piece, places: new Set()};
        on.places.add(line(item.title, 80) + " (page:desk/" + item.handle + ")");
        laidOn.set(piece.ref, on);
    }
    const laid = [...laidOn.values()].map(({piece, places}) => "- " + pieceTitle(piece) + " · " + pieceLine(piece) + " · " + piece.ref
        + " · on " + [...places].join(" and on "));
    let remaining = 8000;
    const cut = laid.findIndex(entry => {
        const fit = utf8Fit(entry, remaining);
        remaining -= fit.used + 1;
        return fit.cut;
    });
    const told = cut < 0 ? laid : laid.slice(0, cut);
    if (input.made || laid.length) sections.push({id: "made", title: "What I made", block: {kind: "leaf", key: "made", leaf: "made", ref: "make",
        alt: "The newest things I made." + (told.length ? " On live items:\n" + told.join("\n") : "")
            + (told.length < laid.length ? "\nNot listed here: " + (laid.length - told.length) + " more on live items. Each item lists every piece on it." : "")
            + "\npage:make lists them all; pane.show " + JSON.stringify({view: "make", ref: "<ref>"}) + " opens one."}});
    const tablePosition = sections.length;
    for (const later of [board.queued, board.waiting, board.watching, board.parked]) if (later) sections.push(later);
    if (!items.length && input.boardRead && gone.desk === null) {
        sections.push({id: "empty-board", style: "note", rows: [{id: "empty", title: "No items on the board."}]});
    }
    const afterLivePosition = sections.length;
    const gaps = [gone.desk, gone.jobs, gone.reminders, gone.helpers, gone.liveUpdates, gone.schedule, gone.contacts]
        .filter(gap => gap !== null).concat(gone.overview);
    if (input.activity.state === "unavailable") gaps.push("Live activity: " + input.activity.reason);
    if (!input.loaded) gaps.push("I haven't read the Desk yet.");
    if (!input.scheduleRead) gaps.push("I haven't read the schedule yet.");
    if (gaps.length) sections.push({id: "source-gaps", title: "What I couldn't read", style: "note",
        rows: [...new Set(gaps)].sort(byCodePoint).map((title, i) => ({id: "source-gap:" + i, title, tone: "attention"}))});
    // A section holds at most 256 rows, nested ones counted: history past that goes on in further folded sections, and a single
    // row that holds more than fit is drawn as several.
    const weight = entry => 1 + (entry.rows || []).reduce((sum, child) => sum + weight(child), 0);
    function packed(rows, limit) {
        const groups = [];
        let current = [], used = 0;
        for (const entry of rows.flatMap(entry => fitted(entry, limit))) {
            const size = weight(entry);
            if (current.length && used + size > limit) { groups.push(current); current = []; used = 0; }
            current.push(entry); used += size;
        }
        if (current.length) groups.push(current);
        return groups;
    }
    function fitted(entry, limit) {
        if (weight(entry) <= limit || !entry.rows) return [entry];
        return packed(entry.rows, limit - 1).map((rows, index) => ({...entry, id: index ? entry.id + "-" + index : entry.id, rows}));
    }
    packed(over, 256).forEach((rows, index) => sections.push({id: index ? "history-" + index : "history",
        title: index ? "What's over, older" : "What's over", style: "list", rows, folded: true}));

    function scheduleLine(timer) {
        if (timer.once !== null) return timer.enabled ? timer.once : timer.once + " Paused.";
        if (!timer.enabled) return "Paused.";
        const seconds = timer.intervalSeconds;
        if (seconds === null || seconds <= 0) return "On its own schedule.";
        if (seconds % 86400 === 0) { const days = seconds / 86400; return days === 1 ? "Once a day." : "Every " + spelled(days) + " days."; }
        if (seconds % 3600 === 0) { const hours = seconds / 3600; return hours === 1 ? "Every hour." : "Every " + spelled(hours) + " hours."; }
        const minutes = Math.max(1, Math.floor(seconds / 60));
        return minutes === 1 ? "Every minute." : "Every " + spelled(minutes) + " minutes.";
    }
    const timers = input.timedHelpers.map(bot => row({id: "timer-bot:" + bot.id, title: bot.name, detail: bot.line, at: bot.at,
        open: open("timer-bot:" + bot.id)}))
        .concat(input.missedHelpers.map(bot => row({id: "missed-bot:" + bot.id, title: bot.name, detail: bot.line, at: bot.at,
            tone: "attention", open: open("missed-bot:" + bot.id)})))
        .concat(input.timers.map(timer => row({id: "timer-job:" + timer.id, title: timer.name, detail: scheduleLine(timer), at: timer.at,
            tone: timer.enabled ? "plain" : "quiet"})));
    if (!timers.length && gone.helpers === null && input.scheduleCurrent) timers.push({id: "no-timers", title: "Nothing on a timer."});
    sections.push({id: "schedule", title: "On a timer", style: "list", rows: timers});
    if (input.night) {
        const dream=input.night.dream;
        const dreamPart=dream.state === "off" ? "Dreams are off."
            : dream.state === "unavailable" ? "Dream setting unavailable: "+dream.reason : undefined;
        sections.push({id: "night", title: "The night", style: "list", rows: [row({id: "night-reading",
            title: input.night.reason, detail: dreamPart,
            at: Number.isFinite(input.night.at) ? new Date(input.night.at * 1000).toISOString() : undefined,
            tone: input.night.state === "unavailable" || dream.state === "unavailable" ? "attention" : "quiet"})]});
    }

    if (input.activity.state === "rows") {
        const stale = input.activity.stale;
        sections.push({id: "live-reading", title: "Live activity", style: "timeline", rows: [row({id: "live-reading",
            title: stale ? "This may be out of date." : "Last read", at: input.generatedAt, tone: stale ? "attention" : "quiet"})]});
    }

    // My own upkeep, apart and folded: what is open, then what closed on earlier days, by day. Its one line counts what is open and names
    // what I am on.
    if (marks.length) {
        const live = marks.filter(item => !terminal(item)), current = live.find(item => group(item) === "now");
        const footer = live.length ? spelled(live.length)[0].toUpperCase() + spelled(live.length).slice(1) + " open"
            + (current ? "; I'm working on " + line(current.title, 60) + "." : ".") : "Nothing open.";
        packed(live.map(itemRow).concat(byDay("marks:", marks.filter(terminal).map(itemEnd))), 256).forEach((rows, index) => sections.push({
            id: index ? "my-marks-" + index : "my-marks", title: index ? "My own upkeep, older" : "My own upkeep",
            ...(index ? {} : {footer}), style: "list", rows, folded: true}));
    }
    sections.length = Math.min(sections.length, input.table ? sectionLimit - 1 : sectionLimit);
    if (input.table) {
        const t = input.table, key = "piece:" + t.ref;
        const layTable = (section, at = tablePosition) => sections.splice(at, 0, section);
        if (t.reason) layTable({id: key, title: "The table", style: "note", rows: [{id: key, title: t.reason, tone: "attention"}]});
        else {
            const tools = sections.find(section => section.tools);
            if (tools) tools.rows.push({id: key, title: "Pop out the table", actions: keyActions(key, () => "Pop out the table")});
            const live = input.items.filter(item => !terminal(item)), seen = new Set();
            const choices = live.map(item => ({id: "item:" + item.handle, label: line(item.title, 110) || item.handle,
                detail: "desk." + item.alias, item: item.handle}))
                .concat(live.flatMap(item => item.pieces).filter(piece => {
                    if (piece.state !== "ready" || seen.has(piece.ref)) return false;
                    seen.add(piece.ref); return true;
                }).map(piece => ({id: "piece:" + piece.ref, label: piece.title || "Untitled piece", detail: WHAT[piece.what], piece: "make:" + piece.ref})))
                .slice(0, 200);
            const empty = t.elements.length === 0;
            layTable({id: key, title: "The table", ...(empty ? {folded: true} : {}),
                block: {kind: "leaf", key, leaf: "board", ref: t.ref, revision: t.version,
                cards: Object.fromEntries(t.card_pairs), choices,
                alt: t.reading}},
                empty ? afterLivePosition : tablePosition);
        }
        addSlice(t);
    }
    return row({title: "Desk", line: input.headline, opened, sections});
}
