/* NativeAgent ability
{
 "id":"native-memories", "kind":"ability", "version":1,
 "reach":{"capabilities":[],"readPaths":[],"hosts":[],"apps":[]},
 "face":{"projection":true},
 "record":{"description":"Draw the Memories page from the memory owner's packet: what I keep, what my hands learned, what is waiting, what search found, what I let go, and every gap by name.","actions":[],"inputSchema":{"type":"object","required":["kept","waiting","rejected","misses","statusFailures","clusters","keys"]}}
}
*/
function face(input) {
    const keys = input.keys;
    const {graphemes, plain, bounded} = kit;
    const line = (text, limit) => bounded(plain(text), limit);
    function whose(root, source) {
        const by = root.by !== null ? root.by : null;
        if (root.how === "told") return root.you ? (source.startsWith("standing-correction") ? "You corrected me" : "You told me")
            : by !== null ? by + " told me" : "I was told";
        if (root.how === "kept_reply") return "You kept my reply";
        if (root.how === "noticed") return "I noticed it";
        if (root.how === "inferred") return source.startsWith("dream:") ? "It came to me in a dream" : "I worked it out";
        if (root.how === "verified") return "I checked it";
        if (root.how === "remembered") return by !== null ? "I know it from " + by : "I've known it a while";
        return "I don't know where it came from";
    }
    function shown(memory) {
        return memory.roots.find(root => root.how !== null && root.how !== "kept") || memory.roots[0];
    }
    function origin(memory) {
        const source = memory.source === null ? "" : memory.source.trim().toLowerCase(), root = shown(memory);
        if (root === undefined || root.how === null) return "I can't read where it came from";
        const day = root.day === null ? "" : root.how === "kept" ? "; kept since " + root.day : ", " + root.day;
        const more = root.how !== "told" || root.by === null ? 0
            : memory.roots.filter(other => other.how === "told" && other.by === root.by && other.you === root.you).length - 1;
        return whose(root, source) + day + (more > 0 ? ", and " + (more === 1 ? "once more" : more + " more times") + " since" : "");
    }
    function outside(memory) {
        const root = shown(memory), said = root !== undefined && (root.how === "remembered" || root.how === "told" && !root.you) ? root.by : null;
        const names = memory.from.filter(name => name !== said)
            .map(name => graphemes(name.replace(/[\p{Cc}\p{Cf}]/gu, " ").split(/\s+/).filter(Boolean).join(" ")).slice(0, 160).join("")).filter(Boolean);
        return names.length ? "It holds words from " + names.join(", ") : null;
    }
    function memoryRow(memory) {
        const detail = [origin(memory), memory.lifecycle === "graduated" ? "It's part of how I've grown" : null, outside(memory), memory.warning]
            .filter(words => words !== null).join(". ");
        const id = "memory:" + memory.id, excerpt = line(memory.text, 96);
        const row = {id, title: excerpt || "An empty note", detail, open: keys[id].open,
            actions: [memory.ended !== null ? {id: "takeback", label: "Take back"} : memory.pinned ? {id: "unpin", label: "Unpin"} : {id: "pin", label: "Pin to the top"}]};
        if (memory.ended !== null) row.value = "Ended " + memory.ended;
        if (memory.pinned) row.symbol = "pin.fill";
        return row;
    }
    // Pinned first, then the newest; a memory whose time cannot be read is the oldest.
    function ordered(memories) {
        const time = memory => memory.orderSeconds === null ? -Infinity : memory.orderSeconds;
        return memories.slice().sort((a, b) => {
            if (a.pinned !== b.pinned) return a.pinned ? -1 : 1;
            if (time(a) !== time(b)) return time(b) > time(a) ? 1 : -1;
            return a.id < b.id ? -1 : a.id > b.id ? 1 : 0;
        });
    }
    const issue = (id, title, reason) => ({id: id + "-error", style: "list", rows: [{id: id + "-error", title, detail: reason, tone: "failed"}]});
    // A list longer than a section holds continues in untitled sections of its own; a folded list names each part, since each folds to its title.
    function list(id, title, rows, folded) {
        const out = [];
        for (let i = 0; i < rows.length; i += 256) {
            const part = i === 0 ? {id, title, style: "list", rows: rows.slice(0, 256)} : {id: id + "-" + i, style: "list", rows: rows.slice(i, i + 256)};
            if (folded) { part.title = title; part.folded = true; }
            out.push(part);
        }
        return out;
    }
    // What I've kept, by when its row's time falls: each span one row with its whole count, holding its memories, newest first; a span too long
    // for the page is read as it is opened. A memory whose time cannot be read is Earlier.
    function spans(memories, counts) {
        return [["kept-today", "Today", "sun.max", "today"], ["kept-week", "This week", "calendar", "week"],
            ["kept-earlier", "Earlier", "clock.arrow.circlepath", "earlier"]].map(([id, title, symbol, when]) => {
            const rows = memories.filter(memory => memory.when === when).map(memoryRow), count = counts ? counts[when] : rows.length;
            const row = {id, title, symbol, value: String(count)};
            if (rows.length < count) row.expands = true;
            else row.rows = rows;
            return {row, rows, count, when};
        }).filter(span => span.count);
    }
    const total = input.total;
    // A new install holds nothing: the page line says so once, and no count or empty note repeats it.
    const hands = input.hands, learned = hands && hands.state === "available" ? hands.total : 0;
    const choices = hands && hands.state === "available" ? hands.memories.map(memory => ({
        id: memory.id, title: memory.title, detail: memory.detail, open: keys[memory.id].open
    })) : [];
    const nothing = input.kept.state === "available" && input.kept.memories.length === 0 && total === 0 && !learned
        && (!hands || hands.state === "available");

    const sections = [];
    sections.push({id: "find", style: "list", tools: true, rows: [{id: "search-field", title: "Search what I've kept",
        control: {text: input.query === null ? "" : input.query, placeholder: "At least three letters"}}]});
    if (input.kept.state === "unavailable") sections.push(issue("kept", "Saved memories unavailable", input.kept.reason));
    if (input.waiting.state === "unavailable") sections.push(issue("waiting", "Proposals unavailable", input.waiting.reason));
    else sections.push(...list("waiting", "Waiting for you", input.waiting.proposals.map(proposal => ({id: "proposal:" + proposal.id,
        title: proposal.content, detail: [proposal.kind === "correction" ? "A correction" : null, proposal.close].filter(Boolean).join("\n") || undefined, at: proposal.createdAt, tone: "attention"}))));
    if (hands && hands.state === "unavailable") sections.push(issue("hands", "I couldn't read what my hands learned", hands.reason));
    else sections.push(...list("hands", "What my hands learned", choices));
    if (input.search !== null) {
        const search = input.search;
        let rows = [];
        if (search.records !== null) {
            if (search.records.state === "available") rows = search.records.memories.map(memoryRow);
            else rows.push({id: "search-records-error", title: "Search records unavailable", detail: search.records.reason, tone: "failed"});
        }
        if (search.error !== null) rows.unshift({id: "search-error", title: "Search unavailable", detail: search.error, tone: "failed"});
        else if (search.loading || search.records === null) rows.push({id: "search-unread", title: "Search results have not arrived.", tone: "quiet"});
        else if (!rows.length && !choices.length && (!hands || hands.state === "available")) rows.push({id: "search-empty", title: "Nothing I've kept matches that.", tone: "quiet"});
        const found = {id: "search", title: "What I found", style: "list", rows};
        if (search.resultQuery !== null) found.footer = "Results for ‘" + search.resultQuery + "’.";
        if (rows.length) sections.push(found);
        sections.push({id: "search-query", style: "list", rows: [{id: "search", title: "Search: “" + input.query + "”",
            actions: [{id: "clear", label: "Show all memories"}]}]});
    } else if (input.kept.state === "available") {
        const all = ordered(input.kept.memories);
        const pinned = all.filter(memory => memory.pinned), recent = all.filter(memory => !memory.pinned);
        // Every pin is drawn: a section holds 256 rows, so more pins continue in the next one.
        for (let at = 0; at < pinned.length; at += 256) sections.push({id: at ? "pinned:" + at : "pinned",
            title: at ? "Pinned, continued" : "Pinned", style: "list", rows: pinned.slice(at, at + 256).map(memoryRow)});
        const kept = input.kept, held = spans(recent, kept.counts);
        if (held.length === 1 && held[0].rows.length < held[0].count) sections.push({id: held[0].row.id + ":rows", title: "What I've kept", style: "list",
            rows: held[0].rows, revision: kept.revisions[held[0].when],
            more: {next: String(held[0].rows.length), total: held[0].count, revision: kept.revisions[held[0].when], follows: true}});
        else if (held.length === 1) sections.push(...list("recent", "What I've kept", held[0].rows));
        else if (held.length) sections.push({id: "recent", title: "What I've kept", style: "list", rows: held.map(span => span.row),
            ...(kept.revision ? {revision: kept.revision} : {})});
    }
    if (input.rejected.state === "unavailable") {
        sections.push({id: "rejected-error", style: "list", rows: [{id: "rejected-error", title: "Rejected history unavailable",
            detail: input.rejected.reason, tone: "failed"}]});
    } else {
        sections.push(...list("rejected", "Things I let go", input.rejected.proposals.map(proposal => ({id: "rejected:" + proposal.id,
            title: line(proposal.content, 96), at: proposal.createdAt, tone: "quiet",
            open: keys["rejected:" + proposal.id].open})), false));
    }
    function lessonTitle(raw) {
        const text = plain(raw.replace(/[-_]+/g, " "));
        if (!text) return "An unnamed lesson";
        const chars = graphemes(text);
        return bounded(chars[0].toUpperCase() + chars.slice(1).join(""), 96);
    }
    // Corrections by lesson, this week against last; the newest correction's words ride its lesson. A ledger that could not be read says so.
    if (input.misses.state === "unavailable") sections.push(issue("misses", "Corrections unavailable", input.misses.reason));
    else {
        sections.push(...list("misses", "Misses", input.misses.lessons.map(lesson => {
            const row = {id: "miss:" + lesson.lesson, title: lessonTitle(lesson.lesson),
                value: lesson.thisWeek > 0 ? lesson.thisWeek + " this week" : lesson.lastWeek + " last week"};
            if (lesson.latest !== null) {
                const words = line(lesson.latest.text, 160);
                if (words) row.detail = words;
                row.at = lesson.latest.at;
            }
            return row;
        }), false));
    }
    for (const failure of input.statusFailures) sections.push(issue("status-" + failure.endpoint, failure.label, failure.reason));
    sections.push({id: "details", title: "Upkeep and details", style: "list", rows: [
        {id: "graph", title: "Knowledge graph", symbol: "circle.hexagonpath", open: keys.graph.open},
        {id: "upkeep", title: "Memory status and Spotlight", detail: "Search model, saved-memory status and reindexing.", symbol: "brain",
            open: keys.upkeep.open},
        {id: "refresh", title: "Read my memories again", actions: [{id: "refresh", label: "Check again"}]}
    ]});
    let pageLine = "Saved memories could not be read.";
    if (nothing) pageLine = "Nothing remembered yet; it fills up as we talk.";
    else if (input.kept.state === "available") {
        const pins = input.kept.memories.filter(memory => memory.pinned), pinned = pins.length, held = input.kept.counts || {today: 0, week: 0};
        const week = pins.filter(memory => memory.when !== "earlier").length + held.today + held.week;
        const head = "I remember " + total + (total === 1 ? " thing" : " things");
        const counts = [pinned ? pinned + " pinned" : null, week ? week + " from this week" : null].filter(Boolean).join(", ");
        pageLine = head + (counts ? "; " + counts : "") + ".";
        if (learned) {
            const words = learned === 1 ? "one choice" : learned + " choices";
            pageLine = (total === 0 ? "" : pageLine + " ") + "My hands remember " + words + ".";
        }
    }
    return {title: "Memories", line: pageLine, sections};
}
