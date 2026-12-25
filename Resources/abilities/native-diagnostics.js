/* NativeAgent ability
{
  "id":"native-diagnostics", "kind":"ability", "version":1,
  "reach":{"capabilities":[],"readPaths":[],"hosts":[],"apps":[]},
  "face":{"projection":true},
  "record":{
    "description":"My Diagnostics page: what needs attention first and every other check folded beneath, from Doctor's measured verdicts, and my words for Desk and Activity checks, Doctor asks, storage and speech cards.",
    "actions":[], "inputSchema":{"type":"object","readOnly":true,"properties":{},"additionalProperties":true}
  }
}
*/
function labels(group) {
    return group.aliases.slice(0, 5).map(alias => "#" + alias).join(", ") +
        (group.count > 5 ? " and " + (group.count - 5) + " more" : "");
}
function count(n, one, many = one + "s") {
    return n + " " + (n === 1 ? one : many);
}
function run(input) {
    if (input.kind === "desk") {
        const waiting = input.waiting, blocked = input.blocked, contradictions = input.contradictions;
        if (input.pendingApprovals === 0 && waiting.count === 0 && blocked.count === 0 && contradictions.count === 0) {
            return {detail: "No blocked Desk work, owner decision, or terminal-parent contradiction.", humanAction: null};
        }
        const parts = [], actions = [];
        if (waiting.count > 0) {
            parts.push(count(waiting.count, "item") + (waiting.count === 1 ? " waits" : " wait") + " on your decision: " + labels(waiting) + ".");
            actions.push("open Desk and decide " + (waiting.count === 1 ? "item " : "items ") + labels(waiting) + " marked waiting on you");
        }
        if (input.pendingApprovals > 0) {
            parts.push(count(input.pendingApprovals, "pending approval") + (input.pendingApprovals === 1 ? " waits" : " wait") + " for your decision.");
            actions.push("open Approvals and decide the " + count(input.pendingApprovals, "pending request"));
        }
        if (blocked.count > 0) {
            const lines = blocked.items.slice(0, 5).map(item => "#" + item.alias + ": " + item.reason);
            if (blocked.count > 5) lines.push("+" + (blocked.count - 5) + " more");
            parts.push(count(blocked.count, "blocked item") + ":\n" + lines.join("\n"));
            actions.push("open Desk and resolve " + labels(blocked) +
                " using each recorded blocked reason or waiting party, clarifying the block there if neither is recorded");
        }
        if (contradictions.count > 0) {
            parts.push(count(contradictions.count, "terminal parent") + (contradictions.count === 1 ? " contains" : " contain")
                + " open descendants: " + labels(contradictions) + ".");
            actions.push("press Repair in Diagnostics → Checks to reconcile "
                + (contradictions.count === 1 ? "terminal parent " : "terminal parents ") + labels(contradictions));
        }
        return {detail: parts.join("\n"), humanAction: "For the named work, " + actions.join("; ") + "."};
    }
    if (input.kind === "activity") {
        const partial = input.malformedCount > 0
            ? "Activity log " + (input.recordCount === 0 ? "unreadable" : "partially readable") + ": " + count(input.malformedCount, "malformed row")
                + " in its bounded tail; " : "";
        const titles = input.recent.slice().sort((a, b) => a.createdAt === b.createdAt ? 0 : a.createdAt > b.createdAt ? -1 : 1)
            .slice(0, 3).map(row => row.title).join("; ");
        return {detail: partial + count(input.reconciliationCount, "outcome") + (input.reconciliationCount === 1 ? " needs" : " need")
            + " reconciliation; " + count(input.failureCount, "historical failure receipt")
            + " in the last 15 minutes of the retained activity tail"
            + (titles.length === 0 ? "" : "; latest: " + titles) + ".", humanAction: null};
    }
    if (input.kind === "doctor") {
        const asks = [...new Set(input.asks.map(row => "• " + row.title + ": " + row.action))].sort();
        return {title: asks.length === 1 ? "Doctor needs one thing from you" : "Doctor needs " + asks.length + " things from you",
            summary: "Sign-ins and permissions Doctor cannot do itself.", detail: asks.join("\n")};
    }
    if (input.kind === "storage") {
        const lines = [
            "I try to stay under " + input.budgetSize + ", backups included. The model I remember with takes another " + input.modelSize + "."
        ];
        input.usage.slice().sort((a, b) => b.bytes - a.bytes).filter(row => row.bytes > 0).forEach(row => {
            lines.push("• " + row.owner + ": " + row.size + (row.policy === null ? "." : ", of which I can clear " + row.reclaimSize + ". " + row.policy));
        });
        input.plans.forEach(plan => lines.push(...plan.notes));
        input.planReads.filter(row => row.status === "unavailable").forEach(row => lines.push(row.owner + " kept: " + row.error));
        if (input.accounting.status === "partial") {
            lines.push("I couldn't measure all of it, so I may be using more than this.");
        }
        lines.push(input.reclaimable > 0
            ? "Clean Up moves " + input.reclaimSize + " to the Trash, where you can get it back. The space is free once you empty the Trash."
            : "I still need all of it, so there is nothing to clear.");
        return {title: "I'm taking up " + input.dynamicSize + " on this Mac",
            summary: input.reclaimable > 0 ? "I can clear " + input.reclaimSize + " of it." : "I still need all of it.",
            detail: lines.join("\n")};
    }
    if (input.kind === "speech") {
        return {title: "Speech Recognition is not approved", summary: input.warningSummary,
            detail: "A Telegram voice note could not be transcribed because macOS Speech Recognition is not approved for NativeAgent " +
                "(current state: " + input.permission + ").\n\n" +
                input.warningSummary + "\n\nTwo ways to fix it:\n" +
                "• In NativeAgent: Trust → macOS grants → Speech Recognition → Ask macOS.\n" +
                "• In macOS: open System Settings → Privacy & Security → Speech Recognition and switch NativeAgent on." +
                (input.settingsLink === null ? "" : "\n\nDirect link: " + input.settingsLink) +
                "\n\nUntil then, inbound voice notes will keep replying with the permission notice instead of a transcript."};
    }
    throw new Error("Unknown diagnostics input kind: " + input.kind);
}

