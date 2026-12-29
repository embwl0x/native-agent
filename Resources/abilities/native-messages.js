/* NativeAgent ability
{"id": "native-messages", "kind": "ability", "version": 1, "reach": {"capabilities": ["app_write:com.apple.MobileSMS", "computer_files"], "readPaths": ["~/Library/Messages/chat.db"]}, "face": {"page": "messages"}, "record": {"description": "Read Messages conversations and history from chat.db and send texts through Messages, with the recovery words for each failure reason.", "actions": []}, "answers": {"messages.recent": {"summary": "See conversations with unread texts in Messages (iMessage and SMS), with names and counts, or read text history", "description": "Read iMessage and SMS on this Mac. List threads, open thread_id, or use from_me for sent or received messages across threads with exact counts since a date. Search by conversation name, number, email or message text. Participant labels are formatted numbers. Look up people with contacts.search. Read flags are local. Requires Messages Read and Full Disk Access.", "class": "read", "irreversible": false, "screen": false, "returns": {"threads?": [{"thread_id?": "str", "name?": "str", "participants?": [{"handle": "str", "name": "str"}], "date?": "str", "last_at?": "str", "preview?": "str", "unread_count?": "int", "unread?": "int", "latest_message_is_read?": "bool", "handle?": ["str"], "snippet?": "str", "snippet_message_id?": "int", "oldest_unread_message_id?": "int", "oldest_unread_date?": "str", "oldest_unread_preview?": "str", "oldest_unread_preview_status?": "str"}], "messages?": [{"message_id": "int", "from_me": "bool", "text?": "str", "sender?": "str", "sender_name?": "str", "date?": "str", "is_read?": "bool", "thread_id?": "str", "name?": "str", "participants?": [{"handle": "str", "name": "str"}], "has_attachments?": "bool", "attachments?": "any", "attachments_truncated?": "bool", "attachment_label?": "str", "text_status": "str", "text_source": "str", "text_truncated": "bool", "text_unavailable_reason?": "str", "guid?": "str", "change_status?": "str", "date_edited?": "str", "date_retracted?": "str", "reaction?": "any", "reaction_label?": "str", "associated_message_type": "int", "item_type": "int", "thread_originator_guid?": "str", "thread_originator_part?": "str", "associated_message_guid?": "str"}], "thread_id?": "str", "count?": "int", "total?": "int", "has_more?": "bool", "next_offset?": "int", "older_before_message_id?": "int", "from_me?": "bool", "since?": "str", "sent_count?": "int", "received_count?": "int", "count_note?": "str", "ordering?": "str", "history_status": "str", "history_reason?": "str", "history_note?": "str", "history_ordering?": "str", "unread_state?": "str", "unread_note?": "str", "partial?": "bool", "note?": "str"}, "args": {"type": "object", "properties": {"limit": {"type": "integer", "description": "Maximum threads or messages to return (1-30, default 10); exact window counts are independent of this limit."}, "from_me": {"type": "boolean", "description": "true: latest messages sent from the local account across all threads, newest first, with thread_id, named participants, date and text or attachment label. false: latest received messages. Omit to keep the conversation view. Cannot combine with thread_id, query, unread_only, sort or offset; page older ones with before_message_id."}, "since": {"type": "string", "format": "date-time", "description": "Inclusive window: local YYYY-MM-DD, ISO-8601 with time zone, a positive duration such as 7d (m/h/d/w), or today, tomorrow, yesterday, this week or next week in the Mac's time zone. Thread lists use latest-message dates; oldest_unread also selects its unread message within this window and defaults to the past 30 days. Other sorts have no default date cutoff. With from_me, returns exact sent_count or received_count over local message records, including attachments, reactions and special records. Omit for an exact thread read."}, "fields": {"type": "array", "items": {"type": "string"}, "description": "Thread-list row keys to return; omitted returns every existing field. [] returns empty rows with envelope counts. Choose thread_id, name, participants, date, preview, snippet, snippet_message_id, latest_message_is_read, unread_count, oldest_unread_message_id, oldest_unread_date, oldest_unread_preview, oldest_unread_preview_status. Aliases returned under the requested key: handle is an array of participant handles, last_at is date, unread is the all-date unread_count. For no message text use [handle,name,last_at,unread]. Cannot combine with thread_id or from_me."}, "offset": {"type": "integer", "description": "Conversations to skip: next_offset from the previous page; omit initially."}, "unread_only": {"type": "boolean", "description": "List only threads whose latest message is incoming and unread; default false. Older unread records alone do not qualify. Omit for an exact thread read."}, "sort": {"type": "string", "enum": ["newest", "oldest_unread"], "description": "Thread order; default newest. oldest_unread selects unread incoming messages within since (default past 30 days), earliest first, and includes oldest_unread_message_id, oldest_unread_date, oldest_unread_preview and its availability status unless fields excludes them. Omit for an exact thread read."}, "query": {"type": "string", "description": "Conversation name, number, email or message text."}, "thread_id": {"thing": "message_thread", "description": "A thread, or its id, to read that conversation. Omit query and offset with it; page its history with before_message_id.", "anyOf": [{"type": "string"}, {"type": "object", "required": ["thread_id"], "properties": {"thread_id": {}}}]}, "before_message_id": {"type": "integer", "minimum": 1, "description": "Older-page cursor returned as older_before_message_id, or a word match's snippet_message_id + 1 to read that matching message and the ones before it. Requires the same exact thread_id, or the same from_me and since; omit for recent messages."}}, "required": []}}, "messages.send": {"description": "Sends a text message now (iMessage/SMS) to an explicit recipient, or sends a reply now to a Messages thread. Choose exactly one of to or thread_id. Requires Messages write authority.", "class": "send", "irreversible": true, "screen": false, "returns": {"action": "str", "thread_id?": "str", "to?": "str"}, "args": {"type": "object", "properties": {"to": {"type": "string", "description": "Phone number or email for a new message (a name: find it with contacts.search). Omit when replying by thread_id."}, "thread_id": {"thing": "message_thread", "description": "The thread, or its id. Given the thread, its participants are checked before sending.", "anyOf": [{"type": "string"}, {"type": "object", "required": ["thread_id"], "properties": {"thread_id": {}, "participants": {}}}]}, "body": {"type": "string", "description": "Message body (required)."}}, "required": ["body"]}}}}
*/
// Messages: conversations and history read from chat.db through host.files.query; texts sent through Messages' own scripting.
const DB = "~/Library/Messages/chat.db", BUNDLE = "com.apple.MobileSMS";
const ARCHIVE_BYTES = 64 * 1024, PAGE_ROWS = 1000, REFERENCE_EPOCH = 978307200;
const WORDS = {
    "missing_body": "Nothing to send or save: put the text in body.",
    "thread_not_found": "That conversation is not in Messages now; list threads again with messages.recent.",
    "invalid_history_cursor": "before_message_id works only with the same thread_id or from_me, using older_before_message_id from the last read.",
    "choose_recipient_or_thread": "Give one of to (a phone number or email) or thread_id, not both.",
    "participants_changed_read_thread_again": "The people in that thread changed; open it again and reply with the new participants. Nothing was sent."
};
const OPEN_NOTE = "Messages' local database could not be opened. NativeAgent may need macOS Full Disk Access. No permission was changed.";
const LIST_FAILED = "The conversation list could not be read. Inspect the source failure before another read.";
const READ_FAILED = "The bounded history read did not finish. No partial page is presented as a complete conversation; refresh to retry.";
const graphemes = new Intl.Segmenter(undefined, {granularity: "grapheme"});