function tone(status, bucket) {
    const word = status.toLowerCase();
    if (word === "running" || word === "active") return "live";
    if (word === "queued" || word === "pending" || word === "info") return "quiet";
    if (bucket === "healthy") return "done";
    if (bucket === "failing") return "failed";
    return ["off", "not needed", "reading"].includes(bucket) ? "quiet" : "attention";
}

function standing(status, bucket) {
    if (bucket === "healthy") return "Healthy";
    if (bucket === "off") return "Off";
    if (bucket === "not needed") return "Not needed";
    if (bucket === "reading") return "Nothing to measure yet";
    if (bucket === "unread") return "Couldn't read it";
    return {warn: "Needs attention", warning: "Needs attention", fail: "Not working", failed: "Not working", error: "Not working",
        timeout: "Timed out"}[status.toLowerCase()] || status;
}
function needy(row) {
    return row.tone === "attention" || row.tone === "failed";
}

function pageLine(doctor, rows) {
    if (doctor.running) return "I'm running my health checks now.";
    if (doctor.runFailure !== null) return "My last health check didn't finish.";
    if (doctor.reportIssue !== null) return "I can't read my last health check.";
    if ((doctor.checks || []).length === 0) return "I haven't checked my health yet.";
    const wrong = rows.filter(needy);
    if (wrong.length === 0) return doctor.checks.some(c => c.bucket === "healthy") ? "I'm healthy." : "I've had nothing to measure yet.";
    if (wrong.length === 1) return wrong[0].title + (wrong[0].tone === "failed" ? " isn't working."
        : /^\d/.test(wrong[0].title) ? " need attention." : " needs attention.");
    if (wrong.length === 2) return wrong[0].title + " and " + wrong[1].title + " need attention.";
    return wrong[0].title + ", " + wrong[1].title + " and " + (wrong.length - 2) + " more need attention.";
}