const verbs = {
    "messages.recent": input => attributed(worded(recent(input))),
    "messages.send": input => attributed(worded(send(input)))
};

function attributed(result) {
    const people = (result.messages || []).filter(row => !row.from_me).map(row => row.sender_name || row.sender || "an unnamed sender");
    if (!result.messages) (result.threads || []).forEach(row => {
        const known = (row.participants || []).map(person => person.name || person.handle);
        people.push(...(known.length ? known : [row.name || "an unnamed sender"]));
    });
    return Object.assign({}, result, {whose: Array.from(new Set(people.filter(Boolean)), who => "message from " + who)});
}

// A failed Messages result names its reason; the recovery words for that reason replace its message.
function worded(result) {
    if (result.status === "failed" && result.integration === "messages" && typeof result.reason === "string" && WORDS[result.reason] !== undefined) {
        return Object.assign({}, result, {message: WORDS[result.reason]});
    }
    return result;
}

function failed(reason, message) {
    const result = {status: "failed", integration: "messages", reason};
    if (message !== undefined) result.message = message;
    result.effects = "none";
    return result;
}

function scalar(value) {
    if (typeof value === "string") return value;
    if (typeof value === "number" || typeof value === "boolean") return String(value);
    return null;
}

// An omitted number takes its default; a supplied one must be an integer and is clamped into range.
function clamped(raw, fallback, min, max) {
    let value = raw === undefined ? fallback : null;
    if (typeof raw === "number" && Number.isInteger(raw)) value = raw;
    if (typeof raw === "string" && /^[+-]?\d+$/.test(raw.trim())) value = parseInt(raw.trim(), 10);
    if (value === null) {
        throw new Error("A supplied numeric limit, offset or duration is not an integer. Correct the argument; defaults apply only when omitted.");
    }
    return Math.max(min, Math.min(max, value));
}

// MARK: messages.recent

function recent(input) {
    const limit = clamped(input.limit, 10, 1, 30);
    const threadID = input.thread_id === undefined ? null : scalar(input.thread_id);
    const isBool = value => value === undefined || value === true || value === false;
    if (!isBool(input.unread_only) || !isBool(input.from_me) || !(input.sort === undefined || input.sort === "newest" || input.sort === "oldest_unread")) {
        return failed("invalid_thread_filter", "unread_only and from_me take true or false; sort takes newest or oldest_unread. Nothing was read.");
    }
    const unreadOnly = input.unread_only === true, oldestUnread = input.sort === "oldest_unread";
    let fields = null;
    if (input.fields !== undefined) {
        const allowed = ["thread_id", "name", "participants", "date", "preview", "snippet", "snippet_message_id", "latest_message_is_read", "unread_count",
            "oldest_unread_message_id", "oldest_unread_date", "oldest_unread_preview", "oldest_unread_preview_status", "handle", "last_at", "unread"];
        if (threadID !== null || input.from_me !== undefined || !Array.isArray(input.fields)
            || !input.fields.every(key => typeof key === "string" && allowed.includes(key))) {
            return failed("invalid_thread_fields", "fields is a list from: " + allowed.slice().sort().join(", ")
                + "; it lists threads, so it does not combine with thread_id or from_me. Nothing was read.");
        }
        fields = input.fields;
    }
    let since = null;
    if (input.since !== undefined) {
        const date = threadID === null && typeof input.since === "string" ? sinceDate(input.since) : null;
        if (date === null || !(Math.abs(referenceSeconds(date) * 1e9) < 9223372036854775807)) {
            return {status: "failed", integration: "messages", effects: "none", message: "since takes local YYYY-MM-DD, ISO-8601 with a time zone, "
                + "a positive duration such as 7d (m/h/d/w), or a local date word. Use it with a thread list or from_me, within the Messages date range."};
        }
        since = date;
    } else if (oldestUnread) since = new Date(Date.now() - 30 * 86400 * 1000);
    if (threadID !== null && (unreadOnly || oldestUnread)) return failed("thread_filters_require_listing");
    const offset = clamped(input.offset, 0, 0, 100000);
    const asked = input.query === undefined ? null : scalar(input.query);
    const query = asked === null || asked.trim() === "" ? null : asked.trim();
    if (threadID !== null && (query !== null || offset > 0)) {
        return failed("thread_query_or_offset_requires_listing", "query and positive offset apply to thread lists. Omit them with thread_id. "
            + "Use before_message_id from older_before_message_id to page through that thread. Nothing was read.");
    }
    let before = null;
    if (input.before_message_id !== undefined) {
        const paged = threadID !== null || typeof input.from_me === "boolean";
        if (!paged || !Number.isInteger(input.before_message_id) || input.before_message_id <= 0) return failed("invalid_history_cursor");
        before = input.before_message_id;
    }
    if (typeof input.from_me === "boolean") {
        if (threadID !== null || query !== null || ["unread_only", "sort", "offset"].some(key => input[key] !== undefined)) {
            return {status: "failed", integration: "messages", effects: "none",
                message: "from_me selects messages across all conversations. Omit thread_id, query, unread_only, sort and offset for this view."};
        }
        const result = history(null, limit, before, input.from_me, since);
        result.status = result.history_status === "available" ? "completed" : "failed";
        result.effects = "none";
        return result;
    }
    const listing = threads(query, threadID, unreadOnly, oldestUnread, since, limit, offset, fields?.length === 0);
    if (!Array.isArray(listing.threads)) {
        return {status: "failed", integration: "messages", reason: listing.history_reason || "history_read_failed", effects: "none",
            message: listing.history_note || "Messages' conversations could not be read; refresh to retry."};
    }
    let rows = listing.threads;
    if (threadID !== null) {
        if (!rows.length) return failed("thread_not_found");
    } else if (query !== null) {
        const digits = numerals(query), wanted = fold(query);
        rows = rows.filter(row => {
            const texts = [];
            if (typeof row.name === "string") texts.push(row.name);
            (Array.isArray(row.participants) ? row.participants : []).forEach(person => ["handle", "name"].forEach(key => {
                if (person && typeof person[key] === "string") texts.push(person[key]);
            }));
            return row.snippet !== undefined || texts.some(text => (wanted !== "" && fold(text).includes(wanted))
                || (digits.length >= 7 && numerals(text).includes(digits)));
        });
    }
    const page = listing.total === undefined ? rows.slice(offset, offset + limit) : rows;
    const total = listing.total ?? rows.length;
    const result = {status: "completed", count: page.length, total, has_more: offset + page.length < total, threads: page,
        ordering: oldestUnread ? "Oldest unread incoming message within since first (default: past 30 days)."
            : "Newest last message first.",
        history_status: "select_conversation",
        history_note: "Open thread_id for history."};
    if (since !== null) result.since = zulu(since);
    if (result.has_more) result.next_offset = offset + page.length;
    // A word search cut short by its budget says so (the room shows `note`).
    ["partial", "note", "unread_state", "unread_note"].forEach(key => { if (listing[key] !== undefined) result[key] = listing[key]; });
    if (threadID !== null) {
        result.thread_id = threadID;
        const read = history(threadID, limit, before, null, null, listing.schema);
        Object.assign(result, read);
        const latest = read.messages?.find(row => row.message_id === listing.latestID);
        if (latest?.text) page[0].preview = (latest.from_me ? "You: " : "") + prefix(latest.text, 160);
        const available = read.history_status === "available";
        result.status = available ? "completed" : "failed";
        result.effects = "none";
        if (!available) {
            result.partial = true;
            result.note = "Only the selected thread's metadata was read; its requested history is unavailable.";
            result.reason = read.history_reason;
            result.message = read.history_note;
        }
    }
    if (fields !== null && (fields.length || query !== null)) {
        result.threads = result.threads.map(row => {
            const selected = {};
            fields.forEach(field => {
                let value = row[field];
                if (field === "last_at") value = row.date;
                if (field === "unread") value = row.unread_count;
                if (field === "handle") {
                    value = Array.isArray(row.participants)
                        ? row.participants.filter(person => person && person.handle !== undefined).map(person => person.handle) : undefined;
                }
                if (value !== undefined) selected[field] = value;
            });
            return selected;
        });
    }
    return result;
}