const order = ["codex_login", "llm", "codex_login_helper", "live.providers",
    "live.background_loops", "live.bridges", "prompt_prefix_health", "model.shims",
    "subconscious_vitals",
    "searxng", "telegram", "connectors", "live.telegram", "live.search",
    "storage", "chat_sessions", "session_identity", "persona_engine", "backups", "write_test", "live.memory",
    "tools", "live.tools",
    "autonomy", "live.autonomy"];
function place(checkID) {
    const at = order.indexOf(checkID);
    return at < 0 ? order.length : at;
}

function dated(detail, at, readable) {
    if (readable) return detail === null ? undefined : detail;
    const evidence = at === "" ? "Time was not recorded." : "Unreadable time: " + at;
    return detail === null ? evidence : detail + "\n" + evidence;
}

function runBadge(raw) {
    const trimmed = raw.trim();
    const key = trimmed.toLowerCase().split("-").join("_").split(" ").join("_");
    const table = {
        succeeded: ["Succeeded", "done"], completed: ["Succeeded", "done"], done: ["Succeeded", "done"],
        queued: ["Queued", "quiet"], pending: ["Queued", "quiet"],
        running: ["Running", "live"], active: ["Running", "live"],
        failed: ["Failed", "failed"], failed_pre_dispatch: ["Failed", "failed"],
        partial: ["Partially completed", "attention"],
        timeout: ["Timed out", "failed"], timed_out: ["Timed out", "failed"],
        stopped: ["Stopped", "attention"], canceled: ["Stopped", "attention"], cancelled: ["Stopped", "attention"],
        interrupted: ["Interrupted", "attention"],
        blocked: ["Blocked", "attention"],
        waiting_approval: ["Waiting for approval", "attention"],
        rolled_back: ["Rolled back", "attention"],
        skipped: ["Skipped", "quiet"],
        disabled: ["Disabled", "attention"],
        unknown: ["Outcome unknown", "attention"],
        "": ["Status unavailable", "attention"]
    };
    if (Object.prototype.hasOwnProperty.call(table, key)) return {label: table[key][0], tone: table[key][1]};
    const words = trimmed === "" ? "(missing)" : trimmed.split(/\s+/).join(" ");
    const points = Array.from(words);
    return {label: "Unrecognized status: " + (points.length > 80 ? points.slice(0, 80).join("") + "…" : words), tone: "attention"};
}

function runKind(kind) {
    const word = kind.toLowerCase();
    if (word === "codex") return {name: "Codex", symbol: "terminal"};
    if (word === "claude") return {name: "Claude Code", symbol: "sparkles"};
    return {name: "Other run", symbol: undefined};
}

function duration(seconds) {
    if (!Number.isFinite(seconds) || seconds < 0.05) return "";
    if (seconds < 10) {
        const quarters = seconds * 4;
        if (Number.isInteger(quarters) && quarters % 2 === 1) {
            const tenths = Math.floor(seconds * 10);
            return ((tenths % 2 === 0 ? tenths : tenths + 1) / 10).toFixed(1) + "s";
        }
        return seconds.toFixed(1) + "s";
    }
    const total = Math.round(seconds);
    if (total >= 9223372036854775807) return "";
    if (total < 60) return total + "s";
    if (total < 3600) {
        const s = total % 60;
        return s === 0 ? Math.floor(total / 60) + "m" : Math.floor(total / 60) + "m " + s + "s";
    }
    const m = Math.floor((total % 3600) / 60);
    return m === 0 ? Math.floor(total / 3600) + "h" : Math.floor(total / 3600) + "h " + m + "m";
}

function said(...parts) {
    const words = parts.filter(t => t !== null && t !== undefined && t !== "");
    return words.length > 0 ? words.join("\n") : undefined;
}