function sinceDate(raw) {
    const value = raw.trim();
    const units = {m: 60, h: 3600, d: 86400, w: 604800};
    const amount = value.slice(0, -1);
    if (units[value.slice(-1)] !== undefined && /^[+-]?(\d+\.?\d*|\.\d+)([eE][+-]?\d+)?$/.test(amount)) {
        const count = Number(amount);
        if (Number.isFinite(count) && count > 0) return new Date(Date.now() - count * units[value.slice(-1)] * 1000);
    }
    let parts = /^(\d{4})-(\d{2})-(\d{2})$/.exec(value);
    if (value.length === 10) {
        if (!parts) return null;
        const day = new Date(+parts[1], +parts[2] - 1, +parts[3]);
        return day.getFullYear() === +parts[1] && day.getMonth() === +parts[2] - 1 && day.getDate() === +parts[3] ? day : null;
    }
    parts = /^(\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2})(Z|[+-]\d{2}:?\d{2})$/.exec(value);
    if (!parts) return null;
    const zone = parts[2] === "Z" ? "Z" : parts[2].slice(0, 3) + ":" + parts[2].slice(-2);
    const time = Date.parse(parts[1] + zone);
    return Number.isNaN(time) ? null : new Date(time);
}

function referenceSeconds(date) { return date.getTime() / 1000 - REFERENCE_EPOCH; }
function zulu(date) { return date.toISOString().replace(/\.\d{3}Z$/, "Z"); }
// chat.db dates count nanoseconds since 2001 on current macOS and seconds on older stores.
function when(raw) {
    if (typeof raw !== "number" || !(raw > 0)) return null;
    if (raw > 9223372036854775807) return null;
    return zulu(new Date((raw / (raw > 100000000000 ? 1000000000 : 1) + REFERENCE_EPOCH) * 1000));
}
function numerals(text) { return text.replace(/[^\p{N}]/gu, ""); }
function prefix(text, count) {
    let taken = 0;
    for (const part of graphemes.segment(text)) {
        if (taken++ === count) return text.slice(0, part.index);
    }
    return text;
}
function fold(text) { return text.normalize("NFKD").replace(/\p{M}/gu, "").toLowerCase(); }

function formattedNumber(handle) {
    if (typeof handle !== "string" || handle.includes("@")) return null;
    const trimmed = handle.trim(), digits = trimmed.slice(1).replace(/[^0-9]/g, "");
    if (!trimmed.startsWith("+") || !/^[0-9 ()\-.]*$/.test(trimmed.slice(1)) || !digits.startsWith("1") || digits.length !== 11) return null;
    const d = digits.slice(-10);
    return "(" + d.slice(0, 3) + ") " + d.slice(3, 6) + "-" + d.slice(6);
}

function participants(handles) {
    return (handles || "").split("\n").filter(Boolean).map(handle => ({handle, name: formattedNumber(handle) || ""}));
}

function unavailable(reason, note) { return {history_status: "unavailable", history_reason: reason, history_note: note}; }

// A read that cannot open the store or meets another schema names that source's unavailability.
function readFailure(error, notes) {
    if (error.name !== "AppError" || error.reason === "cancelled") throw error;
    // The store's own remedy (Full Disk Access) rides the unavailability, as the native reader's did.
    if (error.reason === "not_permitted" || error.reason === "not_found") {
        const remedy = error.receipt && error.receipt.remedy;
        return Object.assign(unavailable("database_unavailable", notes.open), remedy ? {remedy} : {});
    }
    if (error.reason === "sqlite_error") {
        return /no such (table|column)/.test(error.message) ? unavailable("unsupported_history_schema", notes.schema)
            : unavailable(notes.failed[0], notes.failed[1]);
    }
    throw error;
}

function once(sql, params) {
    return host.files.query({path: DB, sql, params, limit: PAGE_ROWS}).rows;
}
// A listing follows each completed page until SQLite reports that no rows remain.
function all(sql, params) {
    const found = [];
    for (;;) {
        const page = host.files.query({path: DB, sql: sql + "\nLIMIT -1 OFFSET " + found.length, params, limit: PAGE_ROWS});
        page.rows.forEach(row => found.push(row));
        if (!page.truncated || !page.rows.length) return found;
    }
}

// The indexes and read flag this store exposes, as PRAGMA index_list/index_info and table_info report them.
function shape(needsHistory) {
    const indexes = [];
    if (needsHistory) once(`SELECT tb.name, il.name, il."unique", il.partial, ii.name
        FROM (SELECT 'chat' AS name UNION ALL SELECT 'chat_message_join' UNION ALL SELECT 'message' UNION ALL SELECT 'message_attachment_join') tb
        JOIN pragma_index_list(tb.name) il JOIN pragma_index_info(il.name) ii
        ORDER BY tb.name, il.seq, ii.seqno`, []).forEach(row => {
        let last = indexes[indexes.length - 1];
        if (!last || last.table !== row[0] || last.name !== row[1]) {
            last = {table: row[0], name: row[1], unique: row[2] !== 0, partial: row[3] !== 0, columns: []};
            indexes.push(last);
        }
        last.columns.push(row[4]);
    });
    const columns = {message: new Set(), attachment: new Set(), message_attachment_join: new Set()};
    const rows = once(`SELECT t.name, col.name FROM
        (SELECT 'message' AS name UNION ALL SELECT 'attachment' UNION ALL SELECT 'message_attachment_join') t JOIN pragma_table_info(t.name) col`, []);
    for (const [table, column] of rows) columns[table].add(column);
    return {indexes, columns, unread: columns.message.has("is_read")};
}
// guid is unique and the join's primary key starts with chat_id. Requiring their actual indexes prevents an unexpected schema from causing a scan.
function index(schema, table, columns, unique) {
    const found = schema.indexes.find(entry => entry.table === table && (!unique || entry.unique) && !entry.partial
        && (unique ? entry.columns.length === columns.length : entry.columns.length >= columns.length)
        && columns.every((column, at) => entry.columns[at] === column));
    return found ? found.name : null;
}

const archived = "CASE WHEN m.text IS NULL AND length(m.attributedBody) <= 65536 THEN m.attributedBody END";
function currentMessages(schema) {
    const col = key => schema.columns.message.has(key) ? "m." + key : "NULL";
    const positive = key => `(typeof(${col(key)}) IN ('integer','real') AND ${col(key)} > 0)`;
    const change = `CASE WHEN ${positive("date_retracted")} THEN 'retracted' ELSE coalesce(message_retraction(${col("message_summary_info")}),
        CASE WHEN ${positive("date_edited")} THEN CASE WHEN ${col("is_empty")} IS 1 THEN 'edited_empty' ELSE 'edited' END END) END`;
    const metadata = ["guid", "associated_message_type", "item_type", "is_read", "associated_message_guid", "thread_originator_guid",
        "thread_originator_part", "date_edited", "date_retracted"];
    const padding = "char(9,10,11,12,13,32,160,5760,8192,8193,8194,8195,8196,8197,8198,8199,8200,8201,8202,8232,8233,8239,8287,12288,65279,65532)";
    const needsArchive = `(m.text IS NULL OR (length(m.text) <= 4096 AND trim(m.text, ${padding}) = ''))`;
    const currentArchive = "(change_status IS NULL OR (change_status IN ('edited', 'parts_retracted') AND m.is_empty IS NOT 1))";
    return `message AS NOT MATERIALIZED (SELECT m.record_id AS ROWID, m.date, m.is_from_me, m.handle_id, ${metadata.join(", ")}, change_status,
        CASE WHEN change_status IS NULL AND (m.attributedBody IS NULL OR NOT ${needsArchive}) THEN m.text END AS text,
        CASE WHEN ${currentArchive} AND length(m.attributedBody) <= 65536 THEN m.attributedBody END AS attributedBody,
        CASE WHEN ${currentArchive} THEN length(m.attributedBody) END AS archive_size,
        CASE WHEN change_status IS NULL OR change_status = 'edited' THEN m.cache_has_attachments END AS cache_has_attachments
        FROM (SELECT m.ROWID AS record_id, m.date, m.is_from_me, m.handle_id, m.text, m.attributedBody, ${change} AS change_status,
            ${metadata.concat("is_empty", "cache_has_attachments").map(key => col(key) + " AS " + key).join(", ")} FROM main.message m) m)`;
}
const reactions = ["love", "like", "dislike", "laugh", "emphasis", "question", "emoji", "sticker"];
function text(plain, archive) {
    const value = plain !== null ? plain : decoded(archive);
    if (value === null) return null;
    if (value.includes("\uFFFC")) return value.replace(/\uFFFC+/g, (run, at) =>
        /\S/.test(value.charAt(at - 1)) && /\S/.test(value.charAt(at + run.length)) ? " " : "").trim();
    return value.trim() ? value : "";
}