function wrongRow(c, keys, beneath = []) {
    const key = keys[c.id];
    const repair = key !== undefined && (key.actions || []).some(a => a.id === "doctor.repair");
    const harm = c.adverse && c.harm ? c.harm : null;
    const found = said(harm !== null ? c.detail : null, c.receipt);
    const rows = beneath.concat(found === undefined ? [] : [{id: c.id + ".found", title: "What I found", detail: found, tone: "quiet"}]);
    return {id: c.id, title: c.title, detail: said(harm !== null ? harm : c.detail, c.recovery),
        value: standing(c.status, c.bucket), tone: tone(c.status, c.bucket), open: key !== undefined ? key.open : undefined,
        actions: repair ? [{id: "doctor.repair", label: "Repair"}] : undefined, rows: rows.length > 0 ? rows : undefined};
}
function quietRow(c, keys, words) {
    const key = keys[c.id];
    return {id: c.id, title: c.title, detail: words ? said(c.detail, c.recovery) : undefined, tone: "quiet",
        open: key !== undefined ? key.open : undefined, rows: c.rows};
}
function wrong(c) {
    return ["attention", "failed"].includes(tone(c.status, c.bucket));
}

function loopChecks(input, own) {
    const loops = input.loops.map(l => {
        const c = own.get(l.loopId);
        own.delete(l.loopId);
        const measured = c !== undefined && !(l.fault && !wrong(c));
        return measured ? {...c, title: l.name}
            : {id: c !== undefined ? c.id : "loop." + l.loopId, title: l.name, detail: l.detail, status: l.status, bucket: l.bucket};
    });
    return loops.concat([...own.values()]);
}

function withLoops(check, loops, keys) {
    const bad = loops.filter(wrong), of = bucket => loops.filter(l => l.bucket === bucket);
    const names = rows => rows.map(l => l.title).join(", ");
    const running = of("healthy"), idle = of("not needed"), rest = loops.filter(l => !bad.includes(l) && !running.includes(l) && !idle.includes(l));
    const counts = [running.length > 0 ? running.length + " running" : null, idle.length > 0 ? idle.length + " not needed now" : null,
        rest.length > 0 ? rest.length + " off or not measured" : null].filter(w => w !== null).join(", ");
    const calm = [];
    if (running.length > 0) calm.push({id: "loops.running", title: "Running", detail: names(running), tone: "quiet"});
    if (idle.length > 0) calm.push({id: "loops.idle", title: "Not needed now", detail: names(idle), tone: "quiet"});
    rest.forEach(l => calm.push({...quietRow(l, keys, true), value: standing(l.status, l.bucket)}));
    if (bad.length === 0 && !wrong(check)) return {...check, detail: counts, rows: calm};
    const row = wrongRow(wrong(check) ? check : {...check, status: bad[0].status, bucket: bad[0].bucket, detail: names(bad)}, keys,
        bad.map(l => wrongRow(l, keys)));
    if (calm.length > 0) row.rows = (row.rows || []).concat([{id: "loops.calm", title: counts, tone: "quiet", rows: calm}]);
    return {...check, wrong: row};
}