// Word matches carry their newest matching message as the snippet; thread handles retain conversation identity.
function threads(words, threadID, unreadOnly, oldestUnread, since, limit, offset, countsOnly) {
    const notes = {open: OPEN_NOTE, schema: "This Messages database version cannot list its conversations.",
        failed: ["history_read_failed", LIST_FAILED]};
    let schema, listed;
    try { schema = shape(threadID !== null); } catch (error) { return readFailure(error, notes); }
    const unread = schema.unread;
    if (!unread && (unreadOnly || oldestUnread)) {
        return unavailable("unread_state_unavailable", "This Messages database does not expose is_read, so unread filtering and ordering are unavailable.");
    }
    const window = column => since === null ? "1" : column + " >= CASE WHEN " + column + " > 100000000000 THEN ?2 ELSE ?3 END";
    const seconds = since === null ? null : referenceSeconds(since);
    const bound = first => since === null ? (first === null ? [] : [first]) : [first, Math.ceil(seconds * 1e9), Math.ceil(seconds)];
    const unreadCount = unread ? `(SELECT count(*) FROM chat_message_join u JOIN message um ON um.ROWID = u.message_id WHERE u.chat_id = c.ROWID
        AND um.is_from_me = 0 AND um.is_read = 0)` : "NULL";
    const unreadJoin = oldestUnread ? `JOIN message u ON u.ROWID = (SELECT um.ROWID FROM chat_message_join uj
        JOIN message um ON um.ROWID = uj.message_id
        WHERE uj.chat_id = c.ROWID AND um.is_from_me = 0 AND um.is_read = 0 AND ${window("um.date")}
        ORDER BY um.date ASC, um.ROWID ASC LIMIT 1)` : "";
    const unreadColumns = oldestUnread ? "u.date, u.ROWID, substr(u.text, 1, 400), " + archived.replace(/m\./g, "u.") : "NULL, NULL, NULL, NULL";
    const filters = [window("j.last")];
    if (threadID !== null) filters.push("c.guid = ?1");
    if (unreadOnly) filters.push("m.is_from_me = 0 AND m.is_read = 0");
    const paged = words === null && threadID === null, countPage = paged && countsOnly;
    const current = countPage ? null : currentMessages(schema);
    if (paged) filters.push("typeof(c.guid) = 'text'");
    const columns = `c.guid, c.display_name, j.last, m.is_from_me, ${threadID === null ? "substr(m.text, 1, 400), " + archived : "NULL, NULL"},
               (SELECT group_concat(h.id, char(10)) FROM chat_handle_join ch JOIN handle h ON h.ROWID = ch.handle_id WHERE ch.chat_id = c.ROWID),
               ${unread ? "m.is_read" : "NULL"}, ${unreadCount}, ${unreadColumns}`;
    const dates = countPage && since === null && unreadOnly ? "" :
        `JOIN (SELECT chat_id, max(message_date) AS last FROM chat_message_join
              ${threadID === null ? "" : "WHERE chat_id IN (SELECT ROWID FROM chat WHERE guid = ?1)"}
              GROUP BY chat_id) j ON j.chat_id = c.ROWID`;
    const source = `FROM chat c ${dates}
            LEFT JOIN message m ON m.ROWID = (SELECT message_id FROM chat_message_join WHERE chat_id = c.ROWID
                ORDER BY message_date DESC, message_id DESC LIMIT 1)
            ${unreadJoin}
            WHERE ${filters.join(" AND ")}`;
    let total;
    try {
        if (countPage) {
            total = once("SELECT count(*) " + source, bound(null))[0][0];
            return {threads: Array.from({length: Math.max(0, Math.min(limit, total - offset))}, () => ({})),
                total, unread_state: unread ? "available" : "unavailable"};
        }
        if (paged) {
            const unreadKeys = oldestUnread ? ", u.ROWID AS unread_id, u.date AS unread_date, c.guid" : "";
            const order = oldestUnread ? "j.unread_date ASC, j.unread_id ASC, j.guid ASC" : "j.last DESC, j.chat_id ASC";
            listed = once(`WITH ${current}, eligible AS (SELECT c.ROWID AS chat_id, m.ROWID AS message_id, j.last${unreadKeys} ${source}),
                page AS (SELECT * FROM eligible j ORDER BY ${order} LIMIT ${limit} OFFSET ${offset})
                SELECT ${columns}, total.n FROM (SELECT count(*) AS n FROM eligible) total
                LEFT JOIN page j ON 1 LEFT JOIN chat c ON c.ROWID = j.chat_id
                LEFT JOIN message m ON m.ROWID = j.message_id
                ${oldestUnread ? "LEFT JOIN message u ON u.ROWID = j.unread_id" : ""}
                ORDER BY ${order}`, bound(null));
            total = listed[0][13];
        } else {
            listed = all(`WITH ${current} SELECT ${columns}, m.ROWID ${source}
                ORDER BY ${oldestUnread ? "u.date ASC, u.ROWID ASC, c.guid ASC" : "j.last DESC, c.ROWID ASC"}`, bound(threadID));
        }
    } catch (error) { return readFailure(error, notes); }
    let rows = listed.filter(row => typeof row[0] === "string").map(row => {
        const thread = {thread_id: row[0], name: row[1] || "", participants: participants(row[6])};
        if (unread) {
            thread.latest_message_is_read = row[7] === null ? null : row[7] !== 0;
            thread.unread_count = row[8] === null ? 0 : row[8];
        }
        const date = when(row[2]);
        if (date !== null) thread.date = date;
        const last = text(row[4], row[5]);
        if (last) thread.preview = (row[3] ? "You: " : "") + prefix(last, 160);
        if (oldestUnread) {
            thread.oldest_unread_message_id = row[10] === null ? 0 : row[10];
            const unreadDate = when(row[9]);
            if (unreadDate !== null) thread.oldest_unread_date = unreadDate;
            const preview = text(row[11], row[12]) || null;
            thread.oldest_unread_preview_status = preview === null ? "unavailable" : "available";
            if (preview !== null) thread.oldest_unread_preview = prefix(preview, 160);
        }
        return thread;
    });
    const result = {unread_state: unread ? "available" : "unavailable",
        latestID: threadID === null ? undefined : listed[0]?.[13],
        unread_note: unread ? "unread_count covers all dates." : "Unread state is unavailable: this Messages database does not expose is_read. No unread count is inferred."};
    if (words !== null) {
        // Newest first. Plain text is matched over its whole length in SQL; an archived body whose bytes hold the words is decoded and matched here.
        const found = {}, wanted = fold(words);
        let matches = [];
        try {
            matches = all(`WITH ${current} SELECT c.guid, substr(m.text, 1, 400), ${archived}, m.ROWID
                FROM chat_message_join j JOIN message m ON m.ROWID = j.message_id JOIN chat c ON c.ROWID = j.chat_id
                WHERE ((m.text IS NOT NULL AND folded_contains(m.text, ?1))
                    OR (m.text IS NULL AND m.attributedBody IS NOT NULL AND folded_contains(m.attributedBody, ?1)))
                  AND ${window("m.date")}
                ORDER BY j.message_date DESC, j.message_id DESC`, bound(wanted));
        } catch (error) {
            return readFailure(error, Object.assign({}, notes, {schema: "This Messages database version cannot search its messages."}));
        }
        matches.forEach(row => {
            if (typeof row[0] !== "string" || found[row[0]] !== undefined) return;
            if (row[1] !== null) { found[row[0]] = {text: prefix(text(row[1], null), 160), id: row[3]}; return; }
            const said = text(null, row[2]);
            if (said !== null && wanted !== "" && fold(said).includes(wanted)) found[row[0]] = {text: prefix(said, 160), id: row[3]};
        });
        rows = rows.map(row => found[row.thread_id] === undefined ? row
            : Object.assign({}, row, {snippet: found[row.thread_id].text, snippet_message_id: found[row.thread_id].id}));
    }
    result.threads = rows;
    if (paged) result.total = total;
    if (threadID !== null) result.schema = schema;
    return result;
}

function attachmentMetadata(schema, eligible) {
    const {attachment, message_attachment_join: join} = schema.columns;
    const messageIndex = index(schema, "message_attachment_join", ["message_id", "attachment_id"], false)
        ?? index(schema, "message_attachment_join", ["message_id"], false);
    if (!messageIndex || !join.has("message_id") || !join.has("attachment_id")
        || !["filename", "transfer_name", "mime_type", "uti", "total_bytes"].some(key => attachment.has(key))) return "NULL";
    const col = name => attachment.has(name) ? "a." + name : "NULL";
    const basename = name => {
        const field = col(name);
        const path = `replace(${field}, char(92), '/')`;
        const leaf = `substr(${path}, length(rtrim(${path}, replace(${path}, '/', ''))) + 1, 120)`;
        return `CASE WHEN typeof(${field}) = 'text' AND length(${field}) BETWEEN 1 AND 4096
            AND instr(${field}, char(0)) = 0 AND ${leaf} NOT IN ('', '.', '..', '~')
            AND ${leaf} NOT GLOB ('*[' || char(1) || '-' || char(31) || char(127) || ']*') THEN ${leaf} END`;
    };
    const mime = col("mime_type"), uti = col("uti"), size = col("total_bytes");
    const links = `FROM message_attachment_join j INDEXED BY "${messageIndex.replace(/"/g, '""')}"
        CROSS JOIN attachment a ON a.ROWID = j.attachment_id WHERE j.message_id = m.ROWID`;
    return `CASE WHEN ${eligible} THEN json_object('items', json((SELECT json_group_array(json(item)) FROM
        (SELECT json_object('filename', coalesce(${basename("transfer_name")}, ${basename("filename")}),
            'mime_type', CASE WHEN typeof(${mime}) = 'text' AND instr(${mime}, char(0)) = 0 AND length(${mime}) <= 120 AND ${mime} GLOB '[a-zA-Z]*/?*'
                AND ${mime} NOT GLOB '*/*/*' AND ${mime} NOT GLOB '*[^a-zA-Z0-9.+/_-]*' THEN ${mime} END,
            'uti', CASE WHEN typeof(${uti}) = 'text' AND instr(${uti}, char(0)) = 0 AND length(${uti}) BETWEEN 1 AND 120
                AND ${uti} NOT GLOB '*[^a-zA-Z0-9.+_-]*' THEN ${uti} END,
            'total_bytes', CASE WHEN typeof(${size}) = 'integer' AND ${size} >= 0 THEN ${size} END) AS item
            ${links} ORDER BY j.attachment_id LIMIT 10))), 'overflow', EXISTS(SELECT 1 ${links} LIMIT 1 OFFSET 10)) END`;
}

// A small, read-only window into one conversation, or into sent or received messages across all of them.
function history(threadID, limit, before, fromMe, since, schema) {
    const notes = {open: fromMe === null ? "Conversation metadata is available, but its local history could not be opened. NativeAgent may need macOS "
            + "Full Disk Access. No permission was changed." : OPEN_NOTE,
        schema: "This Messages database version cannot provide this bounded history view.",
        failed: ["history_read_failed", READ_FAILED]};
    if (schema === undefined) {
        try { schema = shape(true); } catch (error) { return readFailure(error, notes); }
    }
    if (fromMe === null && (index(schema, "chat", ["guid"], true) === null || index(schema, "chat_message_join", ["chat_id", "message_id"], true) === null)) {
        return unavailable("unsupported_history_schema",
            "This Messages database does not expose the exact indexed conversation route needed for a bounded read.");
    }
    const pageSize = Math.min(30, Math.max(1, limit));
    let chatID = 0;
    if (threadID !== null) {
        const unmatched = "The observed Messages conversation could not be matched to local history by its exact ID. No alternate recipient or "
            + "conversation was substituted.";
        let chats;
        try { chats = once("SELECT ROWID FROM chat WHERE guid = ?1 LIMIT 1", [threadID]); }
        catch (error) {
            return readFailure(error, {open: notes.open, schema: "This Messages database could not provide an exact conversation lookup.",
                failed: ["history_read_failed", unmatched]});
        }
        if (!chats.length) return unavailable("exact_thread_not_found", unmatched);
        chatID = chats[0][0];
    }
    const identifier = key => `CASE WHEN typeof(m.${key}) = 'text' AND instr(m.${key}, char(0)) = 0 AND length(m.${key}) BETWEEN 1 AND 256 THEN m.${key} END`;
    const columns = `SELECT m.ROWID AS id, substr(h.id, 1, 256) AS sender, substr(m.text, 1, 4096) AS plain, ${archived} AS archive,
               m.date, m.is_from_me,
               m.associated_message_type, m.item_type,
        m.archive_size, length(m.text) > 4096 AS clipped, m.cache_has_attachments AS has_files,
        ${attachmentMetadata(schema, "m.cache_has_attachments")} AS files, m.is_read,
        ${identifier("guid")} AS message_guid, ${identifier("associated_message_guid")} AS associated_message_guid,
        ${identifier("thread_originator_guid")} AS thread_originator_guid,
        CASE WHEN typeof(m.thread_originator_part) = 'integer' THEN m.thread_originator_part
             ELSE ${identifier("thread_originator_part")} END AS thread_originator_part,
        m.date_edited, m.date_retracted, m.change_status`;
    let sql, params;
    if (fromMe !== null) {
        const dateIndex = index(schema, "message", ["date"], false);
        if (dateIndex === null || index(schema, "chat_message_join", ["message_id"], false) === null) {
            return unavailable("unsupported_history_schema", "This Messages database does not expose the indexed date and conversation routes needed for a "
                + "bounded sender read.");
        }
        const dated = "main.message INDEXED BY \"" + dateIndex.replace(/"/g, "\"\"") + "\"";
        // Without since every dated record qualifies, as the lowest 64-bit date does.
        const floor = since === null ? "-9223372036854775808" : `CASE WHEN (SELECT max(date) FROM ${dated}) > 100000000000 THEN ?2 ELSE ?3 END`;
        const filter = `is_from_me = ?1 AND date >= ${floor}
            AND EXISTS (SELECT 1 FROM chat_message_join j JOIN chat c ON c.ROWID = j.chat_id WHERE j.message_id = message.ROWID)`;
        const older = before === null ? "" : " AND (date, ROWID) < ((SELECT b.date FROM main.message b WHERE b.ROWID = ?5), ?5)";
        sql = `${columns}, total.n, c.guid, c.display_name,
                (SELECT group_concat(h.id, char(10)) FROM chat_handle_join ch JOIN handle h ON h.ROWID = ch.handle_id WHERE ch.chat_id = c.ROWID) AS handles
            FROM (${since === null ? "SELECT NULL AS n" : "SELECT count(*) AS n FROM " + dated + " WHERE " + filter}) total
            LEFT JOIN (SELECT ROWID AS message_id FROM ${dated} WHERE ${filter}${older} ORDER BY date DESC, ROWID DESC LIMIT ?4) page ON 1
            LEFT JOIN message m ON m.ROWID = page.message_id
            LEFT JOIN handle h ON h.ROWID = m.handle_id
            LEFT JOIN chat c ON c.ROWID = (SELECT j.chat_id FROM chat_message_join j JOIN chat linked ON linked.ROWID = j.chat_id
                WHERE j.message_id = m.ROWID ORDER BY j.chat_id LIMIT 1)
            ORDER BY m.date DESC, m.ROWID DESC`;
        const seconds = since === null ? null : referenceSeconds(since);
        params = [fromMe ? 1 : 0, since === null ? null : Math.ceil(seconds * 1e9), since === null ? null : Math.ceil(seconds), pageSize];
        if (before !== null) params.push(before);
    } else {
        sql = `${columns}
            FROM (SELECT message_id FROM chat_message_join
                  WHERE chat_id = ?1 AND message_id < ${before === null ? "9223372036854775807" : "?2"} ORDER BY message_id DESC LIMIT ?3) AS page
            JOIN message AS m ON m.ROWID = page.message_id
            LEFT JOIN handle AS h ON h.ROWID = m.handle_id
            ORDER BY m.ROWID DESC`;
        params = [chatID, before, pageSize];
    }
    let found, stoppedForBudget;
    try {
        if (fromMe !== null && before !== null && !once("SELECT 1 FROM message WHERE ROWID = ?1", [before]).length) {
            return unavailable("invalid_history_cursor", WORDS.invalid_history_cursor);
        }
        const page = host.files.query({path: DB, sql: "WITH " + currentMessages(schema) + " " + sql, params, limit: pageSize});
        stoppedForBudget = page.truncated === true;
        found = page.rows.map(values => Object.fromEntries(page.columns.map((key, i) => [key, values[i]])));
    } catch (error) { return readFailure(error, notes); }
    return historyPage(found, stoppedForBudget, pageSize, fromMe, since, schema.unread);
}