function checkRows(input) {
    const doctor = input.doctor, keys = input.keys || {}, one = "live.background_loop.", all = "live.background_loops";
    const reading = input.backgroundCheck, own = new Map();
    let checks = [];
    (doctor.checks || []).forEach(c => {
        if (c.checkID.startsWith(one)) own.set(c.checkID.slice(one.length), c);
        else checks.push(reading && c.checkID === reading.id
            ? {...c, status: reading.status, bucket: reading.bucket, detail: reading.detail} : c);
    });
    if (reading && !checks.some(c => c.checkID === reading.id)) checks.push({...reading, checkID: reading.id});
    const loops = loopChecks(input, own);
    if (loops.length > 0) {
        if (!checks.some(c => c.checkID === all)) checks.push({id: all, checkID: all, title: "Background Loops", status: "ok", bucket: "healthy"});
        checks = checks.map(c => c.checkID === all ? withLoops(c, loops, keys) : c);
    }
    if (input.watchdog !== null) checks.push({id: "background.runtime", checkID: "background.runtime", title: "Background scheduling",
        detail: input.watchdog.detail, status: input.watchdog.badge, bucket: input.watchdog.badgeBucket});
    checks = checks.map((c, at) => [place(c.checkID), at, c]).sort((a, b) => a[0] - b[0] || a[1] - b[1]).map(([, , c]) => c);

    const bad = c => c.wrong !== undefined || wrong(c), of = (...buckets) => checks.filter(c => !bad(c) && buckets.includes(c.bucket));
    const rows = checks.filter(bad).map(c => c.wrong !== undefined ? c.wrong : wrongRow(c, keys));
    const unmeasured = of("reading"), well = of("healthy"), idle = of("off", "not needed");
    const faults = (input.faults || []).map(f => ({id: f.id, title: f.title, detail: said(f.words, f.tap), at: f.since ?? undefined,
        open: keys[f.id] !== undefined ? keys[f.id].open : undefined, tone: "attention"}))
        .concat(Object.entries(input.faultsUnread || {}).map(([owner, why]) => ({id: "faults.unread." + owner, title: owner + " can't say what is wrong",
            detail: why, tone: "attention"})));
    if (faults.length > 0) rows.push({id: "faults", title: "Wrong elsewhere", value: String(faults.length),
        detail: "Each is read from the thing that has it and is gone when that thing is well.", tone: "attention", rows: faults});
    if (unmeasured.length > 0) rows.push({id: "checks.unmeasured", title: "Nothing to measure yet", value: String(unmeasured.length), tone: "quiet",
        detail: "That isn't trouble.", rows: unmeasured.map(c => quietRow(c, keys, true))});
    if (well.length > 0) rows.push({id: "checks.well", title: rows.length > 0 ? "Everything else I checked is healthy" : "Everything I checked is healthy",
        value: String(well.length), tone: "quiet", rows: well.map(c => quietRow(c, keys, c.rows !== undefined))});
    if (idle.length > 0) rows.push({id: "checks.idle", title: "Off or not needed", value: String(idle.length), tone: "quiet",
        rows: idle.map(c => quietRow(c, keys, c.bucket === "off"))});
    return rows;
}

function stepsRow(steps) {
    if (steps.unread !== null) return {id: "steps", title: "Steps I take in a turn", detail: "I can't read this right now. " + steps.unread, tone: "quiet"};
    const ratio = counts => (counts.calls / counts.turns).toFixed(1);
    if (steps.week.turns === 0) return null;
    const today = steps.today.turns > 0;
    return {id: "steps", title: "Steps I take in a turn", value: ratio(today ? steps.today : steps.week) + (today ? " today" : " this week"),
        detail: today ? "Over " + count(steps.today.turns, "turn") + "; " + ratio(steps.week) + " this week." : undefined};
}

function planRows(plan) {
    const rows = [];
    if (plan.words) rows.push({id: "plan." + plan.id, title: plan.name, detail: plan.words});
    if (plan.balance) rows.push({id: "plan.balance." + plan.id, title: plan.name + " credits", detail: plan.balance});
    return rows;
}

function awakeRow(awake) {
    const held = awake.for !== null, changes = awake.changes.map((c, at) => ({id: "mac.awake." + at, title: c.words, at: c.at}));
    return {id: "mac.awake", title: held ? "Keeping this Mac awake" : "This Mac may sleep", detail: held ? "For " + awake.for + "." : undefined,
        at: held ? awake.since : awake.changes.length > 0 ? awake.changes[0].at : undefined, rows: changes.length > 0 ? changes : undefined};
}