function historyPage(found, stoppedForBudget, pageSize, fromMe, since, unread) {
    const messages = [];
    let remainingBytes = 16 * 1024, oldest = null, total = null;
    let metadataBytes = 16 * 1024 - 2 * found.length;
    for (const row of found) {
        if (fromMe !== null) {
            if (since !== null) total = row.n;
            if (row.id === null) continue;
        }
        if (remainingBytes === 0) { stoppedForBudget = true; break; }
        oldest = row.id;
        const {plain} = row;
        const original = text(plain, row.archive);
        const {body, used} = bytePrefix(original ?? "", remainingBytes);
        remainingBytes -= used;
        let status = "available";
        const editedAt = when(row.date_edited), retractedAt = when(row.date_retracted);
        const hidden = ["retracted", "edited_empty", "change_unavailable"].includes(row.change_status);
        if (hidden) status = row.change_status;
        else if (original === null) status = row.archive_size !== null ? "archived_text_not_decoded" : "no_plain_text";
        else if (!body && (row.clipped || original)) status = "truncated";
        else if (original === "") status = row.has_files ? "attachment_only" : "no_plain_text";
        const message = {message_id: row.id, from_me: !!row.is_from_me,
            text_status: status, text_source: plain !== null ? "plain_text_column" : original !== null ? "typedstream_foundation_string" : "unavailable",
            text_truncated: !!row.clipped || body.length < (original?.length ?? 0),
            associated_message_type: row.associated_message_type ?? 0, item_type: row.item_type ?? 0};
        if (row.has_files !== null) message.has_attachments = !!row.has_files;
        if (row.files !== null) {
            const files = JSON.parse(row.files);
            message.attachments = [];
            for (const file of files.items) {
                const bytes = bytePrefix(JSON.stringify(file)).used + (message.attachments.length ? 1 : 0);
                if (bytes > metadataBytes) break;
                message.attachments.push(file);
                metadataBytes -= bytes;
            }
            message.attachments_truncated = !!files.overflow || message.attachments.length < files.items.length;
        }
        if (row.message_guid) message.guid = row.message_guid;
        if (row.change_status) message.change_status = row.change_status;
        for (const key of ["thread_originator_guid", "associated_message_guid"]) {
            if (row[key]) message[key] = row[key];
        }
        if (row.thread_originator_guid && row.thread_originator_part !== null) message.thread_originator_part = row.thread_originator_part;
        if (editedAt) message.date_edited = editedAt;
        if (retractedAt) message.date_retracted = retractedAt;
        if (unread) message.is_read = !!row.is_read;
        if (status === "archived_text_not_decoded") {
            message.text_unavailable_reason = row.archive_size > ARCHIVE_BYTES ? "archive_exceeds_64kib_budget" : "unsupported_or_invalid_archive";
        }
        if (original !== null) message.text = body;
        const code = message.associated_message_type;
        const reaction = code === 1000 ? "sticker" : Number.isInteger(code) && code >= 2000 && code < 4000 ? reactions[code % 1000] : null;
        if (reaction && !hidden) {
            message.reaction_label = (code >= 3000 ? "Removed " : "Added ") + reaction + " reaction";
            message.reaction = {action: code >= 3000 ? "remove" : "add", kind: reaction};
            const target = row.associated_message_guid && /^(?:p:(\d+)\/|(bp):)?([^/]+)$/.exec(row.associated_message_guid);
            if (target) {
                message.reaction.target_guid = target[3];
                if (target[1] ?? target[2]) message.reaction.target_part = target[1] ?? target[2];
            }
        }
        if (fromMe !== null) {
            message.thread_id = row.guid;
            message.name = row.display_name || "";
            message.participants = participants(row.handles);
            if (message.has_attachments) message.attachment_label = "Attachment";
        }
        if (row.sender !== null) {
            message.sender = row.sender;
            const label = formattedNumber(row.sender);
            if (label !== null) message.sender_name = label;
        }
        const date = when(row.date);
        if (date !== null) message.date = date;
        messages.push(message);
    }
    const result = {history_status: "available", messages: fromMe === null ? messages.slice().reverse() : messages,
        unread_state: unread ? "available" : "unavailable",
        unread_note: unread ? "is_read is local to Messages."
            : "Unread state is unavailable: this Messages database does not expose is_read. No read flag is inferred.",
        history_ordering: "Recent local message records, displayed oldest to newest within this page; insertion order can differ from delivery time.",
        history_note: "Open Messages for formatting, attachments and unsupported text."};
    if (fromMe !== null) {
        result.from_me = fromMe;
        result.count = messages.length;
        result.history_ordering = "Newest first by date, then message ID.";
        if (since !== null && total !== null) {
            result.since = zulu(since);
            result[fromMe ? "sent_count" : "received_count"] = total;
            result.count_note = "All records since then, inclusive, including reactions and special records.";
        }
    }
    if ((messages.length === pageSize || stoppedForBudget) && oldest !== null) {
        // A full page permits one bounded older read; it does not assert that older rows exist without reading them.
        result.older_before_message_id = oldest;
    }
    return result;
}

function bytePrefix(value, limit = Infinity) {
    let used = 0, end = 0;
    for (const character of value) {
        const point = character.codePointAt(0);
        const size = point < 0x80 ? 1 : point < 0x800 ? 2 : point < 0x10000 ? 3 : 4;
        if (used + size > limit) break;
        used += size;
        end += character.length;
    }
    return {body: value.slice(0, end), used};
}

// MARK: typedstream

// An archived body of 1 byte through 64 KiB is parsed; empty, larger or malformed archives stay undecoded.
function decoded(blob) {
    if (blob === null || blob === undefined) return null;
    const bytes = base64Bytes(blob.base64);
    if (!bytes.length || bytes.length > ARCHIVE_BYTES) return null;
    return typedString(bytes);
}

function base64Bytes(encoded) {
    const alphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/", bytes = [];
    let value = 0, bits = 0;
    for (const character of encoded) {
        if (character === "=") break;
        const digit = alphabet.indexOf(character);
        if (digit < 0) throw new Error("chat.db returned an archived body that is not base64.");
        value = ((value << 6) | digit) & 0xffffff;
        bits += 6;
        if (bits >= 8) { bits -= 8; bytes.push((value >> bits) & 0xff); }
    }
    return bytes;
}

// Strict UTF-8: overlong forms, surrogates and code points past U+10FFFF are refused.
function utf8(bytes, start, end) {
    let out = "";
    for (let at = start; at < end;) {
        const lead = bytes[at];
        let point, extra;
        if (lead < 0x80) { point = lead; extra = 0; }
        else if (lead >= 0xc2 && lead <= 0xdf) { point = lead & 0x1f; extra = 1; }
        else if (lead >= 0xe0 && lead <= 0xef) { point = lead & 0x0f; extra = 2; }
        else if (lead >= 0xf0 && lead <= 0xf4) { point = lead & 0x07; extra = 3; }
        else return null;
        if (at + extra >= end) return null;
        for (let next = 1; next <= extra; next++) {
            if ((bytes[at + next] & 0xc0) !== 0x80) return null;
            point = (point << 6) | (bytes[at + next] & 0x3f);
        }
        if ((extra === 2 && (point < 0x800 || (point >= 0xd800 && point <= 0xdfff))) || (extra === 3 && (point < 0x10000 || point > 0x10ffff))) return null;
        out += String.fromCodePoint(point);
        at += extra + 1;
    }
    return out;
}

// Independent wire-format reading (chrissardegna.com/blog/reverse-engineering-apples-typedstream-format). Decode only the leading Foundation string;
// never instantiate archived classes or interpret executable objects.
function typedString(bytes) {
    const refused = {};
    let offset = 0;
    const strings = [], classes = [];
    const refuse = () => { throw refused; };
    const byte = () => { if (offset >= bytes.length) refuse(); return bytes[offset++]; };
    const expect = value => { if (byte() !== value) refuse(); };
    const raw = count => {
        if (count < 0 || count > bytes.length - offset) refuse();
        const value = utf8(bytes, offset, offset + count);
        if (value === null) refuse();
        offset += count;
        return value;
    };
    // Only unsigned lengths needed here. Reserved markers, 64-bit numbers, negative lengths and lengths past the archive budget are refused.
    const length = () => {
        const marker = byte();
        if (marker <= 0x7f || marker >= 0x92) return marker;
        const width = marker === 0x81 ? 2 : marker === 0x82 ? 4 : refuse();
        let value = 0;
        for (let shift = 0; shift < width; shift++) value += byte() * 2 ** (shift * 8);
        if (value > ARCHIVE_BYTES) refuse();
        return value;
    };
    const shared = () => {
        const marker = byte();
        if (marker === 0x84) {
            const count = length();
            if (count > 64 || strings.length >= 16) refuse();
            const value = raw(count);
            strings.push(value);
            return value;
        }
        const at = marker - 0x92;
        if (at < 0 || at >= strings.length) refuse();
        return strings[at];
    };
    // Null slots belong to object instances, not classes, so an object reference is refused wherever the grammar requires a class.
    const chain = depth => {
        if (depth >= 4) refuse();
        const marker = byte();
        if (marker === 0x85) return [];
        if (marker !== 0x84) {
            const at = marker - 0x92;
            if (at < 0 || at >= classes.length || classes[at] === null) refuse();
            return classes[at];
        }
        const name = shared(), version = length();
        if (!["NSObject", "NSString", "NSMutableString", "NSAttributedString", "NSMutableAttributedString"].includes(name)
            || version > 1 || classes.length >= 12) refuse();
        const at = classes.length;
        classes.push(null);
        const found = [name + "/" + version].concat(chain(depth + 1));
        if (found.length > 3) refuse();
        classes[at] = found;
        return found;
    };
    const objectClasses = () => {
        expect(0x84);
        if (classes.length >= 12) refuse();
        classes.push(null);
        const found = chain(0);
        if (!found.length) refuse();
        return found.join(",");
    };
    try {
        expect(4);
        expect(11);
        if (raw(11) !== "streamtyped" || length() !== 1000 || shared() !== "@") refuse();
        const plainClasses = ["NSString/1,NSObject/0", "NSMutableString/1,NSString/1,NSObject/0"];
        const root = objectClasses();
        const attributed = root === "NSAttributedString/0,NSObject/0" || root === "NSMutableAttributedString/0,NSAttributedString/0,NSObject/0";
        if (attributed) {
            if (shared() !== "@" || !plainClasses.includes(objectClasses())) refuse();
        } else if (!plainClasses.includes(root)) refuse();
        if (shared() !== "+") refuse();
        const said = raw(length());
        // The exact byte length determines the body boundary. A literal marker within the text cannot stop this read or become metadata.
        expect(0x86);
        // Only the string prefix is decoded. Attribute contents remain uninterpreted; never search them for another plausible string.
        if (attributed ? !(offset < bytes.length && bytes[bytes.length - 1] === 0x86) : offset !== bytes.length) refuse();
        return said;
    } catch (error) {
        if (error === refused) return null;
        throw error;
    }
}

// MARK: messages.send

function escaped(value) {
    return value.replace(/\\/g, "\\\\").replace(/"/g, "\\\"").replace(/\r\n/g, "\\n").replace(/\n/g, "\\n").replace(/\r/g, "\\r");
}

// Send to an explicit recipient, or an exact observed chat after checking its current participants. Never reinterpret a chat identifier as a handle.
function send(input) {
    const to = input.to === undefined ? null : scalar(input.to);
    const thread = input.thread_id && typeof input.thread_id === "object" ? input.thread_id : {thread_id: input.thread_id};
    const threadID = thread.thread_id === undefined ? null : scalar(thread.thread_id);
    if ((to !== null && to !== "") === (threadID !== null && threadID !== "")) return failed("choose_recipient_or_thread");
    const body = input.body === undefined ? null : scalar(input.body);
    if (body === null || body === "") return failed("missing_body");
    if (to !== null && to !== "" && !to.includes("@") && numerals(to) === "") {
        return {status: "failed", integration: "messages", reason: "recipient_is_a_name",
            message: "\"" + to + "\" is a name, not a phone number or email. Look it up with contacts.search, then send to that number. Nothing was sent."};
    }
    let source;
    if (threadID !== null && threadID !== "") {
        const handles = (thread.participants || []).map(person => scalar(person.handle));
        source = `
    set matches to every chat whose id is "${escaped(threadID)}"
    if (count of matches) is not 1 then return "thread_not_found"
    set targetChat to item 1 of matches
${thread.participants === undefined ? "" : `    set expectedHandles to {${handles.map(handle => "\"" + escaped(handle) + "\"").join(", ")}}
    set actualPeople to participants of targetChat
    if (count of actualPeople) is not (count of expectedHandles) then return "participants_changed"
    repeat with person in actualPeople
        if expectedHandles does not contain ((handle of person) as text) then return "participants_changed"
    end repeat
`}    send "${escaped(body)}" to targetChat
    return "sent"
`;
    } else {
        source = `
    set targetService to 1st service whose service type = iMessage
    set targetBuddy to buddy "${escaped(to)}" of targetService
    send "${escaped(body)}" to targetBuddy
    return "sent"
`;
    }
    let reply;
    try { reply = host.apps.call({bundle_id: BUNDLE, script: source, launch: true, read_only: false}); }
    catch (error) { return sendFailure(error); }
    if (typeof reply.value !== "string") {
        return {status: "failed", integration: "messages", error_code: -1700, error: "The integration script did not return text."};
    }
    if (reply.value !== "sent") return failed(reply.value === "participants_changed" ? "participants_changed_read_thread_again" : "thread_not_found");
    const result = {status: "completed", action: "sent"};
    if (threadID !== null && threadID !== "") result.thread_id = threadID;
    else result.to = to;
    return result;
}

// Automation consent the user withheld is a denial with its remedy; every other refusal or unknown outcome keeps the native envelope.
function sendFailure(error) {
    if (error.name !== "AppError" || error.reason === "cancelled") throw error;
    const receipt = error.receipt;
    if (error.reason === "denied" || error.reason === "needs_consent") {
        const denied = {status: "denied", reason: "os_automation_denied", integration: "messages",
            remedy: receipt.remedy === undefined ? null : receipt.remedy};
        if (receipt.result && typeof receipt.result.app_path === "string") denied.app = receipt.result.app_path.split("/").pop().replace(/\.app$/, "");
        return denied;
    }
    return Object.assign({}, receipt, {integration: "messages"});
}