function face(input) {
    const doctor = input.doctor, keys = input.keys || {};
    const checks = checkRows(input);
    const measured = (doctor.checks || []).length > 0;
    const sections = [{id: "doctor", style: "list", rows: [{
        id: "doctor", title: "Health checks",
        detail: doctor.running ? (measured ? "What is below is from the last run until this one finishes." : undefined)
            : doctor.runFailure !== null ? doctor.runFailure : doctor.reportIssue !== null ? doctor.reportIssue
            : measured ? undefined : "Run checks to read this Mac's health.",
        value: doctor.running ? "Running" : undefined,
        at: (doctor.running ? doctor.runStartedAt : doctor.completedAt) ?? undefined,
        tone: doctor.running ? "live" : doctor.runFailure !== null || doctor.reportIssue !== null ? "attention" : undefined,
        actions: doctor.running ? [] : [
            {id: "doctor.run", label: "Run checks", role: "primary"},
            {id: "doctor.repair", label: "Repair safe issues"},
            {id: "doctor.support_report", label: "Support report", aside: true}
        ]
    }]}, {id: "checks", title: "Checks", style: "list", filter: "Find a check", rows: checks}];

    const mac = input.mac !== null ? [{id: "mac.started", title: "Running since", at: input.mac.startedAt,
        rows: [{id: "mac.version", title: "Version", value: input.mac.version}, {id: "mac.data", title: "Data folder", value: input.mac.dataDir}]}] : [];
    const steps = stepsRow(input.steps);
    if (steps !== null) mac.push(steps);
    mac.push(...(input.plans || []).flatMap(planRows), awakeRow(input.awake));
    if (input.sessions.error !== null) mac.push({id: "mac.sessions", title: "Conversation list", detail: input.sessions.error, tone: "failed"});
    sections.push({id: "mac", title: "How I'm running", style: "values", rows: mac});

    const activity = input.activity;
    const events = activity.tail.slice().reverse().map(e => ({id: "activity." + e.id, title: e.title,
        detail: dated(e.detail, e.createdAt, e.timeReadable), value: e.bucket === "healthy" ? undefined : e.status, at: e.createdAt,
        tone: tone(e.status, e.bucket)}));
    if (events.length === 0 && activity.failed) events.push({id: "activity.empty", title: "I can't read my recent activity", tone: "quiet"});
    if (events.length > 0) sections.push({id: "activity", title: "Recent activity", style: "timeline",
        footer: activity.failed && activity.tail.length > 0 ? "I couldn't refresh this; it's what I last read." : undefined, rows: events});

    const runs = input.runs, runRows = [], skipped = [];
    runs.recent.forEach(r => {
        const badge = runBadge(r.status), kind = runKind(r.kind), skip = badge.label === "Skipped";
        const words = [r.model, r.durationSeconds !== null ? duration(r.durationSeconds) : null, skip ? null : r.cause]
            .filter(w => w !== undefined && w !== null && w !== "").join(" · ");
        (skip ? skipped : runRows).push({id: r.id, title: typeof r.name === "string" && r.name !== "" ? r.name : kind.name,
            detail: dated(words === "" ? null : words, r.createdAt, r.timeReadable), value: skip ? undefined : badge.label,
            at: r.createdAt, symbol: kind.symbol, tone: badge.tone, open: keys[r.id] !== undefined ? keys[r.id].open : undefined});
    });
    if (skipped.length > 0) runRows.push({id: "runs.skipped", title: count(skipped.length, "run") + " I skipped",
        detail: [...new Set(skipped.map(r => r.title))].join(", "), tone: "quiet", rows: skipped});
    if (runRows.length === 0 && runs.read === false) runRows.push({id: "runs.empty", title: "I can't read my run history", tone: "quiet"});
    if (runRows.length > 0) sections.push({id: "runs", title: "Runs", style: "timeline",
        footer: runs.read === false && runs.recent.length > 0 ? "I couldn't refresh this; it's what I last read." : undefined, rows: runRows});

    return {title: "Diagnostics", line: pageLine(doctor, checks), sections};
}
